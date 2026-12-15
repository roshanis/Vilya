// RingReportTests: the data promise D6 (docs/PROMISES.md): daily CSV and JSON hold no name, ring or device
// identifier; one row per day, at most 90 days and 256 KB; a missing value is left empty, never zero.
// Random made-up days from a fixed seed. Limits are written out here, never read from DataExport.
import Foundation
import XCTest
@testable import RingReport
import RingScores
import RingTime

final class PromiseExportTests: XCTestCase {
    private var state: UInt64 = 0

    private func next(_ n: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(n))
    }

    /// A reading, or nothing about a third of the time, or (rarely) an impossible value that must not be written.
    private func maybe(_ low: Double, _ span: Int) -> Double? {
        switch next(12) {
        case 0...3: return nil
        case 4: return [Double.nan, .infinity, 0, -5][next(4)]   // 0 and below: no reading (S6), part 4
        default: return low + Double(next(span * 10)) / 10
        }
    }

    private func randomReport(_ length: ReportLength, seed: UInt64) -> DoctorReport {
        state = seed
        let last = RingDay(iso: "2026-11-22")!
        let window = ReportWindow(lastDay: last, length: length)
        var days: [ReportDay] = []
        for back in stride(from: length.rawValue - 1, through: 0, by: -1) {
            let day = last.adding(days: -back)!
            var night: ReportNight?
            if next(3) > 0 {
                let start = day.adding(days: -1)!.midnight.adding(minutes: 22 * 60 + next(120))!
                night = ReportNight(start: start, end: start.adding(minutes: 300 + next(300))!)
            }
            days.append(ReportDay(date: day, night: night, restingHR: maybe(45, 30), hrv: maybe(15, 80),
                                  spo2: maybe(90, 9), skinTempC: maybe(33, 3),
                                  steps: next(4) == 0 ? nil : (next(40) == 0 ? -5 : next(20000))))
        }
        return DoctorReport(window: window, made: last.midnight.adding(minutes: 495)!, name: "Sample Person", days: days)
    }

    private let mac = #"[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}"#
    private let uuid = #"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#

    func test_D6_aReportNameNeverChangesTheDailyFiles() throws {
        let named = randomReport(.days30, seed: 42)
        let unnamed = DoctorReport(window: named.window, made: named.made, name: nil, days: named.days)
        XCTAssertEqual(try DataExport.csv(named), try DataExport.csv(unnamed))
        XCTAssertEqual(try DataExport.json(named), try DataExport.json(unnamed))
        XCTAssertTrue(FHIRReport.json(named, seed: "test", offsetSeconds: { _ in 0 }).contains("Sample Person"))
        XCTAssertFalse(FHIRReport.json(unnamed, seed: "test", offsetSeconds: { _ in 0 }).contains("Sample Person"))
    }

    func test_D6_exportsHoldOneRowPerDayNoIdentifiersAndLeaveMissingValuesEmpty() throws {
        for (n, length) in [ReportLength.days30, .days60, .days90, .days90, .days90].enumerated() {
            let report = randomReport(length, seed: UInt64(n + 1))
            let json = try DataExport.json(report)
            let csv = try DataExport.csv(report)
            for text in [json, csv] {
                XCTAssertLessThanOrEqual(text.utf8.count, 256 * 1024)
                XCTAssertFalse(text.contains("Sample Person"))
                XCTAssertNil(text.range(of: mac, options: .regularExpression))
                XCTAssertNil(text.range(of: uuid, options: .regularExpression))
                for word in ["nan", "inf", "R09", "Colmi"] { XCTAssertFalse(text.lowercased().contains(word.lowercased()), word) }
            }
            let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let rows = try XCTUnwrap(doc["days"] as? [[String: Any]])
            let lines = csv.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
            XCTAssertEqual(rows.count, length.rawValue)
            XCTAssertEqual(lines.count, length.rawValue + 1)
            XCTAssertLessThanOrEqual(rows.count, 90)
            let header = lines[0].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            for (i, day) in report.days.enumerated() {
                let row = rows[i]
                let cells = lines[i + 1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                XCTAssertEqual(row["date"] as? String, day.date.iso)
                let given: [String: Double?] = [
                    "resting_hr_bpm": day.restingHR, "hrv_ms": day.hrv, "spo2_pct": day.spo2,
                    "skin_temp_c": day.skinTempC, "steps": day.steps.map(Double.init),
                ]
                for (field, value) in given {
                    let column = try XCTUnwrap(header.firstIndex(of: field), field)
                    // A body reading must be above 0 to be written; steps of 0 are a real count, below 0 not.
                    if let v = value, v.isFinite, field == "steps" ? v >= 0 : v > 0 {
                        XCTAssertFalse(row[field] is NSNull, "\(day.date.iso) \(field)")
                        XCTAssertFalse(cells[column].isEmpty, "\(day.date.iso) \(field)")
                    } else {
                        XCTAssertTrue(row[field] is NSNull, "\(day.date.iso) \(field) should be null")
                        XCTAssertEqual(cells[column], "", "\(day.date.iso) \(field) should be empty")
                    }
                }
            }
        }
    }

    func test_D6_neverMoreThanNinetyDays() {
        var days: [ReportDay] = []
        var d = RingDay(iso: "2026-08-01")!
        for _ in 0..<91 { days.append(ReportDay(date: d, restingHR: 55)); d = d.adding(days: 1)! }
        let report = DoctorReport(window: ReportWindow(lastDay: days.last!.date, length: .days90),
                                  made: days.last!.date.midnight, name: nil, days: days)
        if let json = try? DataExport.json(report) {
            XCTAssertLessThanOrEqual(json.components(separatedBy: "\"date\"").count - 1, 90)
        }
        if let csv = try? DataExport.csv(report) {
            XCTAssertLessThanOrEqual(csv.split(separator: "\n").count - 1, 90)
        }
    }
}
