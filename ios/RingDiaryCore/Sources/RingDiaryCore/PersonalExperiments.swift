import Foundation

// PersonalExperiments: intentional 14- or 28-day personal wellness experiments built on DailyTags.
// The person chooses a habit tag (such as Late meal, Late caffeine, Morning walk, or Alcohol) and tracks
// days via the existing Daily tags card for a chosen window. Nights inside the experiment window are paired
// with the day before them (the exact same pairing and 180...960 minute night filter as TagComparison),
// comparing tagged nights against untagged logged nights. Pure local arithmetic, saved to experiments.json
// beside day-tags.json; no network, no scores changed, no medical claims.

/// A curated experiment preset backed by one `TagKind`.
public struct ExperimentTemplate: Equatable, Identifiable, Sendable {
    public var id: String { tag.rawValue }
    public let tag: TagKind
    public let title: String
    public let prompt: String
    public let defaultDays: Int

    public init(tag: TagKind, title: String, prompt: String, defaultDays: Int = 14) {
        self.tag = tag
        self.title = title
        self.prompt = prompt
        self.defaultDays = defaultDays
    }

    public static let curated: [ExperimentTemplate] = [
        ExperimentTemplate(
            tag: .lateMeal,
            title: "Late meal & sleep",
            prompt: "Compare nights after a late meal against nights without one.",
            defaultDays: 14
        ),
        ExperimentTemplate(
            tag: .lateCaffeine,
            title: "Late caffeine & sleep",
            prompt: "Compare nights after late caffeine against caffeine-free evenings.",
            defaultDays: 14
        ),
        ExperimentTemplate(
            tag: .alcohol,
            title: "Alcohol & overnight recovery",
            prompt: "Compare time in bed and resting heart rate after nights with alcohol.",
            defaultDays: 14
        ),
        ExperimentTemplate(
            tag: .morningWalk,
            title: "Morning walk & sleep",
            prompt: "Compare nights after a morning walk against days without one.",
            defaultDays: 28
        ),
        ExperimentTemplate(
            tag: .lateScreen,
            title: "Evening screens & sleep",
            prompt: "Compare nights after late screen time against screen-free evenings.",
            defaultDays: 14
        ),
        ExperimentTemplate(
            tag: .workout,
            title: "Workout & overnight recovery",
            prompt: "Compare sleep length and resting heart rate after workout days.",
            defaultDays: 28
        ),
    ]

    public static func forTag(_ tag: TagKind) -> ExperimentTemplate {
        if let found = curated.first(where: { $0.tag == tag }) { return found }
        return ExperimentTemplate(
            tag: tag,
            title: "\(tag.label) experiment",
            prompt: "Compare nights after \(tag.label.lowercased()) against other logged days.",
            defaultDays: 14
        )
    }
}

/// One user-started personal experiment.
public struct PersonalExperiment: Equatable, Identifiable, Sendable {
    public static let minTargetDays = 7
    public static let maxTargetDays = 60

    public var id: String
    public var tag: TagKind
    public var title: String
    public var startDay: String
    public var targetDays: Int
    public var endedDay: String?

    public init(id: String? = nil, tag: TagKind, title: String? = nil, startDay: String,
                targetDays: Int = 14, endedDay: String? = nil) {
        self.id = id ?? "\(tag.rawValue)-\(startDay)"
        self.tag = tag
        self.title = title ?? ExperimentTemplate.forTag(tag).title
        self.startDay = startDay
        self.targetDays = max(Self.minTargetDays, min(Self.maxTargetDays, targetDays))
        self.endedDay = endedDay
    }

    /// Last calendar day included in the planned experiment window (`startDay + targetDays - 1`).
    public var plannedEndDay: String? {
        guard let s = IsoDay.days(startDay) else { return nil }
        return IsoDay.iso(s + targetDays - 1)
    }

    public var isEndedEarly: Bool { endedDay != nil }
}

/// Persisted list of personal experiments.
public struct ExperimentLog: Equatable, Sendable {
    public var experiments: [PersonalExperiment]

    public init(experiments: [PersonalExperiment] = []) {
        self.experiments = experiments
    }

