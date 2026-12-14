// The app's leftover temporary copies, and the capped read of small files. Synthetic names and bytes only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class FileSafetyTests: XCTestCase {
    private let id = "0F5E0B4A-7C2D-4E9B-9A11-3B6D2C8E5F10"
    private let prefixes = ["phone-backup-", "mac-import-"]

    // MARK: TempCopies

    func testLeftoversAreTheCopiesOfBothKinds() {
        let names = ["phone-backup-\(id)", "mac-import-\(id)", "mac-import-\(id.lowercased())"]
        XCTAssertEqual(TempCopies.leftovers(in: names, prefixes: prefixes), names)
    }

    func testLeftoversIncludeRestoreAndGzipPrefixes() {
        let all = ["phone-backup-", "mac-import-", "phone-restore-", "ring-import-gz-"]
        let names = [
            "phone-backup-\(id)",
            "mac-import-\(id)",
            "phone-restore-\(id)",
            "ring-import-gz-\(id)",
            "unrelated-\(id)",
        ]
        XCTAssertEqual(TempCopies.leftovers(in: names, prefixes: all), Array(names.prefix(4)))
    }

    func testOtherNamesAreKept() {
        let names = ["phone-backup-", "phone-backup-x", "phone-backup-\(id)x", "phone-backup-\(id)/a",
                     "xphone-backup-\(id)", "mac-import", "health-export-sample.db", "\(id)", "Phone-Backup-\(id)",
                     ".phone-backup-\(id)", "phone-backup-\(id).db", ""]
        XCTAssertEqual(TempCopies.leftovers(in: names, prefixes: prefixes), [])
    }

    func testOnlyTheGivenPrefixes() {
        let names = ["phone-backup-\(id)", "mac-import-\(id)"]
        XCTAssertEqual(TempCopies.leftovers(in: names, prefixes: ["mac-import-"]), ["mac-import-\(id)"])
        XCTAssertEqual(TempCopies.leftovers(in: names, prefixes: []), [])
        XCTAssertEqual(TempCopies.leftovers(in: names, prefixes: [""]), [])
    }

    // MARK: CappedRead

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("capped-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func file(_ bytes: Int) throws -> URL {
        let url = dir.appendingPathComponent("f-\(bytes)")
        try Data(repeating: 0x7B, count: bytes).write(to: url)
        return url
    }

    func testLimitIsOneMegabyte() {
        XCTAssertEqual(CappedRead.limit, 1_048_576)
    }

    func testSmallFileIsReadWhole() throws {
        XCTAssertEqual(CappedRead.read(try file(0)), .data(Data()))
        XCTAssertEqual(CappedRead.read(try file(3)), .data(Data([0x7B, 0x7B, 0x7B])))
        XCTAssertEqual(CappedRead.data(try file(3)), Data([0x7B, 0x7B, 0x7B]))
    }

    func testFileAtTheLimitIsRead() throws {
        XCTAssertEqual(CappedRead.read(try file(10), limit: 10), .data(Data(repeating: 0x7B, count: 10)))
        XCTAssertEqual(CappedRead.data(try file(CappedRead.limit))?.count, CappedRead.limit)
    }

    func testFileOverTheLimitIsRefused() throws {
        XCTAssertEqual(CappedRead.read(try file(11), limit: 10), .tooBig)
        XCTAssertEqual(CappedRead.read(try file(CappedRead.limit + 1)), .tooBig)
        XCTAssertNil(CappedRead.data(try file(CappedRead.limit + 1)))
        XCTAssertEqual(CappedRead.read(try file(1), limit: 0), .tooBig)
    }

    func testMissingFileIsUnreadable() {
        XCTAssertEqual(CappedRead.read(dir.appendingPathComponent("none")), .unreadable)
        XCTAssertNil(CappedRead.data(dir.appendingPathComponent("none")))
    }

    // CacheMove (Codex review of PR 61): the old summary goes only once a good copy is in the file.
    private let good = Data("good".utf8), bad = Data()
    private func isGood(_ d: Data) -> Bool { d == Data("good".utf8) }

    func testCacheMoveWithNothingInTheSettings() {
        XCTAssertEqual(CacheMove.decide(old: nil, current: good, isGood: isGood), .nothing)
        XCTAssertEqual(CacheMove.decide(old: nil, current: nil, isGood: isGood), .nothing)
    }

    func testCacheMoveRemovesTheOldCopyOnlyWhenTheFileIsGood() {
        XCTAssertEqual(CacheMove.decide(old: good, current: good, isGood: isGood), .removeOld)
    }

    func testAnEmptyOrDamagedFileDoesNotCostTheOldSummary() {
        XCTAssertEqual(CacheMove.decide(old: good, current: bad, isGood: isGood), .writeOldThenRemove)
        XCTAssertEqual(CacheMove.decide(old: good, current: Data("{".utf8), isGood: isGood), .writeOldThenRemove)
        XCTAssertEqual(CacheMove.decide(old: good, current: nil, isGood: isGood), .writeOldThenRemove)
    }

    func testAnOldCopyThatIsNotASummaryIsDropped() {
        XCTAssertEqual(CacheMove.decide(old: bad, current: nil, isGood: isGood), .dropOld)
        XCTAssertEqual(CacheMove.decide(old: bad, current: good, isGood: isGood), .removeOld)
    }
}
