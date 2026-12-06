import Foundation
import XCTest
@testable import RingDiaryCore

/// The overnight heart rate sentence (docs/SCORES.md "Overnight heart rate sentence"). Times are wall-clock
/// minutes read in UTC, as the app's charts read them.
final class OvernightHRCurveTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func at(_ iso: String) -> Date { WallClock.date(iso, timeZone: utc)! }

    private func reading(_ iso: String, _ bpm: Double) -> OvernightReading {
        OvernightReading(time: at(iso), iso: iso, bpm: bpm)
    }

    /// One reading every 30 minutes from `first`.
    private func every30(from first: String, _ values: [Double]) -> [OvernightReading] {
        let t0 = at(first)
        return values.enumerated().map { k, v in
            let t = t0.addingTimeInterval(Double(k) * 1800)
            return OvernightReading(time: t, iso: WallClock.isoMinute(t, timeZone: utc), bpm: v)
        }
    }

    /// An 8-hour sleep record, 23:00 to 07:00; its thirds start at 23:00, 01:40 and 04:20.
    private var start: Date { at("2026-11-16T23:00") }
    private var end: Date { at("2026-11-17T07:00") }

    private func record(_ s: Date, _ e: Date) -> OvernightRecord {
        OvernightRecord(start: s, end: e, startISO: WallClock.isoMinute(s, timeZone: utc),
                        endISO: WallClock.isoMinute(e, timeZone: utc))
    }

    /// The point the chart marks as its lowest, as the app finds it (`DayIntraday.lowest`): the first of the
    /// lowest of every reading drawn, whatever its value.
    private func chartLowest(_ readings: [OvernightReading]) -> OvernightReading? {
        var best: OvernightReading?
        for r in readings.sorted(by: { $0.time < $1.time }) where best == nil || r.bpm < best!.bpm { best = r }
        return best
    }

    /// The sentence as the app asks for it: every reading the chart draws, and the chart's lowest.
    private func sentence(_ readings: [OvernightReading], start s: Date, end e: Date) -> String? {
        OvernightHRCurve.sentence(readings, record: record(s, e), chartLowest: chartLowest(readings))
    }

    /// Settles early, lowest 54 at 01:15, then drifts up towards morning.
    private let early: [Double] = [64, 60, 57, 55, 54, 54, 55, 55, 56, 56, 57, 57, 58, 59, 60, 61]
    /// Lowest 55 at 03:15, in the middle of the night.
    private let middle: [Double] = [66, 64, 62, 61, 60, 59, 58, 56, 55, 56, 58, 59, 60, 61, 62, 63]
    /// Still coming down at the end: lowest 56 at 06:15.
    private let late: [Double] = [70, 69, 68, 67, 66, 65, 64, 63, 62, 61, 60, 59, 58, 57, 56, 57]

    private func night(_ values: [Double]) -> [OvernightReading] { every30(from: "2026-11-16T23:15", values) }

    private func shape(_ values: [Double]) -> OvernightHRShape? {
        OvernightHRCurve.shape(night(values), start: start, end: end)
    }

    private func sentence(_ values: [Double]) -> String? { sentence(night(values), start: start, end: end) }

    func testEachThirdOfTheNight() {
        XCTAssertEqual(shape(early), .nearLowest(clock: "00:45", third: 0))
        XCTAssertEqual(sentence(early),
                       "Your heart rate came within 2 bpm of its lowest by 00:45, in the first third of the night.")
        XCTAssertEqual(sentence(middle),
                       "Your heart rate came within 2 bpm of its lowest by 02:45, in the middle third of the night.")
        XCTAssertEqual(sentence(late),
                       "Your heart rate came within 2 bpm of its lowest by 05:15, in the last third of the night.")
    }

    /// What one lower reading later in the night does, the weakness of one reading every 30 minutes. Up to 2 bpm
    /// under the reading named, it never moves the time named (lowering the night's highest reading can, rarely,
    /// make the night steady). Further under it, the time can move later, into another third too.
    func testALaterLowerReading() {
        // `early` names 00:45, a reading of 55. Its 05:15 reading set 1 or 2 bpm under that: still 00:45.
        for low in [54.0, 53.0] {
            var v = early
            v[12] = low
            XCTAssertEqual(shape(v), .nearLowest(clock: "00:45", third: 0), "\(low)")
        }
        // 3 under it: the night's lowest is now 52, and 00:45 is no longer within 2 bpm of it.
        var three = early
        three[12] = 52
        XCTAssertEqual(shape(three), .nearLowest(clock: "01:15", third: 0))
        // A night that names 00:45 (a 57) moves to 01:45, into the middle third, when 05:15 reads 53.
        let flat: [Double] = [64, 60, 58, 57, 56, 55, 55, 56, 56, 57, 57, 58, 58, 59, 60, 61]
        XCTAssertEqual(shape(flat), .nearLowest(clock: "00:45", third: 0))
        let cases: [(Double, OvernightHRShape)] = [(56, .nearLowest(clock: "00:45", third: 0)),
                                                   (55, .nearLowest(clock: "00:45", third: 0)),
                                                   (54, .nearLowest(clock: "01:15", third: 0)),
                                                   (53, .nearLowest(clock: "01:45", third: 1))]
        for (low, expected) in cases {
            var v = flat
            v[12] = low
            XCTAssertEqual(shape(v), expected, "\(low)")
        }
        // Two equal lowest readings, at 01:15 and 04:15: the first one counts.
        XCTAssertEqual(shape([64, 62, 60, 59, 54, 58, 59, 60, 61, 60, 54, 60, 61, 62, 62, 63]),
                       .nearLowest(clock: "01:15", third: 0))
        // 01:45 is past the first third (23:00 to 01:40).
        XCTAssertEqual(shape([64, 62, 60, 59, 58, 54, 58, 59, 60, 61, 60, 60, 61, 62, 62, 63]),
                       .nearLowest(clock: "01:45", third: 1))
    }

    /// A rising night says only what happened: near its lowest at the start. No word about rest or recovery.
    func testRisingNightIsDescribedNotJudged() {
        let rising: [Double] = [52, 53, 54, 55, 56, 57, 58, 58, 59, 60, 60, 61, 62, 62, 63, 64]
        XCTAssertEqual(sentence(rising),
                       "Your heart rate came within 2 bpm of its lowest by 23:15, in the first third of the night.")
    }

    /// 23:40 to 07:10, readings every 30 minutes from 23:00: the two before sleep (72, 66) are drawn on the
    /// chart but left out of the sentence, and the 15 inside stay between 55 and 58.
    private let steadyValues: [Double] = [72, 66, 58, 57, 56, 56, 55, 56, 55, 55, 56, 55, 56, 57, 56, 57, 58]
    private var steadyStart: Date { at("2026-11-16T23:40") }
    private var steadyEnd: Date { at("2026-11-17T07:10") }

    func testSteadyNight() {
        let readings = every30(from: "2026-11-16T23:00", steadyValues)
        XCTAssertEqual(OvernightHRCurve.shape(readings, start: steadyStart, end: steadyEnd), .steady(low: 55, high: 58))
        // It names the record's start and end, since the chart also draws the higher readings before sleep.
        XCTAssertEqual(sentence(readings, start: steadyStart, end: steadyEnd),
                       "From 23:40 to 07:10 your heart rate stayed between 55 and 58 bpm.")
        XCTAssertEqual(sentence(Array(repeating: 55, count: 16)),
                       "From 23:00 to 07:00 your heart rate stayed at 55 bpm.")
        // 4 bpm apart is no longer steady.
        var four = Array(repeating: 55.0, count: 16)
        four[9] = 59
        XCTAssertEqual(shape(four), .nearLowest(clock: "23:15", third: 0))
    }

    /// The sentence's "lowest" is always the one the chart marks ("Lowest 55 bpm at 02:00"), which is worked out
    /// from every reading drawn, from the start of the hour the record began, with no bpm limits.
    func testItUsesTheChartsLowest() {
        // A lower reading before sleep: the chart marks 52 at 23:00. The readings inside are still steady,
        // but there is no sentence.
        var before = steadyValues
        before[0] = 52
        let lower = every30(from: "2026-11-16T23:00", before)
        XCTAssertEqual(OvernightHRCurve.shape(lower, start: steadyStart, end: steadyEnd), .steady(low: 55, high: 58))
        XCTAssertNil(sentence(lower, start: steadyStart, end: steadyEnd))
        // An equal one before sleep comes first, so the chart marks 23:00: none either.
        before[0] = 55
        XCTAssertNil(sentence(every30(from: "2026-11-16T23:00", before), start: steadyStart, end: steadyEnd))
        // A 25 bpm reading inside the record: the chart marks it, the sentence would leave it out. None.
        var glitch = Array(repeating: 56.0, count: 16)
        glitch[8] = 25   // 03:15
        XCTAssertEqual(shape(glitch), .steady(low: 56, high: 56))
        XCTAssertNil(sentence(glitch))
        // No lowest from the chart, or one that is not the lowest of the readings inside: none.
        let readings = night(early)
        XCTAssertNil(OvernightHRCurve.sentence(readings, record: record(start, end), chartLowest: nil))
        XCTAssertNil(OvernightHRCurve.sentence(readings, record: record(start, end),
                                               chartLowest: reading("2026-11-17T01:15", 55)))
        XCTAssertEqual(OvernightHRCurve.sentence(readings, record: record(start, end),
                                                 chartLowest: reading("2026-11-17T01:15", 54)),
                       "Your heart rate came within 2 bpm of its lowest by 00:45, in the first third of the night.")
    }

    func testOnlyReadingsInsideTheRecordCount() {
        // A reading before sleep would be the highest, and one after waking the lowest; left out, the night is
        // steady.
        let outside = night(Array(repeating: 56, count: 16))
            + [reading("2026-11-16T22:30", 80), reading("2026-11-17T07:30", 40)]
        XCTAssertEqual(OvernightHRCurve.shape(outside, start: start, end: end), .steady(low: 56, high: 56))
        // Readings at the record's very start and end count, and land in the first and last thirds. Each is the
        // night's only low reading, so leaving it out would make the night steady at 60. As the chart's lowest it
        // is inside the record too, so the sentence names it.
        let middle14 = every30(from: "2026-11-16T23:30", Array(repeating: 60, count: 14))
        let atStart = [reading("2026-11-16T23:00", 50)] + middle14
        XCTAssertEqual(OvernightHRCurve.shape(atStart, start: start, end: end), .nearLowest(clock: "23:00", third: 0))
        XCTAssertEqual(sentence(atStart, start: start, end: end),
                       "Your heart rate came within 2 bpm of its lowest by 23:00, in the first third of the night.")
        let atEnd = [reading("2026-11-16T23:00", 60)] + middle14 + [reading("2026-11-17T07:00", 50)]
        XCTAssertEqual(OvernightHRCurve.shape(atEnd, start: start, end: end), .nearLowest(clock: "07:00", third: 2))
        XCTAssertEqual(sentence(atEnd, start: start, end: end),
                       "Your heart rate came within 2 bpm of its lowest by 07:00, in the last third of the night.")
        // 30 bpm stays: as the night's lowest it is the reading named. 29 is left out.
        var low = early
        low[12] = 30   // 05:15
        XCTAssertEqual(shape(low), .nearLowest(clock: "05:15", third: 2))
        low[12] = 29
        XCTAssertEqual(shape(low), .nearLowest(clock: "00:45", third: 0))
        // 180 bpm stays: it widens a steady 177 to 179 night to 180. 181 is left out: kept, it would end it.
        var high = Array([177.0, 178, 179, 178].repeated(4))
        XCTAssertEqual(shape(high), .steady(low: 177, high: 179))
        high[5] = 180
        XCTAssertEqual(shape(high), .steady(low: 177, high: 180))
        high[5] = 181
        XCTAssertEqual(shape(high), .steady(low: 177, high: 179))
    }

    /// A reading over 180 inside the record is left out of the sentence's readings, but the chart draws it. A
    /// steady sentence would say the heart rate stayed in a band the chart shows it leaving: none.
    func testAHighReadingInsideTheRecord() {
        var spike = Array(repeating: 56.0, count: 16)
        spike[8] = 185   // 03:15
        XCTAssertEqual(shape(spike), .steady(low: 56, high: 56))
        XCTAssertNil(sentence(spike))
        // The steady night before sleep: the 190 at 03:00 is inside the 23:40 to 07:10 record.
        var before = steadyValues
        before[8] = 190
        let readings = every30(from: "2026-11-16T23:00", before)
        XCTAssertEqual(OvernightHRCurve.shape(readings, start: steadyStart, end: steadyEnd), .steady(low: 55, high: 58))
        XCTAssertNil(sentence(readings, start: steadyStart, end: steadyEnd))
        // 180 is within the range, so a 177 to 180 night keeps its sentence; 181 is not.
        var high = Array([177.0, 178, 179, 178].repeated(4))
        high[5] = 180
        XCTAssertEqual(sentence(high), "From 23:00 to 07:00 your heart rate stayed between 177 and 180 bpm.")
        high[5] = 181
        XCTAssertNil(sentence(high))
        // Outside the record it does not count: a 185 at 22:30, before sleep, leaves the steady sentence.
        XCTAssertEqual(sentence(night(Array(repeating: 56, count: 16)) + [reading("2026-11-16T22:30", 185)],
                                start: start, end: end),
                       "From 23:00 to 07:00 your heart rate stayed at 56 bpm.")
        // The record's first and last minutes are inside it: a 185 at exactly 23:00, or at exactly 07:00, leaves
        // no sentence.
        XCTAssertNil(sentence(night(Array(repeating: 56, count: 16)) + [reading("2026-11-16T23:00", 185)],
                              start: start, end: end))
        XCTAssertNil(sentence(night(Array(repeating: 56, count: 16)) + [reading("2026-11-17T07:00", 185)],
                              start: start, end: end))
        // A night that came near its lowest keeps its sentence: a reading over 180 is never near the lowest.
        var early185 = early
        early185[8] = 185
        XCTAssertEqual(sentence(early185),
                       "Your heart rate came within 2 bpm of its lowest by 00:45, in the first third of the night.")
    }

    func testNoSentenceWithoutEnoughReadings() {
        // 5 readings, at least one in each third: too few in all.
        let five = every30(from: "2026-11-16T23:30", [60, 58]) + every30(from: "2026-11-17T02:30", [56])
            + every30(from: "2026-11-17T05:00", [57, 59])
        XCTAssertNil(OvernightHRCurve.shape(five, start: start, end: end))
        XCTAssertNil(sentence(five, start: start, end: end))
        // 6 readings, all in the last third.
        XCTAssertNil(sentence(every30(from: "2026-11-17T04:30", [60, 58, 56, 55, 56, 58]), start: start, end: end))
        // 8 readings but one in the middle third.
        let gap = every30(from: "2026-11-16T23:00", [62, 60, 58, 57])
            + every30(from: "2026-11-17T03:00", [56])
            + every30(from: "2026-11-17T05:00", [57, 58, 59])
        XCTAssertNil(sentence(gap, start: start, end: end))
        // 2 in each third is enough.
        let thin = every30(from: "2026-11-16T23:30", [62, 60]) + every30(from: "2026-11-17T02:00", [55, 56])
            + every30(from: "2026-11-17T05:00", [58, 59])
        XCTAssertEqual(OvernightHRCurve.shape(thin, start: start, end: end), .nearLowest(clock: "02:00", third: 1))
        // No readings.
        XCTAssertNil(sentence([], start: start, end: end))
    }

    func testRecordLength() {
        // Under 3 hours: no sentence, however many readings.
        let short = every30(from: "2026-11-17T04:05", [60, 58, 56, 55, 56, 58])
        XCTAssertNil(sentence(short, start: at("2026-11-17T04:00"), end: at("2026-11-17T06:59")))
        // Exactly 3 hours is enough.
        XCTAssertEqual(OvernightHRCurve.shape(short, start: at("2026-11-17T04:00"), end: at("2026-11-17T07:00")),
                       .nearLowest(clock: "05:05", third: 1))
        // Exactly 16 hours is enough; a minute more is not. An end before the start: none either.
        let long = every30(from: "2026-11-16T15:00", Array(repeating: 60, count: 34))
        XCTAssertEqual(OvernightHRCurve.shape(long, start: at("2026-11-16T15:00"), end: at("2026-11-17T07:00")),
                       .steady(low: 60, high: 60))
        XCTAssertNil(sentence(long, start: at("2026-11-16T15:00"), end: at("2026-11-17T07:01")))
        XCTAssertNil(sentence(night(early), start: end, end: start))
    }

    /// The sentences describe the readings only: no cause, no judgement, no other maker's words.
    func testWordingDescribesOnly() {
        let texts = [sentence(early), sentence(middle), sentence(late),
                     OvernightHRCurve.sentence(.steady(low: 55, high: 58), from: "23:40", to: "07:10"),
                     OvernightHRCurve.sentence(.steady(low: 55, high: 55), from: "23:40", to: "07:10")]
            .compactMap { $0 }
        XCTAssertEqual(texts.count, 5)
        for t in texts {
            for w in ["recover", "rest", "meal", "stress", "exercise", "alcohol", "sign", "hammock", "slope",
                      "good", "bad", "poor", "usual", "\u{2014}"] {
                XCTAssertFalse(t.lowercased().contains(w), "\(t) contains \(w)")
            }
        }
    }
}

private extension Array {
    /// The array `count` times over.
    func repeated(_ count: Int) -> [Element] { (0..<count).flatMap { _ in self } }
}
