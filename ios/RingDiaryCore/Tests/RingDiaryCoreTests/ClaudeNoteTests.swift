import Foundation
import XCTest
@testable import RingDiaryCore

// The Claude note's request and the first reading of its reply (ClaudeNote). Made-up data only: the
// model id is "test-model", and no key, real or made up, appears here.

/// RingKit's golden file for the morning note (synthetic, written by tools/make_note_wording_golden.py).
private func golden() throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../RingKit/Tests/RingScoresTests/Golden/note_wording.json").standardized
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

private func json(_ data: Data) -> NSDictionary? {
    (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary
}

/// A reply body of the Messages API's shape, made up.
private func replyBody(content: [[String: Any]] = [["type": "text", "text": "Your ring's sleep record last night was {night_length}."]],
                       stop: Any? = "end_turn", usage: Any? = ["input_tokens": 1150, "output_tokens": 120],
                       type: String = "message", role: String = "assistant") -> Data {
    var body: [String: Any] = ["id": "msg_made_up", "type": type, "role": role, "content": content]
    if let stop = stop { body["stop_reason"] = stop }
    if let usage = usage { body["usage"] = usage }
    return try! JSONSerialization.data(withJSONObject: body)
}

private func errorBody(_ message: String, type: String = "invalid_request_error") -> Data {
    try! JSONSerialization.data(withJSONObject: ["type": "error", "error": ["type": type, "message": message]])
}

private func code(_ result: Result<ClaudeNote.Answer, NoteCheckCode>) -> String? {
    if case .failure(let f) = result { return f.code }
    return nil
}

final class ClaudeNoteRequestTests: XCTestCase {
    func testHeadersAreExactlyTheseSix() {
        XCTAssertEqual(ClaudeNote.headerNames,
                       ["x-api-key", "anthropic-version", "content-type", "accept", "accept-language", "user-agent"])
        XCTAssertEqual(ClaudeNote.fixedHeaders.map { "\($0.0): \($0.1)" },
                       ["anthropic-version: 2026-10-21", "content-type: application/json",
                        "accept: application/json", "accept-language: en", "user-agent: ring-note"])
        XCTAssertEqual(ClaudeNote.endpoint, "https://api.anthropic.com/v1/messages")
    }

    /// The key goes only in its own header, which the sender sets: no fixed header carries it, and the
    /// body has no field for it.
    func testKeyOnlyInItsOwnHeader() throws {
        XCTAssertEqual(ClaudeNote.headerNames.first, ClaudeNote.keyHeader)
        XCTAssertEqual(ClaudeNote.headerNames.filter { $0 == ClaudeNote.keyHeader }.count, 1)
        XCTAssertFalse(ClaudeNote.fixedHeaders.contains { $0.0 == ClaudeNote.keyHeader })
        let body = ClaudeNote.body(model: "test-model", system: "Instructions.", payload: "Phrases.\n")
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertFalse(text.contains(ClaudeNote.keyHeader))
        XCTAssertFalse(text.lowercased().contains("key"))
    }

    func testNoReservedHeaderIsSet() {
        for name in ClaudeNote.headerNames {
            XCTAssertEqual(name, name.lowercased())
            XCTAssertFalse(ClaudeNote.reservedHeaders.contains(name), name)
            XCTAssertFalse(name.hasPrefix("anthropic-beta") || name.hasPrefix("anthropic-workspace"), name)
        }
        XCTAssertTrue(ClaudeNote.reservedHeaders.contains("authorization"))
        XCTAssertEqual(Set(ClaudeNote.headerNames).count, 6)
    }

    func testBodyHasExactlyFiveFields() throws {
        let body = ClaudeNote.body(model: "test-model", system: "Instructions.", payload: "Phrases.\n")
        let obj = try XCTUnwrap(json(body))
        XCTAssertEqual(Set(obj.allKeys.compactMap { $0 as? String }),
                       ["max_tokens", "messages", "model", "output_config", "system"])
        XCTAssertEqual(obj["max_tokens"] as? Int, 2048)
        XCTAssertEqual(obj["model"] as? String, "test-model")
        XCTAssertEqual(obj["system"] as? String, "Instructions.")
        XCTAssertEqual(obj["output_config"] as? NSDictionary, ["effort": "low"])
        XCTAssertEqual(obj["messages"] as? NSArray, [["content": "Phrases.\n", "role": "user"]])
        let text = String(decoding: body, as: UTF8.self)
        for absent in ["temperature", "top_p", "top_k", "thinking", "tools", "metadata", "stream"] {
            XCTAssertFalse(text.contains("\"\(absent)\""), absent)
        }
        // Sorted keys, no spaces outside the strings.
        XCTAssertEqual(text, #"{"max_tokens":2048,"messages":[{"content":"Phrases.\n","role":"user"}],"model":"test-model","output_config":{"effort":"low"},"system":"Instructions."}"#)
    }

    /// The body for every golden case equals the request body the Python tools build, byte for byte and
    /// as parsed JSON (with the golden's model placeholder in place of a model id).
    func testRequestBodyMatchesPython() throws {
        let g = try golden()
        let instructions = try XCTUnwrap(g["instructions"] as? String)
        let model = try XCTUnwrap(g["model_placeholder"] as? String)
        let bundles = try XCTUnwrap(g["bundles"] as? [[String: Any]])
        var checked: [String] = []
        for b in bundles {
            guard let expected = b["request_body"] as? String else { continue }
            let payload = try XCTUnwrap(b["payload"] as? String)
            let body = ClaudeNote.body(model: model, system: instructions, payload: payload)
            let name = b["name"] as? String ?? "?"
            XCTAssertEqual(String(decoding: body, as: UTF8.self), expected, name)
            XCTAssertEqual(json(body), json(Data(expected.utf8)), name)
            checked.append(name)
        }
        XCTAssertTrue(checked.contains("self-test"), "\(checked)")
        XCTAssertGreaterThanOrEqual(checked.count, 31)
    }

    /// Python's json module with ensure_ascii: two-character escapes, then lower-case \u escapes for
    /// everything outside space to tilde (DEL included), with a surrogate pair past U+FFFF. The expected
    /// text is what `json.dumps` printed for the same string.
    func testEscapesLikePython() {
        let text = "a\"b\\c\nd\re\tf\u{08}g\u{0C}h\u{01}i\u{7F}j\u{E9}k\u{1F600}l/m"
        XCTAssertEqual(ClaudeNote.jsonString(text),
                       #""a\"b\\c\nd\re\tf\bg\fh\u0001i\u007fj\u00e9k\ud83d\ude00l/m""#)
        let body = ClaudeNote.body(model: "test-model", system: text, payload: "")
        XCTAssertEqual((json(body)?["system"] as? String), text)
        XCTAssertTrue(body.allSatisfy { $0 < 0x80 })
    }

    func testModelSettingRule() {
        XCTAssertEqual(ClaudeNote.validModel("test-model"), "test-model")
        XCTAssertEqual(ClaudeNote.validModel("ab"), "ab")
        XCTAssertEqual(ClaudeNote.validModel("a" + String(repeating: "b", count: 30)), "a" + String(repeating: "b", count: 30))
        XCTAssertEqual(ClaudeNote.validModel("model-2-test"), "model-2-test")
        XCTAssertNil(ClaudeNote.validModel(nil))
        XCTAssertNil(ClaudeNote.validModel(""))
        XCTAssertNil(ClaudeNote.validModel("a"))
        XCTAssertNil(ClaudeNote.validModel("Test-model"))
        XCTAssertNil(ClaudeNote.validModel("test-Model"))
        XCTAssertNil(ClaudeNote.validModel(String(repeating: "a", count: 32)))
        XCTAssertNil(ClaudeNote.validModel("-test-model"))
        XCTAssertNil(ClaudeNote.validModel("2test"))
        XCTAssertNil(ClaudeNote.validModel("test_model"))
        XCTAssertNil(ClaudeNote.validModel("test.model"))
        XCTAssertNil(ClaudeNote.validModel(" test-model"))
        XCTAssertNil(ClaudeNote.validModel("test-model\n"))
        XCTAssertNil(ClaudeNote.validModel("test-mod\u{E9}l"))
        XCTAssertNil(ClaudeNote.validModel("$(RING_NOTE_MODEL)"))   // an unexpanded build setting
    }

    func testLimitsAreTheSpecs() {
        XCTAssertEqual(ClaudeNote.apiVersion, "2026-10-21")
        XCTAssertEqual(ClaudeNote.effort, "low")
        XCTAssertEqual(ClaudeNote.maxTokens, 2048)
        XCTAssertEqual(ClaudeNote.requestTimeout, 20)
        XCTAssertEqual(ClaudeNote.resourceTimeout, 25)
        XCTAssertEqual(ClaudeNote.maxReplyBytes, 64 * 1024)
        XCTAssertEqual(ClaudeNote.minHoursBetween, 6)
        XCTAssertEqual(ClaudeNote.maxTestsPerDay, 5)
    }

    func testSheetTextHasNoEmDashOrMedicalWords() {
        XCTAssertEqual(ClaudeNote.sheetText.count, 6)
        XCTAssertEqual(ClaudeNote.sheetText.last, Wording.notMedical)
        XCTAssertTrue(ClaudeNote.sheetText[0].hasPrefix("Each morning, once last night's record is complete"))
        XCTAssertTrue(ClaudeNote.sheetText[2].hasPrefix("Where it goes: to Anthropic"))
        let words = ["diagnos", "disease", "illness", "treat", "symptom", "medical", "doctor", "clinical",
                     "accura", "precise"]
        for paragraph in ClaudeNote.sheetText {
            XCTAssertFalse(paragraph.contains("\u{2014}"), paragraph)
            XCTAssertFalse(paragraph.contains("\u{2013}"), paragraph)
            let text = paragraph.replacingOccurrences(of: "Not a medical device", with: "").lowercased()
            for w in words { XCTAssertFalse(text.contains(w), "\(paragraph) contains \(w)") }
            for w in [" he ", " she ", " his ", " her ", " him "] { XCTAssertFalse(text.contains(w), "\(paragraph): \(w)") }
            XCTAssertNil(paragraph.range(of: #"[0-9]+ ?(min|h\b|bpm|%)"#, options: .regularExpression), paragraph)
        }
    }

    /// The characters a reply may consist of and still count as empty are Python's str.isspace().
    func testSpacesAreThePythonSpaces() throws {
        let spaces = try XCTUnwrap(golden()["py_spaces"] as? [Int])
        XCTAssertEqual(ClaudeNote.pySpaces, Set(spaces.map { UInt32($0) }))
    }
}

final class ClaudeNoteReplyTests: XCTestCase {
    func testTransportReasons() {
        XCTAssertEqual(code(ClaudeNote.read(status: nil, data: nil, transport: .timedOut)), "timeout")
        XCTAssertEqual(code(ClaudeNote.read(status: nil, data: nil, transport: .offline)), "no_network")
        XCTAssertEqual(code(ClaudeNote.read(status: nil, data: nil, transport: .cancelled)), "interrupted")
        XCTAssertEqual(code(ClaudeNote.read(status: nil, data: nil, transport: .other)), "no_network")
        XCTAssertEqual(code(ClaudeNote.read(status: nil, data: nil, transport: nil)), "no_network")
        // A transport error wins over anything that came before it.
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(), transport: .cancelled)), "interrupted")
    }

    func testStatusCodesMapToReasons() {
        let rows: [(Int, String)] = [(401, "key_rejected"), (402, "credit_needed"), (403, "key_refused"),
                                     (404, "model_unavailable"), (429, "usage_limit"), (500, "service_busy"),
                                     (503, "service_busy"), (529, "service_busy"), (301, "error_reply"),
                                     (418, "error_reply"), (502, "error_reply"), (201, "error_reply")]
        for (status, reason) in rows {
            XCTAssertEqual(code(ClaudeNote.read(status: status, data: errorBody("Made up."), transport: nil)), reason, "\(status)")
            XCTAssertEqual(code(ClaudeNote.read(status: status, data: nil, transport: nil)), reason, "\(status)")
        }
        // 400: the unscoped key's message (the authentication page's wording), credit, anything else.
        let workspace = "This API key is not scoped to a workspace, so this request must include the anthropic-workspace-id header."
        XCTAssertEqual(code(ClaudeNote.read(status: 400, data: errorBody(workspace), transport: nil)), "key_needs_workspace")
        let credit = "Your credit balance is too low to access the Anthropic API."
        XCTAssertEqual(code(ClaudeNote.read(status: 400, data: errorBody(credit), transport: nil)), "credit_needed")
        XCTAssertEqual(code(ClaudeNote.read(status: 400, data: errorBody("max_tokens: too large"), transport: nil)), "error_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 400, data: Data("not json".utf8), transport: nil)), "error_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 400, data: nil, transport: nil)), "error_reply")
        // The phrase must be in error.message, not elsewhere in the body.
        let elsewhere = try! JSONSerialization.data(withJSONObject: ["type": "credit balance", "error": ["message": "Made up."]])
        XCTAssertEqual(code(ClaudeNote.read(status: 400, data: elsewhere, transport: nil)), "error_reply")
        // An error body over the limit is not read.
        let long = errorBody("credit balance " + String(repeating: "x", count: 70_000))
        XCTAssertEqual(code(ClaudeNote.read(status: 400, data: long, transport: nil)), "error_reply")
    }

    func testAnAcceptedReply() {
        let result = ClaudeNote.read(status: 200, data: replyBody(), transport: nil)
        XCTAssertEqual(try? result.get(), ClaudeNote.Answer(text: "Your ring's sleep record last night was {night_length}.",
                                                            inputTokens: 1150, outputTokens: 120))
    }

    func testThinkingBlocksAreSkipped() {
        let content: [[String: Any]] = [["type": "thinking", "thinking": "Made up.", "signature": "x"],
                                        ["type": "redacted_thinking", "data": "x"],
                                        ["type": "text", "text": "One {night_length}."],
                                        ["type": "text", "text": " Two."]]
        let result = ClaudeNote.read(status: 200, data: replyBody(content: content), transport: nil)
        XCTAssertEqual((try? result.get())?.text, "One {night_length}. Two.")
    }

    func testToolUseBlockIsAnError() {
        let content: [[String: Any]] = [["type": "text", "text": "One."], ["type": "tool_use", "id": "x", "name": "y", "input": [:]]]
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(content: content), transport: nil)), "error_reply")
        let noType: [[String: Any]] = [["text": "One."]]
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(content: noType), transport: nil)), "error_reply")
        let notText: [[String: Any]] = [["type": "text", "text": 5]]
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(content: notText), transport: nil)), "odd_reply")
    }

    func testRefusalIsDeclined() {
        let result = ClaudeNote.read(status: 200, data: replyBody(content: [], stop: "refusal"), transport: nil)
        XCTAssertEqual(result.failureValue, NoteCheckCode(code: "declined", inputTokens: 1150, outputTokens: 120))
    }

    func testMaxTokensIsAnError() {
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(stop: "max_tokens"), transport: nil)), "error_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(stop: "pause_turn"), transport: nil)), "error_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(stop: nil), transport: nil)), "error_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(stop: 1), transport: nil)), "error_reply")
        // The stop reason is looked at before the content.
        let odd = try! JSONSerialization.data(withJSONObject: ["type": "message", "role": "assistant",
                                                               "stop_reason": "max_tokens", "content": "x"])
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: odd, transport: nil)), "error_reply")
    }

    func testEmptyTextIsEmptyReply() {
        for text in ["", "   ", "\n\t", "\u{A0}\u{3000}\u{1C}"] {
            let content: [[String: Any]] = [["type": "text", "text": text]]
            XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(content: content), transport: nil)),
                           "empty_reply", text.debugDescription)
        }
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(content: []), transport: nil)), "empty_reply")
        let thinkingOnly: [[String: Any]] = [["type": "thinking", "thinking": "Made up."]]
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(content: thinkingOnly), transport: nil)), "empty_reply")
        // A zero-width space is not a Python space, so it goes on to the checks.
        let zw: [[String: Any]] = [["type": "text", "text": "\u{200B}"]]
        XCTAssertNotNil(try? ClaudeNote.read(status: 200, data: replyBody(content: zw), transport: nil).get())
    }

    func testOversizeBodyIsOddReply() {
        let big = replyBody(content: [["type": "text", "text": String(repeating: "a", count: 70_000)]])
        XCTAssertGreaterThan(big.count, ClaudeNote.maxReplyBytes)
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: big, transport: nil)), "odd_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: nil, transport: nil)), "odd_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: Data("not json".utf8), transport: nil)), "odd_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: Data([0xFF, 0xFE]), transport: nil)), "odd_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: Data("[1, 2]".utf8), transport: nil)), "odd_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(type: "error"), transport: nil)), "odd_reply")
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: replyBody(role: "user"), transport: nil)), "odd_reply")
        let noContent = try! JSONSerialization.data(withJSONObject: ["type": "message", "role": "assistant",
                                                                     "stop_reason": "end_turn"])
        XCTAssertEqual(code(ClaudeNote.read(status: 200, data: noContent, transport: nil)), "odd_reply")
    }

    func testUsageIsRead() {
        let none = ClaudeNote.read(status: 200, data: replyBody(usage: nil), transport: nil)
        XCTAssertNil((try? none.get())?.inputTokens)
        XCTAssertNil((try? none.get())?.outputTokens)
        let odd = ClaudeNote.read(status: 200, data: replyBody(usage: ["input_tokens": true, "output_tokens": -3]), transport: nil)
        XCTAssertNil((try? odd.get())?.inputTokens)
        XCTAssertNil((try? odd.get())?.outputTokens)
        let text = ClaudeNote.read(status: 200, data: replyBody(usage: ["input_tokens": "9", "output_tokens": 0]), transport: nil)
        XCTAssertNil((try? text.get())?.inputTokens)
        XCTAssertEqual((try? text.get())?.outputTokens, 0)
        let notObject = ClaudeNote.read(status: 200, data: replyBody(usage: [1, 2]), transport: nil)
        XCTAssertNil((try? notObject.get())?.inputTokens)
        // Tokens are kept with a failure that came after the body was read.
        let maxed = ClaudeNote.read(status: 200, data: replyBody(stop: "max_tokens", usage: ["input_tokens": 1100, "output_tokens": 2048]),
                                    transport: nil)
        XCTAssertEqual(maxed.failureValue, NoteCheckCode(code: "error_reply", inputTokens: 1100, outputTokens: 2048))
        // None with a status failure: no body was read.
        XCTAssertEqual(ClaudeNote.read(status: 429, data: nil, transport: nil).failureValue, NoteCheckCode(code: "usage_limit"))
    }
}

private extension Result {
    var failureValue: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}
