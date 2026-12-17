// AskCheck: the check every answer Apple Intelligence words for Ask Raavu must pass before the iPhone shows it
// (the facts come from RingDiaryCore's AskRaavu; the model may only word them). It lives here, next to the
// morning note's own checks (NoteWording), and works the same way: a list of the words an answer may use.
import Foundation

public enum AskCheck {
    public enum Failure: String, Error, Equatable, Sendable {
        case empty, tooLong = "too_long", newNumber = "new_number", newWord = "new_word", noNumber = "no_number"
    }
    /// The longest worded answer shown.
    public static let maxCharacters = 700
    /// Words an answer may use besides those in the facts: joining words and plain nouns and verbs about
    /// nights. Words that say which way something went or how it compares (more, less, earlier, later,
    /// higher, lower, longer, shorter, better, same, different, not, no, after, before and the like) are
    /// left out on purpose, so they pass only where the facts hold them: an answer cannot turn "less" into
    /// "more" with a word of its own. A word outside both fails the check, as the morning note's own check
    /// does (`NoteWording.allowedWords`), so the model cannot bring in a word about health either.
    /// Not caught: an answer that keeps the facts' own words and numbers but puts two numbers in each
    /// other's places; "Show the numbers" sits under every worded answer for that reason.
    public static let allowedWords: Set<String> = [
        "a", "about", "across", "again", "against", "all", "also", "am", "an", "and", "any", "are", "around", "as",
        "at", "asleep", "average", "averaged", "bed", "bedtime", "be", "been", "being", "between", "both", "by",
        "can", "come", "compare", "compared", "comparing", "consider", "could", "data", "day", "days", "did", "do",
        "does", "each", "either", "else", "evening", "evenings", "every", "few", "for", "from", "fully",
        "generally", "get", "getting", "had", "has", "have", "help", "helps", "here", "hour", "hours", "how", "i",
        "idea", "if", "in", "into", "is", "it", "its", "just", "keep", "keeping", "last", "like", "likely",
        "little", "look", "looked", "looks", "m", "h", "bpm", "made", "makes", "many", "may", "maybe", "means",
        "might", "minute", "minutes", "morning", "mornings", "my", "next", "night", "nights", "notice", "noticed", "now",
        "of", "often", "on", "one", "or", "other", "others", "our", "out", "overall", "past", "pattern",
        "per", "perhaps", "period", "recent", "recently", "recorded", "rest", "rested", "roughly", "routine", "saw",
        "see", "seem", "seems", "should", "show", "showed", "shows", "since", "slept", "sleep", "sleeping", "so",
        "some", "such", "than", "that", "the", "their", "them", "then", "there", "these", "they", "this", "those",
        "time", "times", "to", "together", "total", "tracker", "try", "trying", "typical", "typically", "usual", "usually", "was",
        "way", "we", "week", "weekend", "weekends", "weeks", "went", "were", "what", "when", "where", "whether",
        "which", "while", "with", "within", "woke", "wake", "waking", "worth", "would", "you", "your", "yours", "s",
        "t", "re", "ve", "ll", "d",
    ]

    /// The words of `text`: runs of ASCII letters, lowercased ("you're" gives "you" and "re").
    public static func words(_ text: String) -> [String] {
        var out: [String] = [], run = ""
        for ch in text.lowercased() {
            if ch.isASCII && ch.isLetter { run.append(ch) } else if !run.isEmpty { out.append(run); run = "" }
        }
        if !run.isEmpty { out.append(run) }
        return out
    }

    /// Every run of ASCII digits in `text`.
    public static func numbers(_ text: String) -> [String] {
        var out: [String] = [], run = ""
        for ch in text {
            if ch.isASCII && ch.isNumber { run.append(ch) } else if !run.isEmpty { out.append(run); run = "" }
        }
        if !run.isEmpty { out.append(run) }
        return out
    }
    /// The worded answer, trimmed, when it may be shown: not empty, not too long, every word from the facts
    /// (`lines`) or `allowedWords`, at least one number when the facts have one, and every number one of the
    /// facts' own numbers ("07" and "7" count as the same). The question's words are not allowed: "Does
    /// travel change my sleep?" must not let "travel changed your sleep" through.
    public static func check(_ reply: String, lines: [String]) -> Result<String, Failure> {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.empty) }
        guard text.count <= maxCharacters else { return .failure(.tooLong) }
        let allowed = Set(lines.flatMap(numbers).map(plain))
        let found = numbers(text)
        guard found.allSatisfy({ allowed.contains(plain($0)) }) else { return .failure(.newNumber) }
        if !allowed.isEmpty && found.isEmpty { return .failure(.noNumber) }
        let known = allowedWords.union(lines.flatMap(words))
        if words(text).contains(where: { !known.contains($0) }) { return .failure(.newWord) }
        return .success(text)
    }
    /// A run of digits without its leading zeros ("07" -> "7", "0" stays "0").
    static func plain(_ digits: String) -> String {
        let trimmed = digits.drop(while: { $0 == "0" })
        return trimmed.isEmpty ? "0" : String(trimmed)
    }
}
