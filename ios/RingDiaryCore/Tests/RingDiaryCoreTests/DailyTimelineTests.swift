import Foundation
import XCTest
@testable import RingDiaryCore

final class DailyTimelineTests: XCTestCase {
    func testTimelineBuildsChronologicalEventsAndScrubsAccurately() {
        var hourly = [Int](repeating: 0, count: 24)
        hourly[8] = 620
        hourly[12] = 410
        hourly[17] = 1950

        let hr = [
            TimelinePoint(minuteOfDay: 8 * 60 + 30, value: 78),
            TimelinePoint(minuteOfDay: 14 * 60 + 30, value: 84),
            TimelinePoint(minuteOfDay: 17 * 60 + 30, value: 142),
        ]
        let stress = [
            TimelinePoint(minuteOfDay: 10 * 60, value: 32),
            TimelinePoint(minuteOfDay: 14 * 60 + 30, value: 74),
        ]

        let timeline = DailyTimelineBuilder.build(
            wakeMinute: 6 * 60 + 42,
            asleepMinutes: 458,
            hourlySteps: hourly,
            dayHR: hr,
            dayStress: stress,
            tags: [.morningWalk, .workout]
        )

        XCTAssertTrue(timeline.hasContent)
        XCTAssertEqual(timeline.events.map(\.kind), [.wake, .firstMovement, .higherStress, .peakActivity, .elevatedHR])
        XCTAssertEqual(timeline.events[0].timeLabel, "06:42")
        XCTAssertTrue(timeline.events[0].title.contains("7\u{00A0}h\u{00A0}38\u{00A0}m"), timeline.events[0].title)
        XCTAssertEqual(timeline.events[3].detail, "1,950 steps")
        XCTAssertEqual(timeline.events[4].detail, "142 bpm")
        XCTAssertEqual(timeline.loggedTags, [.morningWalk, .workout])

        // Scrubbing at 14:35 finds 14:30 HR (84) and stress (74)
        let mid = timeline.reading(at: 14 * 60 + 35)
        XCTAssertEqual(mid.timeLabel, "14:35")
        XCTAssertEqual(mid.hrBPM, 84)
        XCTAssertEqual(mid.stress, 74)
        XCTAssertNil(mid.hourSteps)
        XCTAssertTrue(mid.summaryLine.contains("84 bpm"), mid.summaryLine)
        XCTAssertTrue(mid.summaryLine.contains("Stress 74"), mid.summaryLine)
        XCTAssertFalse(mid.summaryLine.contains("\u{2014}"))

        // Scrubbing at 17:20 finds 17:30 HR (142) and 17:00 hour steps (1,950)
        let eve = timeline.reading(at: 17 * 60 + 20)
        XCTAssertEqual(eve.hrBPM, 142)
        XCTAssertEqual(eve.hourSteps, 1950)
        XCTAssertTrue(eve.summaryLine.contains("1,950 steps"), eve.summaryLine)

        // Scrubbing far from all readings explains calmly
        let quiet = timeline.reading(at: 3 * 60)
        XCTAssertNil(quiet.hrBPM)
        XCTAssertTrue(quiet.summaryLine.contains("No readings around this time"))
    }

    func testEmptyDayProducesEmptyTimeline() {
        let empty = DailyTimelineBuilder.build(
            wakeMinute: nil,
            asleepMinutes: nil,
            hourlySteps: nil,
            dayHR: [],
            dayStress: []
        )
        XCTAssertFalse(empty.hasContent)
        XCTAssertTrue(empty.events.isEmpty)
    }
}
