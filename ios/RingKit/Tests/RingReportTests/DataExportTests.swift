// RingReportTests: the plain data export (roshi-ring #131). Read back with JSONSerialization; synthetic data only.
import Foundation
import XCTest
@testable import RingReport
import RingScores
import RingTime

final class DataExportTests: XCTestCase {
    private let lastDay = RingDay(iso: "2026-11-22")!

    private func parse(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testJSONHeaderNamesFormatVersionWindowAndUnits() throws {
        let report = ReportSample.report(lastDay: lastDay, length: .days30)
        let doc = try parse(try DataExport.json(report))
        XCTAssertEqual(doc["format"] as? String, "vilya-daily-export")
        XCTAssertEqual(doc["version"] as? Int, 1)
        XCTAssertEqual(doc["made"] as? String, "2026-11-22T08:15")
        XCTAssertEqual(doc["first_day"] as? String, "2026-10-24")
        XCTAssertEqual(doc["last_day"] as? String, "2026-11-22")
        let units = try XCTUnwrap(doc["units"] as? [String: String])
        XCTAssertEqual(units["hrv_ms"], "ms")
        XCTAssertEqual(units["skin_temp_c"], "\u{00B0}C")
        XCTAssertNil(units["date"])
        XCTAssertTrue((doc["notes"] as? [String])?.first?.contains("not medical") == true)
    }

    func testOneRowPerDayWithFixedFieldsInOrder() throws {
        let report = ReportSample.report(lastDay: lastDay, length: .days30)
        let text = try DataExport.json(report)
        let days = try XCTUnwrap(try parse(text)["days"] as? [[String: Any]])
        XCTAssertEqual(days.count, 30)
        XCTAssertEqual(days.first?["date"] as? String, "2026-10-24")
        XCTAssertEqual(days.last?["date"] as? String, "2026-11-22")
        let names = DataExport.fields.map(\.name)
        XCTAssertEqual(names, ["date", "bed_start", "bed_end", "time_in_bed_min", "resting_hr_bpm", "hrv_ms",
                               "spo2_pct", "skin_temp_c", "steps"])
        for row in days { XCTAssertEqual(Set(row.keys), Set(names)) }
        // Written in that order in the file too.
        let firstRow = try XCTUnwrap(text.range(of: "\"date\": \"2026-10-24\""))
        var last = firstRow.lowerBound
        for name in names.dropFirst() {
            let r = try XCTUnwrap(text.range(of: "\"\(name)\"", range: last..<text.endIndex), name)
            last = r.lowerBound
        }
    }

    func testValuesAreRoundedAndMissingIsNullNeverZero() throws {
        let d = RingDay(iso: "2026-11-20")!
        let night = ReportNight(start: WallMinute(iso: "2026-11-19T23:10")!, end: WallMinute(iso: "2026-11-20T06:52")!)
        let full = ReportDay(date: d, night: night, restingHR: 54.4, hrv: 41.26, spo2: 96.44, skinTempC: 33.456, steps: 8412)
        let report = DoctorReport(window: ReportWindow(lastDay: d, length: .days30),
                                  made: WallMinute(iso: "2026-11-20T09:00")!, name: nil, days: [full])
        let rows = try XCTUnwrap(try parse(try DataExport.json(report))["days"] as? [[String: Any]])
        let last = try XCTUnwrap(rows.last)
        XCTAssertEqual(last["bed_start"] as? String, "2026-11-19T23:10")
        XCTAssertEqual(last["bed_end"] as? String, "2026-11-20T06:52")
        XCTAssertEqual(last["time_in_bed_min"] as? Int, 462)
        XCTAssertEqual(last["resting_hr_bpm"] as? Int, 54)
        XCTAssertEqual(last["hrv_ms"] as? Double, 41.3)
        XCTAssertEqual(last["spo2_pct"] as? Double, 96.4)
        XCTAssertEqual(last["skin_temp_c"] as? Double, 33.46)
        XCTAssertEqual(last["steps"] as? Int, 8412)
        let empty = try XCTUnwrap(rows.first)   // a day the caller gave nothing for
        for name in DataExport.fields.map(\.name).dropFirst() {
            XCTAssertTrue(empty[name] is NSNull, name)
        }
        let csv = try DataExport.csv(report).split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(csv.first, "date,bed_start,bed_end,time_in_bed_min,resting_hr_bpm,hrv_ms,spo2_pct,skin_temp_c,steps")
        XCTAssertEqual(csv[1], "2026-10-22,,,,,,,,")
        XCTAssertEqual(csv[30], "2026-11-20,2026-11-19T23:10,2026-11-20T06:52,462,54,41.3,96.4,33.46,8412")
        XCTAssertEqual(csv.count, 32)   // header, 30 days, and the empty string after the last newline
    }

    func testNoNameDeviceOrIdentifierIsWritten() throws {
        let report = ReportSample.report(lastDay: lastDay, length: .days90, name: "Sample Person")
        for text in [try DataExport.json(report), try DataExport.csv(report)] {
            for word in ["Sample Person", "Patient", "Device", "R09", "Colmi", "urn:uuid", "\"id\""] {
                XCTAssertFalse(text.contains(word), word)
            }
            XCTAssertNil(text.range(of: #"[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}"#, options: .regularExpression))
        }
    }

    func testNinetyDaysFitsTheLimits() throws {
        let report = ReportSample.report(lastDay: lastDay, length: .days90)
        let json = try DataExport.json(report)
        XCTAssertLessThan(json.utf8.count, DataExport.maxBytes)
        XCTAssertEqual((try parse(json)["days"] as? [Any])?.count, 90)
        XCTAssertEqual(DataExport.maxDays, 90)
        XCTAssertEqual(ReportLength.allCases.map(\.rawValue).max(), DataExport.maxDays)
    }

    func testTheExportNeverHoldsMoreThanNinetyDays() {
        // 91 days given: the report keeps its 90-day window, so the export holds 90 rows (and checks again itself).
        var days: [ReportDay] = []
        var d = RingDay(iso: "2026-08-01")!
        for _ in 0..<91 { days.append(ReportDay(date: d)); d = d.adding(days: 1)! }
        let window = ReportWindow(lastDay: days.last!.date, length: .days90)
        let report = DoctorReport(window: window, made: window.lastDay.midnight, name: nil, days: days)
        XCTAssertEqual(report.days.count, 90)   // DoctorReport keeps only its window's days
        XCTAssertEqual(try DataExport.csv(report).split(separator: "\n").count, 91)   // header + 90
    }

    func testFileStem() {
        let report = ReportSample.report(lastDay: lastDay, length: .days30)
        XCTAssertEqual(DataExport.fileStem(report), "Ring data 2026-10-24 to 2026-11-22")
    }

    func testSameReportSameBytes() throws {
        let a = ReportSample.report(lastDay: lastDay, length: .days60)
        let b = ReportSample.report(lastDay: lastDay, length: .days60)
        XCTAssertEqual(try DataExport.json(a), try DataExport.json(b))
        XCTAssertEqual(try DataExport.csv(a), try DataExport.csv(b))
    }

    func testAFileOverTheSizeLimitIsRefused() {
        let atLimit = String(repeating: "x", count: DataExport.maxBytes)
        XCTAssertEqual(try DataExport.capped(atLimit), atLimit)
        XCTAssertThrowsError(try DataExport.capped(atLimit + "x")) { error in
            XCTAssertEqual(error as? DataExport.Problem, .tooBig(DataExport.maxBytes + 1))
        }
    }
}