    /// Starts a new experiment (ending any currently active experiment for the same tag on `startDay`).
    @discardableResult
    public mutating func start(tag: TagKind, title: String? = nil, startDay: String,
                               targetDays: Int = 14) -> PersonalExperiment {
        for i in experiments.indices where experiments[i].tag == tag && experiments[i].endedDay == nil {
            experiments[i].endedDay = startDay
        }
        var baseID = "\(tag.rawValue)-\(startDay)"
        var suffix = 2
        while experiments.contains(where: { $0.id == baseID }) {
            baseID = "\(tag.rawValue)-\(startDay)-\(suffix)"
            suffix += 1
        }
        let exp = PersonalExperiment(id: baseID, tag: tag, title: title, startDay: startDay, targetDays: targetDays)
        experiments.insert(exp, at: 0)
        return exp
    }

    /// Marks an experiment finished on `day`.
    public mutating func finish(id: String, on day: String) {
        guard let i = experiments.firstIndex(where: { $0.id == id }) else { return }
        if experiments[i].endedDay == nil {
            experiments[i].endedDay = day
        }
    }

    /// Removes an experiment from the list.
    public mutating func remove(id: String) {
        experiments.removeAll { $0.id == id }
    }
}

/// experiments.json, next to day-tags.json and ring.db. Atomic writes with damaged-file preservation,
/// mirroring `DayTagFile`'s data-safety guarantees.
public enum ExperimentFile {
    public static let name = "experiments.json"
    public static let kind = "ring-diary-experiments"
    public static let schema = 1
    public static let maxDamagedCopies = 99

    public enum Contents: Equatable, Sendable {
        case none
        case log(ExperimentLog)
        case unreadable
        case damaged(Data)

        public var shownLog: ExperimentLog? {
            switch self {
            case .none, .damaged: return ExperimentLog()
            case .log(let log): return log
            case .unreadable: return nil
            }
        }

        public var isDamaged: Bool {
            if case .damaged = self { return true }
            return false
        }
    }

    public enum SaveError: Error, Equatable {
        case unreadableAtLoad
        case noRoomForCopy
    }

    public static func decode(_ data: Data) -> ExperimentLog? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["kind"] as? String == kind,
              let version = object["schema"] as? Int, version == schema,
              let rawList = object["experiments"] as? [[String: Any]] else { return nil }
        var out: [PersonalExperiment] = []
        var seen: Set<String> = []
        for item in rawList {
            guard let id = item["id"] as? String, !id.isEmpty, !seen.contains(id),
                  let tagRaw = item["tag"] as? String, let tag = TagKind(rawValue: tagRaw),
                  let startDay = item["start_day"] as? String, IsoDay.days(startDay) != nil,
                  let targetDays = item["target_days"] as? Int else { continue }
            let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let endedRaw = item["ended_day"] as? String
            let endedDay = endedRaw.flatMap { IsoDay.days($0) != nil ? $0 : nil }
            seen.insert(id)
            out.append(PersonalExperiment(id: id, tag: tag, title: title, startDay: startDay,
                                          targetDays: targetDays, endedDay: endedDay))
        }
        return ExperimentLog(experiments: out)
    }

    public static func encode(_ log: ExperimentLog) -> Data {
        let items: [[String: Any]] = log.experiments.map { e in
            var dict: [String: Any] = [
                "id": e.id,
                "tag": e.tag.rawValue,
                "title": e.title,
                "start_day": e.startDay,
                "target_days": e.targetDays,
            ]
            if let ended = e.endedDay { dict["ended_day"] = ended }
            return dict
        }
        let object: [String: Any] = ["kind": kind, "schema": schema, "experiments": items]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    public static func read(_ url: URL) -> Contents {
        read(url, reading: { try Data(contentsOf: $0) })
    }

    static func read(_ url: URL, reading: (URL) throws -> Data) -> Contents {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? reading(url) else { return .unreadable }
        guard let log = decode(data) else { return .damaged(data) }
        return .log(log)
    }

    public static func damagedCopyURL(for url: URL, number: Int = 1) -> URL {
        let suffix = number <= 1 ? ".damaged" : ".damaged-\(number)"
        return url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + suffix)
    }

    public static func save(_ log: ExperimentLog, to url: URL, was: Contents) throws {
        if was == .unreadable { throw SaveError.unreadableAtLoad }
        if case .damaged(let old) = was { try keepCopy(old, of: url) }
        try encode(log).write(to: url, options: .atomic)
    }

    static func keepCopy(_ bytes: Data, of url: URL) throws {
        for number in 1...maxDamagedCopies {
            let copy = damagedCopyURL(for: url, number: number)
            guard FileManager.default.fileExists(atPath: copy.path) else {
                try bytes.write(to: copy, options: .atomic)
                return
            }
            if (try? Data(contentsOf: copy)) == bytes { return }
        }
        throw SaveError.noRoomForCopy
    }
}

