import Foundation

/// "Why this score?": a score's parts as points. Every part can give a share of the 100 points (its weight
/// in the score, shared out again over the parts that had a reading), and the rows say how many each gave,
/// so a person sees where the points went and not five bars that mostly read 100. The points always add up
/// to the score shown. It changes no score: it only shares out the number the app already worked out.
public struct ScorePoints: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String { name }
        /// The part's name in the scores ("resting_hr").
        public let name: String
        /// Its plain name ("Resting heart rate").
        public let label: String
        /// The part's own 0 to 100 value.
        public let value: Int
        /// The points this part can give.
        public let available: Int
        /// The points it gave.
        public let earned: Int

        /// The points it did not give; never negative.
        public var lost: Int { available - earned }

        /// "All 25 points", "19 of 25 points", "1 of 1 point".
        public var line: String {
            if lost == 0 { return "All \(available) \(available == 1 ? "point" : "points")" }
            return "\(earned) of \(available) \(available == 1 ? "point" : "points")"
        }

        /// What VoiceOver reads: "Resting heart rate, 19 of 25 points".
        public var spoken: String { "\(label), \(line.prefix(1).lowercased() + line.dropFirst())" }
    }

    /// Calculation described in docs/SCORES.md.
    public static let methodLabel = "Scoring method · Version 2"

    /// The score the rows add up to.
    public let score: Int
    /// The rows, the part that held back the most points first; ties keep the score's own order.
    public let rows: [Row]

    /// "84 of 100 points".
    public var totalLine: String { "\(score) of 100 points" }

    /// One sentence on where the missing points went. It never says more than the rows show:
    /// - "Every part gave all its points." for a full score, "The missing 4 points came from HRV balance."
    ///   when one part held back all of them, "… were spread evenly across 5 parts." when every part that
    ///   held back points held back the same number.
    /// - "Most of the missing 16 points came from HRV balance and previous night." only when the one or two
    ///   parts it names held back more than half.
    /// - "The largest share of the missing 15 points came from resting heart rate." only when one part alone
    ///   held back the most.
    /// - Otherwise the parts tied for the most are all named: "The missing 15 points were split across 4
    ///   parts, led by resting heart rate, HRV balance and previous night."
    public var summary: String {
        let missing = 100 - score
        let lossy = rows.filter { $0.lost > 0 }
        guard missing > 0, let first = lossy.first else { return "Every part gave all its points." }
        let points = missing == 1 ? "The missing point" : "The missing \(missing) points"
        if lossy.count == 1 { return "\(points) came from \(Self.inSentence(first.label))." }
        if lossy.allSatisfy({ $0.lost == first.lost }) {
            return "\(points) were spread evenly across \(lossy.count) parts."
        }
        let leaders = lossy.filter { $0.lost == first.lost }
        func names(_ rows: [Row]) -> String {
            let labels = rows.map { Self.inSentence($0.label) }
            return labels.count <= 2 ? labels.joined(separator: " and ")
                                     : labels.dropLast().joined(separator: ", ") + " and " + labels[labels.count - 1]
        }
        func most(_ rows: [Row]) -> String? {
            rows.reduce(0) { $0 + $1.lost } * 2 > missing
                ? "Most of the missing \(missing) points came from \(names(rows))." : nil
        }
        if leaders.count == 1 {
            if let line = most([first]) { return line }
            // With the runner-up, when it is alone in second place.
            let second = lossy[1]
            if lossy.count == 2 || lossy[2].lost < second.lost, let line = most([first, second]) { return line }
            return "The largest share of the missing \(missing) points came from \(names([first]))."
        }
        if leaders.count == 2, let line = most(leaders) { return line }
        return "\(points) were split across \(lossy.count) parts, led by \(names(leaders))."
    }

    /// Lower-case inside a sentence, except names that are written in capitals ("HRV", "REM").
    static func inSentence(_ names: String) -> String {
        names.split(separator: " ").map { word in
            word.count > 1 && word == word.uppercased() ? String(word) : word.lowercased()
        }.joined(separator: " ")
    }

    /// Each part's weight in its score, as `Scores` (RingKit) and `scores.py` have them. A test compares
    /// the three.
    public static let weights: [String: Int] = [
        "total": 35, "efficiency": 15, "deep": 15, "rem": 15, "restfulness": 10, "timing": 10,
        "steps": 60, "movement": 40,
        "resting_hr": 25, "hrv": 25, "temperature": 15, "sleep": 25, "activity_balance": 10,
    ]

    /// The points for a score and its parts (name and 0 to 100 value, in the score's order). Nil when there
    /// is no score, no part, or a part whose weight is not known.
    public static func compute(score: Int?, parts: [(name: String, value: Int)]) -> ScorePoints? {
        guard let score, (0...100).contains(score), !parts.isEmpty else { return nil }
        var seen = Set<String>()
        var known: [(name: String, value: Int, weight: Int)] = []
        for part in parts {
            guard let weight = weights[part.name], weight > 0, seen.insert(part.name).inserted else { return nil }
            known.append((part.name, max(0, min(part.value, 100)), weight))
        }
        let total = known.reduce(0) { $0 + $1.weight }
        // The 100 points shared out by weight. Then the MISSING points (100 minus the score) shared out by
        // each part's own shortfall (weight times what its value lacks of 100), never more than the part can
        // give, and what a part gave is what it can give minus that. So a part at 100 always keeps all its
        // points, and one part's shortfall is never charged to another through rounding. Only when the
        // shortfalls cannot hold every missing point (a score a point lower than its parts round to) does
        // the rest go to the other parts.
        let available = share(100, by: known.map { Double($0.weight) / Double(total) * 100 }, caps: nil)
        let deficits = known.map { Double($0.weight * (100 - $0.value)) / Double(total) }
        let ownCaps = known.indices.map { deficits[$0] > 0 ? available[$0] : 0 }
        var lost = share(100 - score, by: deficits, caps: ownCaps)
        let unplaced = (100 - score) - lost.reduce(0, +)
        if unplaced > 0 {
            let room = known.indices.map { available[$0] - lost[$0] }
            let extra = share(unplaced, by: known.map { _ in 0 }, caps: room)
            lost = known.indices.map { lost[$0] + extra[$0] }
        }
        let rows = known.indices.map { i in
            Row(name: known[i].name, label: DashboardWording.partLabel(known[i].name), value: known[i].value,
                available: available[i], earned: available[i] - lost[i])
        }
        let order = rows.indices.sorted { a, b in
            rows[a].lost != rows[b].lost ? rows[a].lost > rows[b].lost : a < b
        }
        return ScorePoints(score: score, rows: order.map { rows[$0] })
    }

    /// Whole numbers that add up to `total`, as near to `exact` as they can be: each rounded down, then the
    /// difference given one point at a time to the largest remainders (taken from the smallest when the
    /// total is lower), never above a cap or below zero.
    static func share(_ total: Int, by exact: [Double], caps: [Int]?) -> [Int] {
        var out = exact.indices.map { i in min(Int(exact[i].rounded(.down)), caps?[i] ?? Int.max) }
        var left = total - out.reduce(0, +)
        let byRemainder = exact.indices.sorted { a, b in
            let ra = exact[a] - exact[a].rounded(.down), rb = exact[b] - exact[b].rounded(.down)
            return ra != rb ? ra > rb : a < b
        }
        var guardCount = 0
        while left != 0, guardCount < 400 {
            guardCount += 1
            var moved = false
            for i in left > 0 ? byRemainder : byRemainder.reversed() where left != 0 {
                if left > 0, out[i] < (caps?[i] ?? Int.max) { out[i] += 1; left -= 1; moved = true }
                else if left < 0, out[i] > 0 { out[i] -= 1; left += 1; moved = true }
            }
            if !moved { break }
        }
        return out
    }
}
