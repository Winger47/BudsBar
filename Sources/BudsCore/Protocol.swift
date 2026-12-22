import Foundation

public enum Opcode {
    public static let info: UInt16 = 0x0000
    public static let battery: UInt16 = 0x0005
    public static let batteryChanged: UInt16 = 0x0009
    public static let listSupport: UInt16 = 0x000B
    public static let readNoise: UInt16 = 0x0200
    public static let setNoise: UInt16 = 0x0201
    public static let noiseChanged: UInt16 = 0x0204
    public static let readGame: UInt16 = 0x030E
    public static let setGame: UInt16 = 0x030F
    public static let gameChanged: UInt16 = 0x0312
    public static let listPresets: UInt16 = 0x0301
    public static let readPreset: UInt16 = 0x0302
    public static let setPreset: UInt16 = 0x0303
    public static let presetChanged: UInt16 = 0x0308
    public static let readEQ: UInt16 = 0x0305
    public static let setEQ: UInt16 = 0x0306
    public static let eqChanged: UInt16 = 0x0309
    public static let readBoost: UInt16 = 0x0313
    public static let setBoost: UInt16 = 0x0314
    public static let boostChanged: UInt16 = 0x0315
    public static let readInEar: UInt16 = 0x0402
    public static let setInEar: UInt16 = 0x0403
    public static let inCaseChanged: UInt16 = 0x040C
}

public enum NoiseMode: UInt8, CaseIterable {
    case off = 0, cancelling = 1, transparency = 2

    /// The order the keyboard shortcut steps through.
    public var next: NoiseMode {
        switch self {
        case .off: return .cancelling
        case .cancelling: return .transparency
        case .transparency: return .off
        }
    }

    public var title: String {
        switch self {
        case .off: return "Off"
        case .cancelling: return "Noise cancelling"
        case .transparency: return "Transparency"
        }
    }
}

/// Every frame this app can send. Firmware update opcodes are left out on purpose:
/// a wrong write there could brick the buds.
public enum Command: Equatable {
    case identify, startSession
    case readBattery, readNoise, readGame, readInEar, listPresets, readPreset, readEQ, readBoost
    case setNoise(NoiseMode), setGame(Bool), setInEar(Bool), setEQ(Equalizer), setPreset(UInt8), setBoost(Bool)

    public var frame: Frame {
        switch self {
        case .identify: return Frame(opcode: Opcode.info)
        case .startSession: return Frame(opcode: Opcode.listSupport, payload: [0xFC, 0xFF, 0x05, 0x00])
        case .readBattery: return Frame(opcode: Opcode.battery)
        case .readNoise: return Frame(opcode: Opcode.readNoise)
        case .readGame: return Frame(opcode: Opcode.readGame)
        case .readInEar: return Frame(opcode: Opcode.readInEar)
        case .listPresets: return Frame(opcode: Opcode.listPresets)
        case .setPreset(let id): return Frame(opcode: Opcode.setPreset, payload: [id])
        case .readPreset: return Frame(opcode: Opcode.readPreset)
        case .readEQ: return Frame(opcode: Opcode.readEQ)
        case .readBoost: return Frame(opcode: Opcode.readBoost)
        case .setEQ(let eq): return Frame(opcode: Opcode.setEQ, payload: eq.payload)
        case .setBoost(let on): return Frame(opcode: Opcode.setBoost, payload: [on ? 1 : 0])
        case .setNoise(let mode):
            // Second byte is the sub-mode; cancelling needs a strength of at least 1.
            return Frame(opcode: Opcode.setNoise, payload: [mode.rawValue, mode == .cancelling ? 1 : 0])
        case .setGame(let on): return Frame(opcode: Opcode.setGame, payload: [on ? 1 : 0])
        case .setInEar(let on): return Frame(opcode: Opcode.setInEar, payload: [on ? 1 : 0])
        }
    }

