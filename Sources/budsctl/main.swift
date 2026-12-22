import BudsCore
import BudsLink
import Foundation

let usage = """
budsctl - control Motorola earbuds from the terminal

  budsctl selftest                       check the protocol code (no earbuds needed)
  budsctl list                           show paired Bluetooth devices
  budsctl probe                          read-only check of whether your buds are supported
  budsctl ble                            read-only check of the route an iPhone app would use
  budsctl status                         battery and current settings
  budsctl noise off|on|transparency
  budsctl game on|off
  budsctl inear on|off
  budsctl eq flat|bass|vocal|treble      write and select the custom equalizer
  budsctl eq 0|1|2|...                   select a preset built into the earbuds
  budsctl boost on|off                   volume boost

Add --device <part of name> if your buds do not have "moto" in their name.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func onOff(_ text: String?) -> Bool {
    switch text {
    case "on": return true
    case "off": return false
    default: fail(usage)
    }
}

var args = Array(CommandLine.arguments.dropFirst())
var wantedName: String?
if let i = args.firstIndex(of: "--device") {
    guard i + 1 < args.count else { fail(usage) }
    wantedName = args[i + 1].lowercased()
    args.removeSubrange(i...(i + 1))
}

let verb = args.first ?? "help"
var writes: [Command] = []
var wantedGains: [Float]?
var wantedPreset: UInt8?
switch verb {
case "selftest":
    exit(runSelfTest() ? 0 : 1)
case "list":
    for d in BudsClient.pairedDevices() {
        print("\(d.isConnected ? "connected " : "          ") \(d.name)")
    }
    exit(0)
case "ble":
    let probe = LowEnergyProbe(log: { print($0); fflush(stdout) }, finished: { worked in
        print(worked ? "\nRESULT: LE control works, so an iPhone app is possible."
                     : "\nRESULT: no answer over LE this time.")
        exit(worked ? 0 : 1)
    })
    withExtendedLifetime(probe) { RunLoop.main.run() }
case "probe", "status":
    break
case "noise":
    switch args.dropFirst().first {
    case "off": writes = [.setNoise(.off)]
    case "on": writes = [.setNoise(.cancelling)]
    case "transparency": writes = [.setNoise(.transparency)]
    default: fail(usage)
    }
case "game": writes = [.setGame(onOff(args.dropFirst().first))]
case "boost": writes = [.setBoost(onOff(args.dropFirst().first))]
case "eq":
    if let id = args.dropFirst().first.flatMap({ UInt8($0) }) {
        wantedPreset = id
        break
    }
    guard let preset = SoundPreset.all.first(where: { $0.id == args.dropFirst().first }) else { fail(usage) }
    wantedGains = preset.gains
case "inear": writes = [.setInEar(onOff(args.dropFirst().first))]
default:
    print(usage)
    exit(verb == "help" ? 0 : 1)
}

let candidates = BudsClient.pairedDevices().filter { d in
    wantedName.map { d.name.lowercased().contains($0) } ?? d.looksLikeMoto
}
guard let target = candidates.first(where: { $0.isConnected }) ?? candidates.first else {
    fail("No matching earbuds found. Run 'budsctl list', then add --device <part of name>.\n"
        + "If the list is empty, allow Terminal in System Settings > Privacy & Security > Bluetooth.")
}

func describe(_ b: Battery?) -> String { b.map { "\($0.percent)%\($0.charging ? " charging" : "")" } ?? "-" }
func describe(_ b: Bool?) -> String { b.map { $0 ? "on" : "off" } ?? "not reported" }

func describe(_ e: Equalizer?) -> String {
    e.map { $0.gains.map { String(format: "%+.1f", Double($0)) }.joined(separator: " ") } ?? "not reported"
}
func describePreset(_ s: BudsState) -> String {
    guard let preset = s.soundPreset else { return "not reported" }
    return s.usesCustomEqualizer == true ? "custom equalizer" : "built-in preset \(preset)"
}

let client = BudsClient()
if verb == "probe" {
    client.onLog = { print("  \($0)") }
    client.onFrame = { frame in
        let op = String(format: "0x%04X", Int(frame.opcode))
        // Low opcodes hold serial numbers, Bluetooth addresses and the device name.
        // Show only battery (5, 9) and the settings range (0x0100 and up).
        let isSafe = frame.opcode >= 0x0100 || [Opcode.battery, Opcode.batteryChanged].contains(frame.opcode)
        let body = !isSafe
            ? "(\(frame.payload.count) bytes, hidden: may identify you)"
            : frame.payload.map { String(format: "%02x", Int($0)) }.joined(separator: " ")
        print("  reply \(op) type \(frame.type) result \(frame.result): \(body)")
    }
}

var started = false
client.onChange = {
    switch client.status {
    case .failed(let reason):
        fail(reason)
    case .disconnected where started:
        fail("The earbuds closed the connection.")
    case .ready(let channel) where !started:
        started = true
        client.send(writes)
        if let gains = wantedGains {
            // The equalizer is edited in place, so wait until the current one has been read.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                guard let current = client.state.equalizer else {
                    fail("The earbuds did not report an equalizer this app understands, so nothing was changed.")
                }
                client.send([.setPreset(Equalizer.presetID), .setEQ(current.with(gains: gains))])
            }
        }
        if let id = wantedPreset {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                guard client.state.builtInPresets.contains(id) else {
                    fail("Your earbuds only offer presets \(client.state.builtInPresets).")
                }
                client.send([.setPreset(id)])
            }
        }
        // Long enough for the start-up reads, the write and its confirmation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
            let s = client.state
            print("""
            \(target.name) \(s.model.map { "(\($0)) " } ?? "")on channel \(channel)
              Battery   left \(describe(s.left)), right \(describe(s.right)), case \(describe(s.chargingCase))
              Noise     \(s.noise?.title ?? "not reported")
              Game mode \(describe(s.gameMode))
              In-ear    \(describe(s.inEarDetection))
              Boost     \(describe(s.volumeBoost))
              Equalizer \(describe(s.equalizer))
              Active    \(describePreset(s))
            """)
            client.onChange = nil
            client.disconnect()
            exit(0)
        }
    default:
        break
    }
}
print("Connecting to \(target.name)...")
client.connect(to: target.id)
RunLoop.main.run()