/// How much evidence an experiment has gathered so far.
public enum ExperimentConfidence: String, Equatable, Sendable {
    /// Fewer than 4 tagged or 4 comparison nights so far.
    case early
    /// At least 4 nights in both groups, but under 7 in at least one group.
    case moderate
    /// At least 7 nights in both groups.
    case clear

    public var label: String {
        switch self {
        case .early: return "Gathering nights"
        case .moderate: return "Moderate"
        case .clear: return "Clear sample"
        }
    }
}

/// One metric's comparison inside a personal experiment.
public struct ExperimentMetricResult: Equatable, Sendable {
    public let measure: TagComparison.Measure
    /// Mean on nights after days with the tag (whole minutes or whole bpm).
    public let taggedMean: Int
    /// Mean on nights after logged days without the tag.
    public let otherMean: Int
    /// Signed difference: `taggedMean - otherMean`.
    public let difference: Int
    public let taggedNights: Int
    public let otherNights: Int
    public let limit: Int
    public let direction: TagComparison.Direction
    /// Day-type-matched (weekday/weekend stratified) difference when both strata overlap, else nil.
    public let matchedDifference: Int?
    /// True when weekday/weekend skew explains a raw difference that disappears or flips on matched days.
    public let dayTypeConfounded: Bool

    public init(
        measure: TagComparison.Measure,
        taggedMean: Int,
        otherMean: Int,
        difference: Int,
        taggedNights: Int,
        otherNights: Int,
        limit: Int,
        direction: TagComparison.Direction,
        matchedDifference: Int? = nil,
        dayTypeConfounded: Bool = false
    ) {
        self.measure = measure
        self.taggedMean = taggedMean
        self.otherMean = otherMean
        self.difference = difference
        self.taggedNights = taggedNights
        self.otherNights = otherNights
        self.limit = limit
        self.direction = direction
        self.matchedDifference = matchedDifference
        self.dayTypeConfounded = dayTypeConfounded
    }
}

/// Evaluated progress and results for one `PersonalExperiment`.
public struct ExperimentOutcome: Equatable, Sendable {
    public let experiment: PersonalExperiment
    public let daysElapsed: Int
    public let targetDays: Int
    public let isComplete: Bool
    public let taggedNights: Int
    public let otherNights: Int
    public let inBed: ExperimentMetricResult?
    public let restingHR: ExperimentMetricResult?
    public let confidence: ExperimentConfidence
    public let progressLine: String
    public let summaryLine: String
    public let detailNote: String
    /// True when weekday/weekend imbalance confounds a raw difference on time in bed or resting HR.
    public let dayTypeConfounded: Bool
    /// Plain-English note shown when weekday/weekend skew explains the raw gap.
    public let confoundingNote: String?

    public init(
        experiment: PersonalExperiment,
        daysElapsed: Int,
        targetDays: Int,
        isComplete: Bool,
        taggedNights: Int,
        otherNights: Int,
        inBed: ExperimentMetricResult?,
        restingHR: ExperimentMetricResult?,
        confidence: ExperimentConfidence,
        progressLine: String,
        summaryLine: String,
        detailNote: String,
        dayTypeConfounded: Bool = false,
        confoundingNote: String? = nil
    ) {
        self.experiment = experiment
        self.daysElapsed = daysElapsed
        self.targetDays = targetDays
        self.isComplete = isComplete
        self.taggedNights = taggedNights
        self.otherNights = otherNights
        self.inBed = inBed
        self.restingHR = restingHR
        self.confidence = confidence
        self.progressLine = progressLine
        self.summaryLine = summaryLine
        self.detailNote = detailNote
        self.dayTypeConfounded = dayTypeConfounded
        self.confoundingNote = confoundingNote
    }
}

/// Evaluates personal experiments deterministically over existing `DayTagLog` entries and `TagComparison.Night` records.
public enum ExperimentEvaluator {
    /// Minimum nights in each group (with tag / without tag) before showing an experiment comparison.
    public static let minNightsPerGroup = 4
    /// Sample count per group for `ExperimentConfidence.clear`.
    public static let clearNightsPerGroup = 7
    /// Single-experiment chance allowance (matches Weekly Summary's 2x spread factor).
    public static let noiseFactor = 2.0