    /// The read that confirms a write, so the UI shows what the buds did, not what we hoped.
    public var confirmation: [Command] {
        switch self {
        case .setNoise: return [.readNoise]
        case .setGame: return [.readGame]
        case .setInEar: return [.readInEar]
        case .setEQ: return [.readEQ]
        case .setPreset: return [.readPreset]
        case .setBoost: return [.readBoost]
        default: return []
        }
    }

    public static let readAll: [Command] = [
        .readBattery, .readNoise, .readGame, .readInEar, .listPresets, .readPreset, .readEQ, .readBoost,
    ]
}

public struct Battery: Equatable {
    public var percent: Int
    public var charging: Bool

    /// Low 7 bits are the level, the top bit is charging. Above 100 means "not known".
    init?(_ raw: UInt8) {
        let level = Int(raw & 0x7F)
        guard level <= 100 else { return nil }
        percent = level
        charging = raw & 0x80 != 0
    }
}

/// Everything the earbuds have told us. `nil` means "not reported", never "off".
public struct BudsState: Equatable {
    public var model: String?
    public var left: Battery?
    public var right: Battery?
    public var chargingCase: Battery?
    public var leftInCase: Bool?
    public var rightInCase: Bool?
    public var noise: NoiseMode?
    public var gameMode: Bool?
    public var inEarDetection: Bool?
    public var equalizer: Equalizer?
    /// Which sound preset is active. 0x3F is the custom equalizer, lower numbers are built in.
    public var soundPreset: UInt8?
    /// Presets built into the earbuds. They report numbers only, not names.
    public var builtInPresets: [UInt8] = []
    public var volumeBoost: Bool?

    /// A bud is in use when it reports a level and is not sitting in the case.
    public var isLeftInUse: Bool { left.map { !$0.charging } == true && leftInCase != true }
    public var isRightInUse: Bool { right.map { !$0.charging } == true && rightInCase != true }

    public var usesCustomEqualizer: Bool? { soundPreset.map { $0 == Equalizer.presetID } }

    public init() {}

    public mutating func apply(_ frame: Frame) {
        let p = frame.payload
        switch frame.opcode {
        case Opcode.info:
            let text = String(decoding: p, as: UTF8.self)
            if let r = text.range(of: "XT[0-9]{4}-[0-9]", options: .regularExpression) {
                model = String(text[r])
            }
        case Opcode.battery, Opcode.batteryChanged:
            // The reply to a read can be an empty ack, with the levels in a later notification.
            guard p.count >= 3 else { return }
            left = Battery(p[0])
            right = Battery(p[1])
            chargingCase = Battery(p[2])
        case Opcode.inCaseChanged:
            guard p.count >= 2 else { return }
            leftInCase = p[0] == 1
            rightInCase = p[1] == 1
        case Opcode.readNoise, Opcode.noiseChanged:
            if let first = p.first, let mode = NoiseMode(rawValue: first) { noise = mode }
        case Opcode.readGame, Opcode.gameChanged:
            // Reads answer 1/0; notifications answer 0x19/0x1A.
            switch p.first {
            case 0x01, 0x19: gameMode = true
            case 0x00, 0x1A: gameMode = false
            default: break
            }
        case Opcode.listPresets:
            // First byte is a count, then the preset numbers.
            builtInPresets = p.dropFirst().filter { $0 != Equalizer.presetID }
        case Opcode.readPreset, Opcode.presetChanged:
            if let first = p.first { soundPreset = first }
        case Opcode.readEQ, Opcode.eqChanged:
            if let eq = Equalizer(payload: p) { equalizer = eq }
        case Opcode.readBoost, Opcode.boostChanged:
            switch p.first {
            case 0x01, 0x1D: volumeBoost = true
            case 0x00, 0x1E: volumeBoost = false
            default: break
            }
        case Opcode.readInEar:
            if let first = p.first, first <= 1 { inEarDetection = first == 1 }
        default:
            break
        }
    }
}
