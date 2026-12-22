import BudsCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Asks the language model built into macOS. It runs on this Mac: no account, no cost,
/// and what you type is not sent anywhere. Returns nil when the model is not available.
enum Advisor {
    static func ask(_ prompt: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let session = LanguageModelSession(instructions: ListeningAdvice.instructions)
            do {
                let response = try await session.respond(to: prompt)
                return response.content
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }
}