    public static let caveat = "Other factors may explain part of this difference."
    public static let damagedNotice = "Your earlier experiments could not be read by this version of the app. "
        + "They are kept on this iPhone, and new experiments start a new list."
    public static let unreadableNotice = "Your experiments could not be read just now."
    public static let saveFailedNotice = "That change could not be saved. Try again."

    public static func evaluate(
        _ experiment: PersonalExperiment,
        log: DayTagLog,
        nights: [TagComparison.Night],
        today: String,
        lastNightIn: Bool
    ) -> ExperimentOutcome {
        guard let startNum = IsoDay.days(experiment.startDay),
              let todayNum = IsoDay.days(today) else {
            return ExperimentOutcome(
                experiment: experiment, daysElapsed: 0, targetDays: experiment.targetDays,
                isComplete: experiment.endedDay != nil, taggedNights: 0, otherNights: 0,
                inBed: nil, restingHR: nil, confidence: .early,
                progressLine: "Day 0 of \(experiment.targetDays)",
                summaryLine: "Log \(experiment.tag.label.lowercased()) or \(DayTagLog.nothingLabel) on Today to begin.",
                detailNote: caveat
            )
        }

        let plannedEnd = startNum + experiment.targetDays - 1
        let endedNum = experiment.endedDay.flatMap(IsoDay.days)
        let capEnd = endedNum.map { min($0, plannedEnd) } ?? plannedEnd
        let effectiveEnd = min(todayNum, capEnd)
        let elapsed = effectiveEnd < startNum ? 0 : (effectiveEnd - startNum + 1)
        let isComplete = endedNum != nil || todayNum >= plannedEnd

        // Map wake-day numbers to valid nights (today's night counts only once lastNightIn is true).
        let maxWakeDay = lastNightIn ? todayNum : (todayNum - 1)
        var nightsByWakeDay: [Int: TagComparison.Night] = [:]
        for n in nights {
            if let d = IsoDay.days(n.day), d <= maxWakeDay {
                nightsByWakeDay[d] = n
            }
        }

        var taggedInBed: [Observation] = []
        var otherInBed: [Observation] = []
        var taggedRHR: [Observation] = []
        var otherRHR: [Observation] = []

        if effectiveEnd >= startNum {
            for dayNum in startNum...effectiveEnd {
                guard let dayISO = IsoDay.iso(dayNum), log.hasEntry(dayISO),
                      let nextNight = nightsByWakeDay[dayNum + 1],
                      let mins = nextNight.inBedMinutes,
                      TagComparison.nightMinutes.contains(mins) else { continue }
                let tagWeekend = StepPaceComparison.isWeekend(dayISO)
                let wakeWeekend = StepPaceComparison.isWeekend(nextNight.day)
                let hasTag = log.tags(on: dayISO).contains(experiment.tag)
                if hasTag {
                    taggedInBed.append(Observation(value: Double(mins), tagDayIsWeekend: tagWeekend, wakeDayIsWeekend: wakeWeekend))
                    if let rhr = nextNight.restingHR, rhr > 0 {
                        taggedRHR.append(Observation(value: rhr, tagDayIsWeekend: tagWeekend, wakeDayIsWeekend: wakeWeekend))
                    }
                } else {
                    otherInBed.append(Observation(value: Double(mins), tagDayIsWeekend: tagWeekend, wakeDayIsWeekend: wakeWeekend))
                    if let rhr = nextNight.restingHR, rhr > 0 {
                        otherRHR.append(Observation(value: rhr, tagDayIsWeekend: tagWeekend, wakeDayIsWeekend: wakeWeekend))
                    }
                }
            }
        }

        let inBedEval = compareStratified(.inBed, tagged: taggedInBed, other: otherInBed)
        let rhrEval = compareStratified(.restingHR, tagged: taggedRHR, other: otherRHR)
        let inBedResult = inBedEval?.result
        let rhrResult = rhrEval?.result
        let confounded = (inBedResult?.dayTypeConfounded ?? false) || (rhrResult?.dayTypeConfounded ?? false)
        let mostlyWeekends: Bool
        if let bed = inBedEval, bed.result.dayTypeConfounded {
            mostlyWeekends = bed.mostlyWeekends
        } else if let hr = rhrEval, hr.result.dayTypeConfounded {
            mostlyWeekends = hr.mostlyWeekends
        } else {
            mostlyWeekends = false
        }

        let taggedCount = taggedInBed.count
        let otherCount = otherInBed.count
        let confidence: ExperimentConfidence
        if taggedCount < minNightsPerGroup || otherCount < minNightsPerGroup {
            confidence = .early
        } else if confounded || taggedCount < clearNightsPerGroup || otherCount < clearNightsPerGroup {
            confidence = .moderate
        } else {
            confidence = .clear
        }

        let dayPart = isComplete
            ? "Finished (\(elapsed) of \(experiment.targetDays) days)"
            : "Day \(elapsed) of \(experiment.targetDays)"
        let countPart = "\(taggedCount) \(taggedCount == 1 ? "night" : "nights") with \(experiment.tag.label), "
            + "\(otherCount) without"
        let progressLine = "\(dayPart) · \(countPart)"

        let confoundingNote: String? = confounded ? Self.confoundingMessage(
            tag: experiment.tag,
            mostlyWeekends: mostlyWeekends,
            inBed: inBedResult
        ) : nil

        let (summaryLine, detailNote) = wording(
            tag: experiment.tag,
            taggedNights: taggedCount,
            otherNights: otherCount,
            inBed: inBedResult,
            restingHR: rhrResult,
            mostlyWeekends: mostlyWeekends,
            confoundingNote: confoundingNote
        )

        return ExperimentOutcome(
            experiment: experiment,
            daysElapsed: elapsed,
            targetDays: experiment.targetDays,
            isComplete: isComplete,
            taggedNights: taggedCount,
            otherNights: otherCount,
            inBed: inBedResult,
            restingHR: rhrResult,
            confidence: confidence,
            progressLine: progressLine,
            summaryLine: summaryLine,
            detailNote: detailNote,
            dayTypeConfounded: confounded,
            confoundingNote: confoundingNote
        )
    }

