import Foundation

/// The 10-band custom equalizer.
///
/// Payload (173 bytes, little-endian): 0x3F, pre-amp Float, post-amp Float, band count Int32,
/// then per band: filter type Int32, gain Float, frequency Float, Q Float.
///
/// We keep the bytes the earbuds sent and change only the gains, so their own
/// frequencies and filter settings are never overwritten by our guesses.
public struct Equalizer: Equatable {
    /// The preset number that means "use this equalizer". Writing gains only stores them;
    /// they are silent until this preset is selected.
    public static let presetID: UInt8 = 0x3F
    public static let bandCount = 10
    public static let gainRange: ClosedRange<Float> = -3...3
    private static let size = 173

    public private(set) var payload: [UInt8]

    /// Nil unless this is exactly the layout we understand.
    public init?(payload: [UInt8]) {
        guard payload.count == Self.size, payload[0] == Self.presetID,
              Self.word(payload, 9) == UInt32(Self.bandCount) else { return nil }
        self.payload = payload
    }

    public var gains: [Float] {
        get {
            (0..<Self.bandCount).map {
                let gain = Float(bitPattern: Self.word(payload, 17 + $0 * 16))
                return gain.isFinite ? gain.clamped(to: Self.gainRange) : 0
            }
        }
        set {
            for (i, gain) in newValue.prefix(Self.bandCount).enumerated() {
                let bits = (gain.isFinite ? gain.clamped(to: Self.gainRange) : 0).bitPattern
                for b in 0..<4 { payload[17 + i * 16 + b] = UInt8(truncatingIfNeeded: bits >> (8 * b)) }
            }
        }
    }

    public var frequencies: [Float] {
        (0..<Self.bandCount).map { Float(bitPattern: Self.word(payload, 21 + $0 * 16)) }
    }

    public func with(gains: [Float]) -> Equalizer {
        var copy = self
        copy.gains = gains
        return copy
    }

    private static func word(_ p: [UInt8], _ at: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(p[at + $1]) << (8 * UInt32($1)) }
    }
}

public struct SoundPreset: Identifiable {
    public let id: String
    public let title: String
    public let gains: [Float]

    public static let all: [SoundPreset] = [
        .init(id: "flat", title: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        .init(id: "bass", title: "More bass", gains: [3, 3, 2, 1, 0, 0, 0, 0, 0, 0]),
        .init(id: "vocal", title: "Clear voices", gains: [-2, -1.5, -1, 0, 1, 2, 2.5, 2, 0.5, 0]),
        .init(id: "treble", title: "More treble", gains: [0, 0, 0, 0, 0, 0.5, 1, 2, 3, 3]),
    ]

    /// The preset these gains belong to, allowing for rounding inside the earbuds.
    public static func matching(_ gains: [Float]) -> SoundPreset? {
        all.first { zip($0.gains, gains).allSatisfy { abs($0 - $1) < 0.2 } }
    }
}

private extension Float {
    func clamped(to range: ClosedRange<Float>) -> Float {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
