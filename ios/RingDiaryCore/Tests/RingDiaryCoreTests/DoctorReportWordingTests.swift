// RingDiaryCoreTests: the texts of the report for the doctor. Plain words: none of the words the app
// never uses, and no judgement of the numbers.
import Foundation
import XCTest
import RingDiaryCore

final class DoctorReportWordingTests: XCTestCase {
    func testTextsHoldNoBannedOrJudgementWord() {
        let banned = try! NSRegularExpression(pattern:
            #"(?i)\b(diagnos\w*|disease\w*|illness\w*|ill|sick\w*|treat\w*|symptom\w*|medical advice|"#
            + #"normal|abnormal|healthy|unhealthy|risk\w*|warning|danger\w*|good|bad|poor|concern\w*)\b|—"#)
        for t in DoctorReportWording.all {
            XCTAssertFalse(t.isEmpty)
            XCTAssertNil(banned.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), t)
        }
        XCTAssertTrue(DoctorReportWording.filesFooter.contains("not a medical device"))
    }

    func testDataExportTextsSayWhatIsLeftOut() {
        XCTAssertTrue(DoctorReportWording.all.contains(DoctorReportWording.dataFooter))
        XCTAssertTrue(DoctorReportWording.dataFooter.contains("No name, ring name or device details"))
        XCTAssertTrue(DoctorReportWording.dataFooter.contains("check what it keeps"))
        XCTAssertNotEqual(DoctorReportWording.dataButton, DoctorReportWording.shareButton)
    }

    func testCountedTexts() {
        XCTAssertEqual(DoctorReportWording.coverage(21, of: 30), "Days with data: 21 of 30")
        XCTAssertEqual(DoctorReportWording.metricLine(days: 1, average: "58 bpm"), "1 day, average 58 bpm")
        XCTAssertEqual(DoctorReportWording.metricLine(days: 26, average: "7 h 13 min"), "26 days, average 7 h 13 min")
    }
}
