// The Apple on-device note trial (see Package.swift). It answers one question before any app change
// relies on it: can Apple's on-device model word the morning note well enough that the phone's own
// checks accept it?
//
// It runs the 30 made-up mornings the golden file marks "send" three ways (A, D, E):
//   A. the first instructions, greedy (the first Mac trial gave 17 of 30), for comparison;
//   D. the focused instructions (AppleNoteWording.focusedInstructions), greedy;
//   E. the focused instructions, default sampling, up to three tries (the app could do the same).
// For each it prints counts by reason code, the slowest reply in seconds, and a few replies. Every
// bundle is made up (Golden/note_wording.json says so), so the replies may be shown.
//
// The phone's own model can differ from this Mac's: Apple gives each device one on-device model,
// and a Mac can have a larger one than an iPhone 15 Pro. A pass here is necessary, not sufficient.
//
// Gate (the same as the Claude trial's): at least 27 of 30 accepted in D or E, no reply slower than
// 15 s. Exit status 0 when the gate passes, 1 when it does not, 2 when the model is unavailable.
import Foundation
import FoundationModels
import RingKit

// MARK: the golden bundles

func goldenURL() -> URL {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    return here.appendingPathComponent("ios/RingKit/Tests/RingScoresTests/Golden/note_wording.json")
}

func str(_ any: Any?) -> String? { any as? String }

func bundle(_ j: [String: Any]) -> NoteBundle {
    let f = j["facts"] as? [String: Any] ?? [:]
    let v = j["values"] as? [String: Any] ?? [:]
    let facts = NoteFacts(dataStage: str(f["data_stage"]) ?? "?", lastNight: str(f["last_night"]) ?? "?",
                          shortNight: f["short_night"] as? Bool, nightLengthVsUsual: str(f["night_length_vs_usual"]),
                          bedtimeVsUsual: str(f["bedtime_vs_usual"]), stepsYesterday: str(f["steps_yesterday"]) ?? "?",
                          stepsYesterdayVsUsual: str(f["steps_yesterday_vs_usual"]),
                          bodySignals: f["body_signals"] as? Bool ?? false, suggestion: str(f["suggestion"]) ?? "?")
    let values = NoteValues(bedtime: str(v["bedtime"]), wakeTime: str(v["wake_time"]), nightLength: str(v["night_length"]),
                            usualNightLength: str(v["usual_night_length"]), usualBedtime: str(v["usual_bedtime"]),
                            stepsYesterday: str(v["steps_yesterday"]))
    let day = str(j["day"]).flatMap { RingDay(iso: $0) } ?? RingDay(year: 2026, month: 1, day: 1)!
    return NoteBundle(day: day, facts: facts, values: values,
                      local: NoteLocal(baselineNights: 0, nightsRecorded: 0, nightsRecordedText: "", bodyInputs: nil))
}

func sentBundles() -> [(name: String, bundle: NoteBundle, payload: String)] {
    guard let data = try? Data(contentsOf: goldenURL()),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let list = root["bundles"] as? [[String: Any]] else {
        print("Could not read \(goldenURL().path). Run this from the repository root.")
        exit(2)
    }
    var out: [(String, NoteBundle, String)] = []
    for entry in list where entry["send"] as? Bool == true {
        guard let b = entry["bundle"] as? [String: Any], let payload = str(entry["payload"]) else { continue }
        let made = bundle(b)
        // The payload the phone would send must be the golden's, byte for byte.
        guard NoteWording.payload(made.facts) == payload, NoteWording.checkPayload(payload) else {
            print("The golden payload of \(str(entry["name"]) ?? "?") differs from NoteWording.payload. Stopping.")
            exit(2)
        }
        out.append((str(entry["name"]) ?? "?", made, payload))
    }
    return out
}

// MARK: one reply

struct Outcome {
    let code: String          // "ok" or a reason code
    let reply: String?
    let final: String?
    let seconds: Double
}

/// A reply that took over twice the phone's limit (40 s); the gate already fails at 15 s.
struct TrialTimeout: Error {}

/// The reason code of an error from the framework. Matched by name, so the trial builds on SDKs that
/// spell the error type differently.
func errorCode(_ error: Error) -> String {
    let text = String(describing: error).lowercased()
    if text.contains("refusal") { return "model_refused" }
    if text.contains("guardrail") { return "guardrail" }
    if text.contains("context") { return "context_too_long" }
    if text.contains("rate") { return "rate_limited" }
    if text.contains("assets") || text.contains("unavailable") { return "model_unavailable" }
    return "model_error"
}

/// samplingMode: is the label from macOS 26.0 on; sampling: is deprecated in the 27 SDK.
func generationOptions(greedy: Bool) -> GenerationOptions {
    let most = AppleNoteWording.maxReplyTokens
    return greedy ? GenerationOptions(samplingMode: .greedy, maximumResponseTokens: most)
                  : GenerationOptions(maximumResponseTokens: most)
}