    /// Minimum weekday/weekend share gap between tagged and untagged nights before checking for confounding.
    static let dayTypeSkewThreshold = 0.25

    private struct Observation {
        let value: Double
        let tagDayIsWeekend: Bool
        let wakeDayIsWeekend: Bool
    }

    private struct StratifiedCheck {
        let confounded: Bool
        let matchedDifference: Int?
        let mostlyWeekends: Bool
        let skew: Double
    }

    private struct StratifiedEvaluation {
        let result: ExperimentMetricResult
        let mostlyWeekends: Bool
    }

    private static func compareStratified(
        _ measure: TagComparison.Measure,
        tagged: [Observation],
        other: [Observation]
    ) -> StratifiedEvaluation? {
        guard let raw = compare(measure, tagged: tagged.map(\.value), other: other.map(\.value)) else { return nil }
        let floor = measure == .inBed ? TagComparison.inBedFloor : TagComparison.restingHRFloor
        let wakeCheck = checkDayType(
            tagged: tagged, other: other, isWeekend: \.wakeDayIsWeekend,
            rawDiff: raw.difference, floor: floor, limit: raw.limit,
            rawNotable: raw.direction == .higher || raw.direction == .lower
        )
        let tagCheck = checkDayType(
            tagged: tagged, other: other, isWeekend: \.tagDayIsWeekend,
            rawDiff: raw.difference, floor: floor, limit: raw.limit,
            rawNotable: raw.direction == .higher || raw.direction == .lower
        )
        let chosen: StratifiedCheck
        if wakeCheck.confounded && tagCheck.confounded {
            chosen = wakeCheck.skew >= tagCheck.skew ? wakeCheck : tagCheck
        } else if wakeCheck.confounded {
            chosen = wakeCheck
        } else if tagCheck.confounded {
            chosen = tagCheck
        } else {
            chosen = wakeCheck
        }

        let finalDirection: TagComparison.Direction = chosen.confounded ? .notClear : raw.direction
        let adjusted = ExperimentMetricResult(
            measure: raw.measure,
            taggedMean: raw.taggedMean,
            otherMean: raw.otherMean,
            difference: raw.difference,
            taggedNights: raw.taggedNights,
            otherNights: raw.otherNights,
            limit: raw.limit,
            direction: finalDirection,
            matchedDifference: chosen.matchedDifference,
            dayTypeConfounded: chosen.confounded
        )
        return StratifiedEvaluation(result: adjusted, mostlyWeekends: chosen.mostlyWeekends)
    }

