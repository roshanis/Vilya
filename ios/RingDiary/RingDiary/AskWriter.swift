import Foundation
import RingDiaryCore
import RingKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Ask Raavu's two small jobs for Apple's on-device model (Apple Intelligence, iOS 26 and later): sort a
/// typed question into one of `AskRaavu`'s fixed labels, and word the facts as a short answer. The model runs
/// on the phone; nothing is sent anywhere. Each job is one fresh session, plain text (never guided generation,
/// which makes refusals more likely), greedy, with a time limit. Every failure returns nil, and the caller
/// falls back to the fixed keywords and the plain facts (`AskRaavu.match`, `AskFacts.plain`).
enum AskWriter {
    static let sortSeconds = 12.0
    static let wordSeconds = 20.0

    static var available: Bool { AppleNoteWriter.availability() == .available }

    /// The question for `text`, or nil when the model is unavailable, fails, or answers "none".
    static func sort(_ text: String) async -> (query: AskQuery?, reason: String) {
#if canImport(FoundationModels)
        guard #available(iOS 26.0, *), available else { return (nil, "model_unavailable") }
        do {
            let reply = try await AppleNoteWriter.withTimeout(sortSeconds) {
                try await ask(instructions: AskRaavu.sortInstructions, prompt: String(text.prefix(300)), tokens: 16)
            }
            return (AskRaavu.label(of: reply), "ok")
        } catch is AppleNoteWriter.TimedOut {
            return (nil, "timeout")
        } catch {
            return (nil, AppleNoteWriter.reasonCode(error))
        }
#else
        return (nil, "model_unavailable")
#endif
    }

    /// The worded answer, already through `AskCheck.check`, or nil.
    static func word(question: String, facts: AskFacts) async -> String? {
#if canImport(FoundationModels)
        guard #available(iOS 26.0, *), available else { return nil }
        let prompt = AskRaavu.wordPrompt(question: question, facts: facts)
        guard let reply = try? await AppleNoteWriter.withTimeout(wordSeconds, {
            try await ask(instructions: AskRaavu.wordInstructions, prompt: prompt, tokens: 220)
        }) else { return nil }
        return try? AskCheck.check(reply, lines: facts.lines, question: question).get()
#else
        return nil
#endif
    }

#if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func ask(instructions: String, prompt: String, tokens: Int) async throws -> String {
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: tokens)
        return try await session.respond(to: prompt, options: options).content
    }
#endif
}