func ask(_ model: SystemLanguageModel, instructions: String, payload: String, bundle: NoteBundle,
         greedy: Bool) async -> Outcome {
    let session = LanguageModelSession(model: model, instructions: instructions)
    let options = generationOptions(greedy: greedy)
    let start = Date()
    do {
        let reply = try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await session.respond(to: payload, options: options).content }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(AppleNoteWording.timeoutSeconds * 2 * 1_000_000_000))
                throw TrialTimeout()
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
        let seconds = Date().timeIntervalSince(start)
        switch NoteWording.check(reply: reply, bundle: bundle) {
        case .success(let accepted): return Outcome(code: "ok", reply: reply, final: accepted.final, seconds: seconds)
        case .failure(let failure): return Outcome(code: failure.code, reply: reply, final: nil, seconds: seconds)
        }
    } catch is TrialTimeout {
        return Outcome(code: "timeout", reply: nil, final: nil, seconds: Date().timeIntervalSince(start))
    } catch {
        return Outcome(code: errorCode(error), reply: nil, final: nil, seconds: Date().timeIntervalSince(start))
    }
}

// MARK: a pass

struct PassResult {
    let accepted: Int
    let slowest: Double
}

func run(_ title: String, model: SystemLanguageModel, instructions: String,
         bundles: [(name: String, bundle: NoteBundle, payload: String)],
         greedy: Bool, tries: Int, showAll: Bool) async -> PassResult {
    print("\n== \(title) ==")
    var counts: [String: Int] = [:]
    var slowest = 0.0
    var accepted = 0
    var shownBad = 0, shownGood = 0
    for item in bundles {
        var last: Outcome?
        for attempt in 1...tries {
            let outcome = await ask(model, instructions: instructions, payload: item.payload, bundle: item.bundle,
                                    greedy: greedy)
            slowest = max(slowest, outcome.seconds)
            last = outcome
            if outcome.code == "ok" {
                if attempt > 1 { counts["ok after a retry", default: 0] += 1 }
                break
            }
        }
        guard let outcome = last else { continue }
        counts[outcome.code, default: 0] += 1
        if outcome.code == "ok" { accepted += 1 }
        let show = showAll || (outcome.code == "ok" ? shownGood < 3 : shownBad < 6)
        if show {
            if outcome.code == "ok" { shownGood += 1 } else { shownBad += 1 }
            print("- \(item.name): \(outcome.code)")
            if let reply = outcome.reply { print("  reply: \(reply.replacingOccurrences(of: "\n", with: " / "))") }
            if let final = outcome.final { print("  note:  \(final)") }
        }
    }
    print("Accepted \(accepted) of \(bundles.count). Slowest reply \(String(format: "%.1f", slowest)) s.")
    for (code, n) in counts.sorted(by: { $0.key < $1.key }) { print("  \(code): \(n)") }
    return PassResult(accepted: accepted, slowest: slowest)
}

// MARK: main

setvbuf(stdout, nil, _IOLBF, 0)   // line by line, so the log is complete if the run is stopped
let showAll = CommandLine.arguments.contains("--show-all")
print("Apple on-device note trial. Made-up mornings only; nothing leaves this Mac.")
print("System: \(ProcessInfo.processInfo.operatingSystemVersionString)")

let standard = SystemLanguageModel.default
switch standard.availability {
case .available:
    print("Apple's on-device model: available.")
case .unavailable(let reason):
    print("Apple's on-device model is unavailable: \(reason). Stopping.")
    exit(2)
@unknown default:
    print("Apple's on-device model: unknown availability. Stopping.")
    exit(2)
}

let bundles = sentBundles()
print("Bundles: \(bundles.count). Instructions: \(AppleNoteWording.instructions.count) characters.")

let first = AppleNoteWording.instructions, focused = AppleNoteWording.focusedInstructions
print("Focused instructions: \(focused.count) characters.")
let a = await run("A. first instructions, greedy (for comparison)", model: standard, instructions: first,
                  bundles: bundles, greedy: true, tries: 1, showAll: showAll)
let d = await run("D. focused instructions, greedy", model: standard, instructions: focused, bundles: bundles,
                  greedy: true, tries: 1, showAll: showAll)
let e = await run("E. focused instructions, default sampling, up to three tries", model: standard,
                  instructions: focused, bundles: bundles, greedy: false, tries: 3, showAll: showAll)

let gateD = d.accepted >= 27 && d.slowest < 15
let gateE = e.accepted >= 27 && e.slowest < 15
print("\nGate (27 of 30 accepted, slowest under 15 s): D \(gateD ? "PASS" : "FAIL"), E \(gateE ? "PASS" : "FAIL"). "
      + "A, for comparison: \(a.accepted) of \(bundles.count).")
exit(gateD || gateE ? 0 : 1)
