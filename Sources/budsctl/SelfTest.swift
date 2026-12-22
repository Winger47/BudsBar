import BudsCore
import Foundation

/// Protocol checks that need no earbuds and no Xcode. Run: budsctl selftest
func runSelfTest() -> Bool {
    var failures = 0
    func check(_ name: String, _ ok: Bool) {
        print(ok ? "ok    \(name)" : "FAIL  \(name)")
        if !ok { failures += 1 }
    }
    func bytes(_ hex: String) -> [UInt8] {
        let c = Array(hex)
        return stride(from: 0, to: c.count, by: 2).map { UInt8(String(c[$0...($0 + 1)]), radix: 16)! }
    }

    check("CRC-32 standard vector", crc32(Array("123456789".utf8)[...]) == 0xCBF4_3926)

    // Expected bytes were produced by the independent Python implementation.
    let golden: [(String, Command, String)] = [
        ("identify", .identify, "48454144080000008000000000006677c9c35441494c"),
        ("start session", .startSession, "484541440c00000b800004000000fcff050009997ac75441494c"),
        ("read battery", .readBattery, "4845414408000005800000000000c158f1915441494c"),
        ("noise cancelling", .setNoise(.cancelling), "484541440a0002018000020000000101b5037e605441494c"),
        ("transparency", .setNoise(.transparency), "484541440a0002018000020000000200e060543c5441494c"),
        ("noise off", .setNoise(.off), "484541440a00020180000200000000006202620e5441494c"),
        ("game mode on", .setGame(true), "484541440900030f80000100000001180a541d5441494c"),
        ("in-ear off", .setInEar(false), "48454144090004038000010000000008429d595441494c"),
    ]
    for (name, command, expected) in golden {
        check("encode \(name)", command.frame.encoded() == bytes(expected))
    }

    let battery = Frame(opcode: Opcode.batteryChanged, type: 0x20, payload: [0xE4, 0x5A, 0xFF])
    let noise = Frame(opcode: Opcode.noiseChanged, type: 0x20, payload: [2, 0])
    let stream = battery.encoded() + noise.encoded()

    var whole = FrameParser()
    check("two frames in one read", whole.feed(stream) == [battery, noise])

    var trickle = FrameParser()
    check("one byte at a time", stream.flatMap { trickle.feed([$0]) } == [battery, noise])

    var corrupt = battery.encoded()
    corrupt[4] ^= 0x01 // the two length fields no longer agree
    var recovering = FrameParser()
    check("skips a frame with a bad header", recovering.feed([0x48, 0x45, 0x00] + corrupt + noise.encoded()) == [noise])
    check("counts the rejection", recovering.rejectedFrames > 0)

    var otherChecksum = battery.encoded()
    otherChecksum[otherChecksum.count - 5] ^= 0xFF
    var lenient = FrameParser()
    check("accepts a different checksum", lenient.feed(otherChecksum + noise.encoded()) == [battery, noise])
    check("reports a different checksum", lenient.trailerNote != nil)

    // A real header captured from Moto Buds+: Hi-Res notification with a 2-byte payload.
    var real = FrameParser()
    let captured = real.feed(bytes("484541440a0003114000020000000100") + [1, 2, 3, 4] + Array("TAIL".utf8))
    check("Moto Buds+ notification", captured.first?.opcode == 0x0311 && captured.first?.payload == [1, 0])

    var badLength = noise.encoded()
    badLength[4] = 0xFF; badLength[5] = 0xFF; badLength[10] = 0xF7; badLength[11] = 0xFF
    var bounded = FrameParser()
    check("ignores an absurd length", bounded.feed(badLength + noise.encoded()) == [noise])

    var state = BudsState()
    state.apply(battery)
    check("battery level and charging bit", state.left?.percent == 100 && state.left?.charging == true)
    check("battery not charging", state.right?.percent == 90 && state.right?.charging == false)
    check("unknown case battery is nil", state.chargingCase == nil)
    state.apply(Frame(opcode: Opcode.battery, type: 0x20))
    check("empty ack keeps the last battery", state.left?.percent == 100)
    state.apply(noise)
    check("noise mode", state.noise == .transparency)
    state.apply(Frame(opcode: Opcode.gameChanged, payload: [0x19]))
    check("game mode on notification", state.gameMode == true)
    state.apply(Frame(opcode: Opcode.gameChanged, payload: [0x1A]))
    check("game mode off notification", state.gameMode == false)
    state.apply(Frame(opcode: Opcode.info, payload: Array("\u{1}XT2441-1\u{0}1.0".utf8)))
    check("model number", state.model == "XT2441-1")

    check("LE message layout", noise.encodedForLowEnergy() == [2, 4, 0x20, 0, 2, 0, 0, 0, 2, 0])
    check("LE round trip", Frame(lowEnergy: noise.encodedForLowEnergy()) == noise)
    check("LE rejects a short message", Frame(lowEnergy: [2, 4, 0x20, 0, 9, 0, 0, 0, 2]) == nil)

    let eqBytes = bytes("3f00000000000000000a0000000000000000004040000000420000403f0000000000002040000080420000403f000000000000c03f0000fa420000403f000000000000003f00007a430000403f00000000000000000000fa430000403f000000000000000000007a440000403f00000000000080bf0000fa440000403f00000000000000c000007a450000403f00000000000040c00000fa450000403f000000000000803f00007a460000403f")
    let eq = Equalizer(payload: eqBytes)
    check("equalizer reads gains", eq?.gains == [3, 2.5, 1.5, 0.5, 0, 0, -1, -2, -3, 1])
    check("equalizer reads frequencies", eq?.frequencies.first == 32 && eq?.frequencies.last == 16000)
    check("equalizer changes only gains", eq?.with(gains: eq!.gains).payload == eqBytes)
    check("equalizer limits gains", eq?.with(gains: [99, -.infinity]).gains.prefix(2) == [3, 0])
    check("rejects an unknown equalizer layout", Equalizer(payload: Array(eqBytes.dropLast())) == nil)
    // Both payloads are what real Moto Buds+ sent.
    state.apply(Frame(opcode: Opcode.listPresets, payload: [5, 0, 1, 2, 3, 4, 0x3F]))
    state.apply(Frame(opcode: Opcode.readPreset, payload: [3]))
    check("built-in presets", state.builtInPresets == [0, 1, 2, 3, 4])
    check("active preset is built in", state.soundPreset == 3 && state.usesCustomEqualizer == false)
    check("select custom equalizer", Array(Command.setPreset(Equalizer.presetID).frame.encoded()[6..<15])
        == [3, 3, 0x80, 0, 1, 0, 0, 0, 0x3F])
    check("recognises a preset by its gains", SoundPreset.matching([3, 3, 2.1, 1, 0, 0, 0, 0, 0, 0])?.id == "bass")
    state.apply(Frame(opcode: Opcode.boostChanged, payload: [0x1D]))
    check("volume boost on notification", state.volumeBoost == true)

    var busy = BudsState()
    busy.apply(Frame(opcode: Opcode.readNoise, payload: [1, 1]))
    busy.apply(Frame(opcode: Opcode.readBoost, payload: [1]))
    let power = PowerSettings(busy)
    check("battery saver turns off what is on", power.saveCommands == [.setNoise(.off), .setBoost(false)])
    check("battery saver restores it", power.restoreCommands == [.setNoise(.cancelling), .setBoost(true)])
    check("battery saver sends nothing when idle", PowerSettings(BudsState()).saveCommands.isEmpty)

    // Simulate 4 hours of listening, reading every 30 s. Left drains 10% an hour, right 20%.
    func level(_ l: Int, _ r: Int, _ noise: UInt8 = 0) -> BudsState {
        var s = BudsState()
        s.apply(Frame(opcode: Opcode.battery, payload: [UInt8(l), UInt8(r), 0xFF]))
        s.apply(Frame(opcode: Opcode.readNoise, payload: [noise, 0]))
        return s
    }
    let start = Date(timeIntervalSince1970: 0)
    /// Plays for some hours, one observation every 30 s. Rates are percent per hour.
    func listen(_ e: inout BatteryEstimator, day: Int, hours: Double, left: Double, right: Double,
                noise: UInt8 = 0, playing: Bool = true) {
        for i in 0...Int(hours * 120) {
            let h = Double(i) / 120
            e.observe(level(Int(100 - h * left), Int(100 - h * right), noise), playing: playing,
                      at: start.addingTimeInterval(Double(day) * 86400 + h * 3600))
        }
    }
    func near(_ a: Double?, _ b: Double, _ tolerance: Double) -> Bool { a.map { abs($0 - b) <= tolerance } ?? false }
    let full = level(100, 100)

    let blank = BatteryEstimator()
    check("starts from a typical 8 hours", near(blank.estimate(full, noiseControl: false, at: start)?.hours, 8, 0.01)
        && blank.estimate(full, noiseControl: false, at: start)?.isLearned == false)
    check("noise control starts from 6 hours", near(blank.estimate(full, noiseControl: true, at: start)?.hours, 6, 0.01))

    var weak = BatteryEstimator()
    listen(&weak, day: 0, hours: 4, left: 12.5, right: 25)
    let at4h = start.addingTimeInterval(4 * 3600)
    let weakLeft = weak.estimate(full, noiseControl: false, at: at4h)
    check("finds the weaker bud", weakLeft?.isRightBud == true && weakLeft?.isLearned == true)
    check("prediction moves close to the real 4 hours", near(weakLeft?.hours, 4.3, 0.4))
    check("live drain", near(weak.currentDrain, 25, 1))
    let report = weak.health(at: at4h)
    check("full charge per bud", near(report[0].fullChargeHours, 8, 0.3) && near(report[1].fullChargeHours, 4, 0.2))
    check("no wear claim on day one", report[1].change == nil)

    var idle = BatteryEstimator()
    listen(&idle, day: 0, hours: 4, left: 3, right: 3, playing: false)
    check("idle time is not counted", idle.health(at: at4h)[0].hoursMeasured == 0)

    var modes = BatteryEstimator()
    listen(&modes, day: 0, hours: 4, left: 100.0 / 6, right: 100.0 / 6, noise: 1)
    check("noise control use is not mistaken for wear", near(modes.health(at: at4h)[0].fullChargeHours, 8, 0.3))

    var aging = BatteryEstimator()
    listen(&aging, day: 0, hours: 5, left: 12.5, right: 12.5)
    listen(&aging, day: 90, hours: 4, left: 12.5, right: 25)
    let later = aging.health(at: start.addingTimeInterval(90 * 86400 + 4 * 3600))
    check("detects wear over months", near(later[1].change, -0.5, 0.05) && near(later[0].change, 0, 0.05))

    var slept = BatteryEstimator()
    slept.observe(level(90, 90), playing: true, at: start)
    slept.observe(level(10, 10), playing: true, at: start.addingTimeInterval(7200))
    check("time asleep is not counted", slept.health(at: start)[0].hoursMeasured == 0)
    check("a charging bud is ignored", weak.estimate(level(50, 0x80 | 5), noiseControl: false, at: at4h)?.isRightBud == false)
    let copy = (try? JSONEncoder().encode(aging)).flatMap { try? JSONDecoder().decode(BatteryEstimator.self, from: $0) }
    check("history survives saving", copy == aging)
    check("time text", BatteryEstimator.text(hours: 1.55) == "1h 35m" && BatteryEstimator.text(hours: 0.01) == "under 5 min")

    check("shortcut steps through every noise mode", NoiseMode.off.next == .cancelling
        && NoiseMode.off.next.next == .transparency && NoiseMode.off.next.next.next == .off)
    var worn = level(50, 12)
    check("both buds in use", worn.isLeftInUse && worn.isRightInUse)
    worn.apply(Frame(opcode: Opcode.inCaseChanged, payload: [1, 0]))
    check("only the right bud in use", !worn.isLeftInUse && worn.isRightInUse)
    let single = level(50, 0xFF)
    check("a missing bud is not in use", single.isLeftInUse && !single.isRightInUse)

    var alerts = LowBatteryAlerts()
    check("no alert at 50%", alerts.check(level(50, 50)).isEmpty)
    check("alert at 20%", alerts.check(level(50, 20)) == [.init(isRightBud: true, percent: 20)])
    check("no repeat at 19%", alerts.check(level(50, 19)).isEmpty)
    check("second alert at 10%", alerts.check(level(50, 10)) == [.init(isRightBud: true, percent: 10)])
    check("no repeat after 10%", alerts.check(level(50, 12)).isEmpty)
    _ = alerts.check(level(50, 0x80 | 15)) // charging
    check("alerts again after charging", alerts.check(level(50, 18)).count == 1)
    var late = LowBatteryAlerts()
    check("first seen at 8% alerts once", late.check(level(90, 8)).count == 1 && late.check(level(90, 7)).isEmpty)

    var retry = RetrySchedule()
    let tries = (0...3600).filter { retry.shouldTry(at: start.addingTimeInterval(Double($0))) }
    check("retries slow down", Array(tries.prefix(4)) == [0, 5, 15, 35] && tries.count < 20)
    retry.reset()
    check("retries start again after a reset", retry.shouldTry(at: start))

    let good = ListeningAdvice(reply: "PRESET: vocal\nNOISE: cancelling\nWHY: Speech is clearer.")
    check("reads an AI answer", good?.preset.id == "vocal" && good?.noise == .cancelling)
    check("tolerates markdown", ListeningAdvice(reply: "**PRESET:** bass\n**NOISE:** off")?.preset.id == "bass")
    check("rejects invented settings", ListeningAdvice(reply: "PRESET: mega\nNOISE: off") == nil)
    check("low battery overrides the AI", good?.respecting(lowestBattery: 12).noise == .off)
    check("rules without AI", ListeningAdvice(basicFor: "podcast on the metro").preset.id == "vocal"
        && ListeningAdvice(basicFor: "podcast on the metro").noise == .cancelling)

    print(failures == 0 ? "\nAll checks passed." : "\n\(failures) failed.")
    return failures == 0
}
