import Foundation
import RingDiaryCore
import RingKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The one place in the app that hands anything to Apple's on-device model (Apple Intelligence, the
/// Foundation Models framework, iOS 26 and later). The model runs on the phone itself: nothing here
/// sends anything anywhere. It gets the fixed phrases of the morning note (`NoteWording.payload`, no
/// numbers) with `AppleNoteWording.chosen` (the focused instructions), and its reply is kept only if it passes every check
/// (`NoteWording.check`), which then puts the phone's own values in. On iOS 18 to 25, on an iPhone that
/// can't run Apple Intelligence, or while it is off or still downloading, nothing is asked and the
/// plain note stays.
enum AppleNoteWriter {
    /// Whether the model can run now.
    static func availability() -> AppleModelAvailability {
#if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible: return .deviceNotEligible
                case .appleIntelligenceNotEnabled: return .notEnabled
                case .modelNotReady: return .notReady
                @unknown default: return .unknown
                }
            @unknown default:
                return .unknown
            }
        }
#endif
        return .needsNewerSystem
    }

    /// Asks the model once for `bundle`'s note and checks the reply. Never throws: every failure is a
    /// reason code (`AppleNoteState.modelReasons`, or a check's code).
    static func word(bundle: NoteBundle, payload: String, facts: String, values: String) async -> AppleNoteTry {
        let start = Date()
        func attempt(_ reason: String, _ text: String? = nil) -> AppleNoteTry {
            AppleNoteTry(facts: facts, values: values, reason: reason, aiText: text,
                         seconds: (Date().timeIntervalSince(start) * 10).rounded() / 10)
        }
#if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else { return attempt("model_unavailable") }
        let reply: String
        do {
            reply = try await withTimeout(AppleNoteWording.timeoutSeconds) { try await ask(payload) }
        } catch is TimedOut {
            return attempt("timeout")
        } catch is CancellationError {
            return attempt("interrupted")
        } catch {
            return attempt(reasonCode(error))
        }
        switch NoteWording.check(reply: reply, bundle: bundle) {
        case .success(let accepted): return attempt(PhoneNoteRecord.accepted, accepted.final)
        case .failure(let failure): return attempt(failure.code)
        }
#else
        return attempt("model_unavailable")
#endif
    }

#if canImport(FoundationModels)
    /// One fresh session per note, so nothing of an earlier day is in its context. Plain text, never
    /// guided generation (Apple: guided generation makes refusals more likely). Greedy, so the same facts
    /// give the same words.
    @available(iOS 26.0, *)
    private static func ask(_ payload: String) async throws -> String {
        let session = LanguageModelSession(model: SystemLanguageModel.default,
                                           instructions: AppleNoteWording.chosen)
        // sampling: is the label every SDK from iOS 26 has. The iPhoneOS 27.2 SDK adds samplingMode: and
        // only warns about this one; Xcode 26 (the build check) does not know samplingMode: at all.
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: AppleNoteWording.maxReplyTokens)
        return try await session.respond(to: payload, options: options).content
    }
#endif

    struct TimedOut: Error {}

    /// `work`, or `TimedOut` after `seconds`, whichever comes first (also used by AskWriter). Not a task group, which would wait
    /// for `work` to finish even after the time ran out if the model ignores cancellation: here the caller
    /// gets `TimedOut` on time, `work` is cancelled, and whatever it returns later is dropped.
    static func withTimeout<T: Sendable>(_ seconds: Double,
                                                 _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = Once()
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<T, Error>) in
            let worker = Task {
                do {
                    let value = try await work()
                    if once.claim() { done.resume(returning: value) }
                } catch {
                    if once.claim() { done.resume(throwing: error) }
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if once.claim() {
                    worker.cancel()
                    done.resume(throwing: TimedOut())
                }
            }
        }
    }

    /// True for the first caller only, so the continuation above is resumed exactly once.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if taken { return false }
            taken = true
            return true
        }
    }

    /// The reason code of an error from the framework, matched by name so that it holds across SDKs that
    /// spell the error type differently (`LanguageModelSession.GenerationError`, `LanguageModelError`).
    static func reasonCode(_ error: Error) -> String {
        let text = String(describing: error).lowercased()
        if text.contains("refusal") { return "model_refused" }
        if text.contains("guardrail") { return "guardrail" }
        if text.contains("context") { return "context_too_long" }
        if text.contains("rate") { return "rate_limited" }
        if text.contains("assets") || text.contains("unavailable") { return "model_unavailable" }
        return "model_error"
    }
}
