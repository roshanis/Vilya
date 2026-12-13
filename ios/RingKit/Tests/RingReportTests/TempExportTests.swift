import Foundation
import XCTest
@testable import RingReport

final class TempExportTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("temp-export-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private struct Refused: Error {}

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testBothFilesAreWrittenInOrder() throws {
        let dir = root.appendingPathComponent("a")
        let urls = try TempExport.write(into: dir, files: [("x.json", { Data("{}".utf8) }), ("x.csv", { Data("d\n".utf8) })])
        XCTAssertEqual(urls.map(\.lastPathComponent), ["x.json", "x.csv"])
        XCTAssertTrue(urls.allSatisfy(exists))
    }

    func testAFailedSecondWriteLeavesNothingBehind() {
        let dir = root.appendingPathComponent("b")
        XCTAssertThrowsError(try TempExport.write(into: dir, files: [
            ("x.json", { Data("{}".utf8) }),
            ("x.csv", { throw Refused() }),
        ]))
        XCTAssertFalse(exists(dir))
    }

    func testAWriterThatEndsAfterThePageClosedRemovesOnlyItsOwnFolder() throws {
        var ticket = TempExport.Ticket()
        let old = ticket.start()
        let oldDir = root.appendingPathComponent(old.uuidString)
        // The page closes (the ticket is invalidated and the folder cleared) before the writer has begun.
        ticket.invalidate()
        try? FileManager.default.removeItem(at: root)
        // A newer request, on a page opened again.
        let new = ticket.start()
        let newDir = root.appendingPathComponent(new.uuidString)
        _ = try TempExport.write(into: newDir, files: [("n.json", { Data("{}".utf8) })])
        // The old writer resumes and writes its files after all.
        _ = try TempExport.write(into: oldDir, files: [("o.json", { Data("{}".utf8) }), ("o.csv", { Data() })])
        XCTAssertFalse(ticket.isCurrent(old))
        try? FileManager.default.removeItem(at: oldDir)
        XCTAssertFalse(exists(oldDir))
        XCTAssertTrue(exists(newDir.appendingPathComponent("n.json")))
        XCTAssertTrue(ticket.isCurrent(new))
    }

    func testANewRequestMakesTheOlderOneStale() {
        var ticket = TempExport.Ticket()
        let first = ticket.start()
        let second = ticket.start()
        XCTAssertFalse(ticket.isCurrent(first))
        XCTAssertTrue(ticket.isCurrent(second))
        ticket.invalidate()
        XCTAssertFalse(ticket.isCurrent(second))
    }
}
