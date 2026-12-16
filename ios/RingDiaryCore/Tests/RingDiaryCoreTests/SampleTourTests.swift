import Foundation
import XCTest
@testable import RingDiaryCore

final class SampleTourTests: XCTestCase {
    func testFoldedCardSummariesGuardNonFiniteVitalsAndHonorCounts() {
        let g = Wording.unitGap
        let start = Date(timeIntervalSince1970: 1_765_000_000)
        let end = start.addingTimeInterval(435 * 60 + 20) // rounds to 435 min, matching LastNightCard
        let roundedInBed = Int((end.timeIntervalSince(start) / 60).rounded())
        XCTAssertEqual(CardFolding.nightSummary(asleepMinutes: 389, inBedMinutes: roundedInBed), "6\(g)h\(g)29\(g)m asleep")
        XCTAssertEqual(CardFolding.nightSummary(asleepMinutes: nil, inBedMinutes: roundedInBed), "7\(g)h\(g)15\(g)m in bed")
        XCTAssertNil(CardFolding.nightSummary(asleepMinutes: nil, inBedMinutes: nil))

        XCTAssertEqual(CardFolding.vitalsSummary(restingHR: 51.4, hrv: 44.2), "51 bpm · 44 ms")
        XCTAssertEqual(CardFolding.vitalsSummary(restingHR: 51.4, hrv: nil), "51 bpm")
        XCTAssertNil(CardFolding.vitalsSummary(restingHR: nil, hrv: nil))
        // Non-finite values (.infinity, -.infinity, .nan) must never trap Int(...) rounding.
        XCTAssertNil(CardFolding.vitalsSummary(restingHR: .infinity, hrv: .nan))
        XCTAssertNil(CardFolding.vitalsSummary(restingHR: -.infinity, hrv: .infinity))
        XCTAssertEqual(CardFolding.vitalsSummary(restingHR: .infinity, hrv: 44.2), "44 ms")
        XCTAssertEqual(CardFolding.vitalsSummary(restingHR: 51.4, hrv: .nan), "51 bpm")

        // When Hide stress is on, callers pass 0 for stressCount so hidden readings are not counted.
        XCTAssertEqual(CardFolding.throughTheDaySummary(stressCount: 18, hrvCount: 12, tempCount: 6), "36 readings")
        XCTAssertEqual(CardFolding.throughTheDaySummary(stressCount: 0, hrvCount: 12, tempCount: 6), "18 readings")
        XCTAssertEqual(CardFolding.throughTheDaySummary(stressCount: 1, hrvCount: 0, tempCount: 0), "1 reading")
        XCTAssertNil(CardFolding.throughTheDaySummary(stressCount: 0, hrvCount: 0, tempCount: 0))

        XCTAssertEqual(CardFolding.timelineSummary(hasSleep: true, activeHours: 8), "Sleep · 8 active hours")
        XCTAssertEqual(CardFolding.timelineSummary(hasSleep: true, activeHours: 1), "Sleep · 1 active hour")
        XCTAssertEqual(CardFolding.timelineSummary(hasSleep: true, activeHours: 0), "Sleep recorded")
        XCTAssertEqual(CardFolding.timelineSummary(hasSleep: false, activeHours: 1), "1 active hour")
        XCTAssertNil(CardFolding.timelineSummary(hasSleep: false, activeHours: 0))
    }

    func testSampleTourAlignsWithTodayMomentAndUsesWellnessWording() {
        let s = SampleTour.sample
        XCTAssertEqual(s.days.count, 7)
        XCTAssertGreaterThan(s.battery.percent, 25)
        // Includes at least one shorter night (< 7h) and one lighter day (< 5,000 steps).
        XCTAssertTrue(s.days.contains { $0.asleepMinutes < 420 })
        XCTAssertTrue(s.days.contains { $0.steps < 5_000 })

        // Every sample minute resolves back to its exact TodayMoment.Moment under the tour's wake time.
        for moment in TodayMoment.Moment.allCases {
            let resolved = TodayMoment.moment(
                minuteOfDay: SampleTour.sampleMinute(for: moment),
                wakeMinute: s.wakeMinute,
                needMinutes: 8 * 60
            )
            XCTAssertEqual(resolved, moment, "SampleTour minute did not resolve to \(moment)")
            XCTAssertFalse(SampleTour.pickerLabel(for: moment).isEmpty)
            XCTAssertFalse(SampleTour.heading(for: moment).isEmpty)
        }

        // Naming & copy checks: Raavu, no open-Bluetooth note on SetupView, unitGap in duration literals.
        XCTAssertTrue(SampleTour.tourBanner.contains("Raavu"))
        XCTAssertFalse(SampleTour.privacyDisclosure.lowercased().contains("bluetooth"))
        let g = Wording.unitGap
        XCTAssertTrue(s.experiment.summaryLine.contains("24\(g)m"))
        XCTAssertTrue(s.experiment.summaryLine.contains("7\(g)h\(g)02\(g)m"))
        XCTAssertTrue(s.experiment.summaryLine.contains("7\(g)h\(g)26\(g)m"))

        let forbidden = ["diagnos", "disease", "illness", "treat", "symptom", "medical", "accura", "\u{2014}"]
        let texts = [s.today.headline, s.battery.statusLine, s.experiment.title,
                     s.experiment.progressLine, s.experiment.summaryLine,
                     SampleTour.tourBanner, SampleTour.privacyDisclosure]
            + TodayMoment.Moment.allCases.map { SampleTour.leadSummary(for: $0) }
            + TodayMoment.Moment.allCases.map { SampleTour.heading(for: $0) }
        for text in texts {
            let lower = text.lowercased()
            for word in forbidden {
                XCTAssertFalse(lower.contains(word), "\(text) contained \(word)")
            }
        }
    }
}