    private static func checkDayType(
        tagged: [Observation],
        other: [Observation],
        isWeekend: (Observation) -> Bool,
        rawDiff: Int,
        floor: Int,
        limit: Int,
        rawNotable: Bool
    ) -> StratifiedCheck {
        let taggedWE = tagged.filter(isWeekend).map(\.value)
        let taggedWD = tagged.filter { !isWeekend($0) }.map(\.value)
        let otherWE = other.filter(isWeekend).map(\.value)
        let otherWD = other.filter { !isWeekend($0) }.map(\.value)

        let pTagged = Double(taggedWE.count) / Double(tagged.count)
        let pOther = Double(otherWE.count) / Double(other.count)
        let skew = abs(pTagged - pOther)
        let mostlyWeekends = pTagged > pOther

        // Cochran-Mantel-Haenszel inverse-variance weighting across weekday and weekend strata.
        var weightedSum = 0.0
        var totalWeight = 0.0
        for (t, o) in [(taggedWD, otherWD), (taggedWE, otherWE)] where !t.isEmpty && !o.isEmpty {
            let w = Double(t.count * o.count) / Double(t.count + o.count)
            weightedSum += w * (WeekReview.mean(t) - WeekReview.mean(o))
            totalWeight += w
        }
        let matchedDiff: Int? = totalWeight > 0
            ? WeekReview.wholeNumber((weightedSum / totalWeight).rounded())
            : nil

        guard rawNotable, skew >= dayTypeSkewThreshold else {
            return StratifiedCheck(confounded: false, matchedDifference: matchedDiff,
                                   mostlyWeekends: mostlyWeekends, skew: skew)
        }

        let confounded: Bool
        if let m = matchedDiff {
            let flipped = (m > 0 && rawDiff < 0) || (m < 0 && rawDiff > 0)
            let vanished = abs(m) < floor
            let shrankIntoNoise = abs(m) * 2 < abs(rawDiff) && abs(m) < limit
            confounded = flipped || vanished || shrankIntoNoise
        } else {
            // No weekday/weekend overlap at all while groups sit on opposite sides of the week.
            confounded = skew >= 0.50
        }
        return StratifiedCheck(confounded: confounded, matchedDifference: matchedDiff,
                               mostlyWeekends: mostlyWeekends, skew: skew)
    }

    private static func confoundingMessage(
        tag: TagKind,
        mostlyWeekends: Bool,
        inBed: ExperimentMetricResult?
    ) -> String {
        let dominant = mostlyWeekends ? "weekends" : "weekdays"
        let needed = mostlyWeekends ? "weekday" : "weekend"
        if let bed = inBed, bed.dayTypeConfounded, let matched = bed.matchedDifference, abs(matched) >= TagComparison.inBedFloor {
            return "Most \(tag.label.lowercased()) days fell on \(dominant). Comparing similar days shows a smaller difference; log more \(needed) days to be sure."
        }
        return "Most \(tag.label.lowercased()) days fell on \(dominant). Comparing similar days shows little difference; log more \(needed) days to be sure."
    }

    static func compare(_ measure: TagComparison.Measure, tagged: [Double], other: [Double]) -> ExperimentMetricResult? {
        guard tagged.count >= minNightsPerGroup, other.count >= minNightsPerGroup else { return nil }
        let a = WeekReview.wholeNumber(WeekReview.mean(tagged).rounded())
        let b = WeekReview.wholeNumber(WeekReview.mean(other).rounded())
        let floor = measure == .inBed ? TagComparison.inBedFloor : TagComparison.restingHRFloor
        let noise = noiseFactor * WeekReview.sampleSD(other)
            * (1.0 / Double(tagged.count) + 1.0 / Double(other.count)).squareRoot()
        let lim = max(floor, WeekReview.wholeNumber(noise.rounded(.up)))
        let gap = abs(a - b)
        let direction: TagComparison.Direction = gap < floor ? .aboutTheSame
            : gap < lim ? .notClear
            : a > b ? .higher : .lower
        return ExperimentMetricResult(
            measure: measure,
            taggedMean: a,
            otherMean: b,
            difference: a - b,
            taggedNights: tagged.count,
            otherNights: other.count,
            limit: lim,
            direction: direction
        )
    }

