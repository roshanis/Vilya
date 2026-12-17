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
    /// Words an answer may use besides those in the facts and the question: joining words and a calm, plain
    /// vocabulary about nights. A word outside all three fails the check, as the morning note's own check does
    /// (`NoteWording.allowedWords`), so the model cannot bring in a word about health the facts do not hold.
    public static let allowedWords: Set<String> = [
        "a", "about", "above", "across", "after", "again", "against", "all", "almost", "also", "although", "am",
        "an", "and", "any", "are", "around", "as", "at", "asleep", "average", "averaged", "bed", "bedtime", "be", "been", "before", "being",
        "below", "best", "better", "between", "both", "but", "by", "can", "change", "changed", "close", "closer",
        "come", "compare", "compared", "comparing", "consider", "consistent", "could", "data", "day", "days",
        "did", "differ", "difference", "different", "do", "does", "each", "earlier", "early", "either", "else",
        "enough", "even", "evening", "evenings", "every", "few", "fewer", "for", "from", "fully", "generally",
        "get", "getting", "good", "great", "had", "has", "have", "help", "helps", "here", "higher", "hour",
        "hours", "how", "however", "i", "idea", "if", "in", "into", "is", "it", "its", "just", "keep", "keeping",
        "last", "later", "least", "less", "like", "likely", "little", "longer", "look", "looked", "looks", "lower",
        "m", "h", "bpm", "made", "makes", "many", "may", "maybe", "means", "might", "minute", "minutes", "more",
        "morning", "mornings", "most", "much", "my", "near", "nearly", "next", "nice", "night", "nights", "no",
        "not", "noticed", "now", "of", "often", "on", "one", "only", "or", "other", "others", "otherwise", "our",
        "out", "over", "overall", "past", "pattern", "per", "perhaps", "period", "quite", "rather", "recent",
        "recently", "recorded", "regular", "rest", "rested", "roughly", "routine", "same", "saw", "see", "seem",
        "seems", "shorter", "should", "show", "showed", "shows", "similar", "since", "slept", "slightly",
        "sleep", "sleeping", "so", "some", "somewhat", "steady", "still", "such", "than", "that", "the", "their",
        "them", "then", "there", "these", "they", "this", "those", "time", "times", "to", "together", "too",
        "toward", "towards", "try", "trying", "typical", "typically", "under", "up", "usual", "usually", "very",
        "was", "way", "we", "week", "weekend", "weekends", "weeks", "well", "went", "were", "what", "when",
        "where", "whether", "which", "while", "with", "within", "woke", "wake", "waking", "worth", "would", "yet", "you", "your", "yours",
        "s", "t", "re", "ve", "ll", "d",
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
    /// (`lines`), the `question` or `allowedWords`, at least one number when the facts have one, and every
    /// number one of the facts' own numbers ("07" and "7" count as the same).
    public static func check(_ reply: String, lines: [String], question: String = "") -> Result<String, Failure> {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.empty) }
        guard text.count <= maxCharacters else { return .failure(.tooLong) }
        let known = allowedWords.union(lines.flatMap(words)).union(words(question))
        if words(text).contains(where: { !known.contains($0) }) { return .failure(.newWord) }
        let allowed = Set(lines.flatMap(numbers).map(plain))
        let found = numbers(text)
        guard found.allSatisfy({ allowed.contains(plain($0)) }) else { return .failure(.newNumber) }
        if !allowed.isEmpty && found.isEmpty { return .failure(.noNumber) }
        return .success(text)
    }
    /// A run of digits without its leading zeros ("07" -> "7", "0" stays "0").
    static func plain(_ digits: String) -> String {
        let trimmed = digits.drop(while: { $0 == "0" })
        return trimmed.isEmpty ? "0" : String(trimmed)
    }
}
