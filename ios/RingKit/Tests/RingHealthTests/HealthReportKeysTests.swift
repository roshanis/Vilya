// The stored form of a run's report: the app keeps it as JSON (`health.last-report`) and RingDiaryCore's
// `HealthLastRun` reads `at`, `failed` and `clockSkips` from it, so these key names must not change.
import Foundation
import XCTest
@testable import RingHealth

final class HealthReportKeysTests: XCTestCase {
    /// The three fields the card reads, under the names RingDiaryCore expects.
    private struct CardFields: Decodable, Equatable {
        var at: Int64
        var failed: Bool
        var clockSkips: Int
    }

    func testTheReportsJSONKeysAreItsFieldNames() throws {
        let report = HealthExportReport(at: 1_795_009_500, written: 12, replaced: 1, deleted: 2, unchanged: 40,
                                        skipped: 3, clockSkips: 2, groupsLeft: 0, failed: true)
        let data = try JSONEncoder().encode(report)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(Set(object?.keys.map { $0 } ?? []),
                       ["at", "written", "replaced", "deleted", "unchanged", "skipped", "clockSkips", "groupsLeft",
                        "failed"])
        XCTAssertEqual(try JSONDecoder().decode(CardFields.self, from: data),
                       CardFields(at: 1_795_009_500, failed: true, clockSkips: 2))
        XCTAssertEqual(try JSONDecoder().decode(HealthExportReport.self, from: data), report)
    }
}