    private static func wording(
        tag: TagKind,
        taggedNights: Int,
        otherNights: Int,
        inBed: ExperimentMetricResult?,
        restingHR: ExperimentMetricResult?,
        mostlyWeekends: Bool = false,
        confoundingNote: String? = nil
    ) -> (summary: String, detail: String) {
        guard let bed = inBed else {
            let needTagged = max(0, minNightsPerGroup - taggedNights)
            let needOther = max(0, minNightsPerGroup - otherNights)
            let summary = "Needs at least \(minNightsPerGroup) nights with \(tag.label) and \(minNightsPerGroup) without to compare."
            let detail: String
            if needTagged > 0 && needOther > 0 {
                detail = "Tag days on Today (\(needTagged) more with \(tag.label), \(needOther) more without)."
            } else if needTagged > 0 {
                detail = "Needs \(needTagged) more logged \(needTagged == 1 ? "night" : "nights") with \(tag.label)."
            } else {
                detail = "Needs \(needOther) more logged \(needOther == 1 ? "night" : "nights") without \(tag.label) (use Nothing to tag when it did not happen)."
            }
            return (summary, detail)
        }

        let total = bed.taggedNights + bed.otherNights
        let taggedStr = Wording.duration(minutes: bed.taggedMean) ?? "\(bed.taggedMean)\(Wording.unitGap)m"
        let otherStr = Wording.duration(minutes: bed.otherMean) ?? "\(bed.otherMean)\(Wording.unitGap)m"
        let diffMins = abs(bed.difference)
        let diffStr = Wording.duration(minutes: diffMins) ?? "\(diffMins)\(Wording.unitGap)m"

        let bedSentence: String
        if bed.dayTypeConfounded {
            let side = bed.difference >= 0 ? "longer" : "shorter"
            let dominant = mostlyWeekends ? "weekends" : "weekdays"
            bedSentence = "Over \(total) nights, time in bed averaged \(diffStr) \(side) after \(tag.label) (\(taggedStr) vs \(otherStr)), mostly on \(dominant)."
        } else {
            switch bed.direction {
            case .aboutTheSame:
                bedSentence = "Over \(total) nights, time in bed was about the same after \(tag.label) (\(taggedStr) vs \(otherStr))."
            case .notClear:
                let side = bed.difference >= 0 ? "longer" : "shorter"
                bedSentence = "Over \(total) nights, time in bed was \(diffStr) \(side) after \(tag.label) (\(taggedStr) vs \(otherStr)), within your usual night-to-night variation."
            case .higher:
                bedSentence = "Over \(total) nights, you averaged \(diffStr) more time in bed after \(tag.label) (\(taggedStr) vs \(otherStr))."
            case .lower:
                bedSentence = "Over \(total) nights, you averaged \(diffStr) less time in bed after \(tag.label) (\(taggedStr) vs \(otherStr))."
            }
        }

        var details: [String] = []
        if let confoundingNote {
            details.append(confoundingNote)
        }
        if let hr = restingHR {
            if hr.dayTypeConfounded {
                let side = hr.difference >= 0 ? "higher" : "lower"
                details.append("Resting heart rate was \(abs(hr.difference)) bpm \(side) (\(hr.taggedMean) vs \(hr.otherMean) bpm), mostly explained by day of week.")
            } else {
                switch hr.direction {
                case .aboutTheSame:
                    details.append("Resting heart rate was about the same (\(hr.taggedMean) vs \(hr.otherMean) bpm).")
                case .notClear:
                    let side = hr.difference >= 0 ? "higher" : "lower"
                    details.append("Resting heart rate was \(abs(hr.difference)) bpm \(side) (\(hr.taggedMean) vs \(hr.otherMean) bpm), within usual variation.")
                case .higher:
                    details.append("Resting heart rate averaged \(abs(hr.difference)) bpm higher (\(hr.taggedMean) vs \(hr.otherMean) bpm).")
                case .lower:
                    details.append("Resting heart rate averaged \(abs(hr.difference)) bpm lower (\(hr.taggedMean) vs \(hr.otherMean) bpm).")
                }
            }
        }
        details.append(caveat)
        return (bedSentence, details.joined(separator: " "))
    }
}
