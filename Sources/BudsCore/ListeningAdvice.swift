import Foundation

/// A suggested sound and noise mode for something the user is about to play.
public struct ListeningAdvice {
    public let preset: SoundPreset
    public let noise: NoiseMode
    public let reason: String
    public let isFromAI: Bool

    public static let instructions = """
    You choose earbud settings. Reply with exactly three lines and nothing else:
    PRESET: one of flat, bass, vocal, treble
    NOISE: one of off, cancelling, transparency
    WHY: one short sentence
    Guidance: vocal suits speech, podcasts, lectures and calls. bass suits hip-hop, electronic \
    and action films. treble suits acoustic and classical detail. flat suits mixed or unknown content. \
    Use cancelling in noisy places, transparency when the user must hear their surroundings, \
    and off in quiet places or when battery matters.
    """

    /// Accepts only answers from the allowed list, since a language model can say anything.
    public init?(reply: String) {
        var fields: [String: String] = [:]
        for line in reply.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].uppercased().filter(\.isLetter)
            fields[key] = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " *`\"."))
        }
        guard let presetID = fields["PRESET"]?.lowercased(),
              let preset = SoundPreset.all.first(where: { $0.id == presetID }) else { return nil }
        switch fields["NOISE"]?.lowercased() {
        case "off": noise = .off
        case "cancelling", "canceling": noise = .cancelling
        case "transparency": noise = .transparency
        default: return nil
        }
        self.preset = preset
        reason = String((fields["WHY"] ?? "").prefix(200))
        isFromAI = true
    }

    /// Simple rules for Macs where the built-in model is unavailable.
    public init(basicFor text: String) {
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        func mentions(_ list: [String]) -> Bool { !words.isDisjoint(with: list) }
        let id: String
        if mentions(["podcast", "lecture", "interview", "audiobook", "news", "call", "meeting", "tutorial", "speech"]) {
            id = "vocal"
        } else if mentions(["hip", "hop", "rap", "edm", "techno", "house", "dance", "action", "bass", "trap", "party"]) {
            id = "bass"
        } else if mentions(["classical", "acoustic", "piano", "violin", "guitar", "jazz", "ghazal"]) {
            id = "treble"
        } else {
            id = "flat"
        }
        preset = SoundPreset.all.first { $0.id == id } ?? SoundPreset.all[0]
        noise = mentions(["walking", "road", "street", "cycling"]) ? .transparency
            : mentions(["train", "metro", "bus", "flight", "plane", "noisy", "cafe", "office"]) ? .cancelling : .off
        reason = "Matched from words in your description."
        isFromAI = false
    }

    private init(_ preset: SoundPreset, _ noise: NoiseMode, _ reason: String, _ isFromAI: Bool) {
        self.preset = preset
        self.noise = noise
        self.reason = reason
        self.isFromAI = isFromAI
    }

    /// Battery is a hard rule in code, not something to hope the model remembers.
    public func respecting(lowestBattery: Int?) -> ListeningAdvice {
        guard let level = lowestBattery, level <= 20, noise != .off else { return self }
        return ListeningAdvice(preset, .off, reason + " Noise control is left off because a bud is at \(level)%.", isFromAI)
    }
}
