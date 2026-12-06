import Foundation

// The Claude note's request and the first reading of its reply, as data only (the morning note spec,
// sections 3.4, 3.7 and 3.9). Nothing here sends anything: this file has no network code and holds no
// key. The app's sender (a later change) builds the one request from these constants, puts the key it
// reads from the Keychain into the `keyHeader` header itself, and hands what came back to `read`.
// Source of truth for the request and for checks M1 to M4: tools/note_trial.py (headers, request_body,
// read_reply), which sends the same request from the Mac. The request body is checked byte for byte
// against RingKit's Golden/note_wording.json, written by tools/make_note_wording_golden.py.
// Pure: no network, no file, no clock.

/// Why the Claude note's reply was not used, as one of the phone's reason codes (`Wording.noteReason`).
/// RingDiaryCore's own type, because RingDiaryCore does not depend on RingKit. When the reply came back
/// whole enough to say so, the token counts are kept too (the "What was sent" sheet shows them).
public struct NoteCheckCode: Error, Equatable, Sendable {
    public let code: String
    public let inputTokens: Int?
    public let outputTokens: Int?

    public init(code: String, inputTokens: Int? = nil, outputTokens: Int? = nil) {
        self.code = code
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

public enum ClaudeNote {
    // MARK: the request (spec 3.4)

    public static let endpoint = "https://api.anthropic.com/v1/messages"
    public static let apiVersion = "2026-10-21"
    /// The header that carries the person's key. Its value is never in this package: the sender sets it
    /// from the Keychain, first, before the five `fixedHeaders`.
    public static let keyHeader = "x-api-key"
    public static let userAgent = "ring-note"
    public static let effort = "low"
    public static let maxTokens = 2048
    public static let requestTimeout: Double = 20
    public static let resourceTimeout: Double = 25
    public static let maxReplyBytes = 65_536
    public static let minHoursBetween: Double = 6
    public static let maxTestsPerDay = 5
    /// Headers Apple reserves for the system, in lower case. The app sets none of them.
    public static let reservedHeaders: Set<String> = ["authorization", "content-length", "connection", "host",
                                                      "proxy-authenticate", "proxy-authorization", "www-authenticate"]

    /// The five headers after `keyHeader`, names and values, in this order. Fixed values only, so the
    /// phone's language and region and the app's real name are not sent.
    public static let fixedHeaders: [(String, String)] = [
        ("anthropic-version", apiVersion),
        ("content-type", "application/json"),
        ("accept", "application/json"),
        ("accept-language", "en"),
        ("user-agent", userAgent),
    ]

    /// The names of the six headers the app sets, in order: `keyHeader`, then `fixedHeaders`.
    public static var headerNames: [String] { [keyHeader] + fixedHeaders.map { $0.0 } }

    /// A model id this build may send, or nil: 2 to 31 characters, a lower-case letter first, then
    /// lower-case letters, digits and dashes (the Mac's rule, morning_note.py `_MODEL_SETTING_RE`). Not
    /// trimmed: a setting with a space in it is refused, as on the Mac.
    public static func validModel(_ id: String?) -> String? {
        guard let id = id else { return nil }
        let scalars = Array(id.unicodeScalars)
        guard (2...31).contains(scalars.count), let first = scalars.first, ("a"..."z").contains(first) else { return nil }
        for s in scalars.dropFirst() where !(("a"..."z").contains(s) || ("0"..."9").contains(s) || s == "-") {
            return nil
        }
        return id
    }

    /// The request body: exactly five fields, sorted keys, no spaces, every character outside printable
    /// ASCII written as an escape. The same bytes as Python's
    /// `json.dumps(..., sort_keys=True, separators=(",", ":"))` in tools/note_trial.py, on every platform.
    public static func body(model: String, system: String, payload: String) -> Data {
        var out = "{\"max_tokens\":\(maxTokens),"
        out += "\"messages\":[{\"content\":" + jsonString(payload) + ",\"role\":\"user\"}],"
        out += "\"model\":" + jsonString(model) + ","
        out += "\"output_config\":{\"effort\":" + jsonString(effort) + "},"
        out += "\"system\":" + jsonString(system) + "}"
        return Data(out.utf8)
    }

    /// A JSON string as Python's json module writes it with `ensure_ascii`: the two-character escapes for
    /// `"`, `\`, backspace, form feed, line feed, carriage return and tab, and `\uXXXX` (lower-case hex,
    /// UTF-16, so a pair for characters past U+FFFF) for everything else outside space to tilde.
    static func jsonString(_ text: String) -> String {
        var out = "\""
        for unit in text.utf16 {
            switch unit {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x20...0x7E: out.unicodeScalars.append(Unicode.Scalar(UInt8(unit)))
            default:
                let hex = String(unit, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            }
        }
        return out + "\""
    }

    // MARK: the reply (spec 3.7)

    /// How the request ended when no status came back. The sender sorts the system's errors into these.
    public enum Transport: Equatable, Sendable {
        /// The request or resource time ran out.
        case timedOut
        /// No connection: offline, the host could not be found or reached, the connection was lost, or
        /// data is not allowed.
        case offline
        /// The app went to the background, or the person switched the note off.
        case cancelled
        /// Any other error.
        case other
    }

    /// A reply that passed M1 to M4: the joined text of its text blocks, to go through checks 3 to 16.
    public struct Answer: Equatable, Sendable {
        public let text: String
        public let inputTokens: Int?
        public let outputTokens: Int?

        public init(text: String, inputTokens: Int?, outputTokens: Int?) {
            self.text = text
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
        }
    }

    /// Status codes and their reason codes (M1), other than 200 and 400.
    public static let statusReasons: [Int: String] = [
        401: "key_rejected", 402: "credit_needed", 403: "key_refused", 404: "model_unavailable",
        429: "usage_limit", 500: "service_busy", 503: "service_busy", 529: "service_busy",
    ]

    /// Transport and M1 to M4 (spec 3.7). `.failure` carries the reason code. An error body is read only
    /// to look for two phrases and is then dropped; nothing of it is kept.
    public static func read(status: Int?, data: Data?, transport: Transport?) -> Result<Answer, NoteCheckCode> {
        if let transport = transport {
            switch transport {
            case .timedOut: return .failure(NoteCheckCode(code: "timeout"))
            case .offline, .other: return .failure(NoteCheckCode(code: "no_network"))
            case .cancelled: return .failure(NoteCheckCode(code: "interrupted"))
            }
        }
        guard let status = status else { return .failure(NoteCheckCode(code: "no_network")) }
        if status != 200 {                                                                  // M1
            if status == 400 {
                let message = errorMessage(data)
                if message.contains("anthropic-workspace-id") { return .failure(NoteCheckCode(code: "key_needs_workspace")) }
                if message.contains("credit balance") { return .failure(NoteCheckCode(code: "credit_needed")) }
                return .failure(NoteCheckCode(code: "error_reply"))
            }
            return .failure(NoteCheckCode(code: statusReasons[status] ?? "error_reply"))
        }
        guard let data = data, data.count <= maxReplyBytes,                                 // M2
              case .object(let reply)? = JSONValue.parse(data),
              reply["type"] == .string("message"), reply["role"] == .string("assistant") else {
            return .failure(NoteCheckCode(code: "odd_reply"))
        }
        let inputTokens = count(reply["usage"], "input_tokens")
        let outputTokens = count(reply["usage"], "output_tokens")
        func fail(_ code: String) -> Result<Answer, NoteCheckCode> {
            .failure(NoteCheckCode(code: code, inputTokens: inputTokens, outputTokens: outputTokens))
        }
        let stop: String?
        if case .string(let s)? = reply["stop_reason"] { stop = s } else { stop = nil }
        if stop == "refusal" { return fail("declined") }                                    // M3
        if stop != "end_turn" { return fail("error_reply") }
        guard case .array(let blocks)? = reply["content"] else { return fail("odd_reply") } // M4
        var text = ""
        for block in blocks {
            var kind: String?
            var blockText: JSONValue?
            if case .object(let fields) = block {
                if case .string(let k)? = fields["type"] { kind = k }
                blockText = fields["text"]
            }
            if kind == "thinking" || kind == "redacted_thinking" { continue }
            if kind != "text" { return fail("error_reply") }
            guard case .string(let piece)? = blockText else { return fail("odd_reply") }
            text += piece
        }
        if text.unicodeScalars.allSatisfy({ pySpaces.contains($0.value) }) { return fail("empty_reply") }
        return .success(Answer(text: text, inputTokens: inputTokens, outputTokens: outputTokens))
    }

    /// The characters Python's `str.strip()` removes (`str.isspace`), so a reply of only these is empty
    /// on the phone exactly when it is on the Mac. RingKit's `NoteWording.pySpaces` is the same set; the golden
    /// file lists it (`py_spaces`).
    static let pySpaces: Set<UInt32> = [
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x1C, 0x1D, 0x1E, 0x1F, 0x20, 0x85, 0xA0, 0x1680,
        0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A,
        0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
    ]

    /// `error.message` of an error body, or "" (too long, not JSON, or no such text).
    private static func errorMessage(_ data: Data?) -> String {
        guard let data = data, data.count <= maxReplyBytes,
              case .object(let body)? = JSONValue.parse(data),
              case .object(let error)? = body["error"],
              case .string(let message)? = error["message"] else { return "" }
        return message
    }

    /// A whole number of tokens of `usage`, or nil when it is missing, not a whole number, or negative.
    private static func count(_ usage: JSONValue?, _ name: String) -> Int? {
        guard case .object(let fields)? = usage, case .int(let n)? = fields[name], n >= 0 else { return nil }
        return n
    }

    // MARK: the switch-on sheet (spec 3.9)

    /// The six paragraphs of the "Let Claude word your note" sheet, exactly, in order. docs/PRIVACY.md
    /// repeats them word for word.
    public static let sheetText: [String] = [
        "Each morning, once last night's record is complete and you open the app, this phone sends Claude a few fixed phrases, such as \"shorter than your usual\" followed by a blank for your usual length. Claude joins them into sentences. This phone checks the reply and puts your own values in the blanks.",
        "What is sent: those phrases and the same fixed instructions every day. No numbers: no times, sleep lengths, steps, scores, heart rate, HRV, blood oxygen or temperature. No name and no ring name. The phrases can still say things like \"a short night\" or \"later than your usual\".",
        "Where it goes: to Anthropic, the company that makes Claude, over an encrypted connection, at most once a day, and only while the app is open on screen. Anthropic also sees this phone's internet address, standard technical details of the connection, which Anthropic account the key belongs to, and roughly when you open the app each morning. By default, Anthropic deletes what its API receives within 30 days (longer if a request is flagged under its usage policy, or if the law requires it), and does not use it to train its models.",
        "What it costs: this uses your own Anthropic key, paid from credit you buy at platform.claude.com. It is separate from a Claude subscription, but if your Claude plan includes API credit, that credit is used first. One note a day costs well under $1 a month. Credit you buy is not refunded and expires after a year. Leave auto-reload off, and you can never spend more than the credit you bought. When it runs out, you see the plain note.",
        "When you see it: if you open the app before last night's record is complete, you see the plain note first, and Claude's wording at a later open. If anything goes wrong, you see the plain note, as today. Tap the note's last line to see exactly what was sent and what came back. You can switch this off at any time.",
        Wording.notMedical,
    ]
}

/// Any JSON value, read leniently so that a reply of an unexpected shape becomes a reason code rather
/// than an error. Numbers that are whole are `.int`; true and false are never numbers.
enum JSONValue: Equatable, Decodable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? c.decode(Int.self) {
            self = .int(i)
        } else if let d = try? c.decode(Double.self) {
            self = .double(d)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    /// The value in `data`, or nil when it is not JSON (or not UTF-8).
    static func parse(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}
