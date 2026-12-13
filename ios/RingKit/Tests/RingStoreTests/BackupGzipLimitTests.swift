import XCTest
@testable import RingStore

final class BackupGzipLimitTests: XCTestCase {
    func testDecompressAndVerifyRejectOversizedGzipStream() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringstore-gzip-limit-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let rawURL = dir.appendingPathComponent("payload.bin")
        let gzURL = dir.appendingPathComponent("payload.bin.gz")
        let outURL = dir.appendingPathComponent("out.bin")
        try Data(repeating: 0x41, count: 128 * 1024).write(to: rawURL)
        try BackupGzip.compress(from: rawURL.path, to: gzURL.path)

        XCTAssertThrowsError(try BackupGzip.decompress(from: gzURL.path, to: outURL.path, maxBytes: 32 * 1024)) { err in
            guard case BackupGzipError.corrupt = err else {
                return XCTFail("expected corrupt error, got \(err)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path), "oversized temp output must be cleaned up")

        XCTAssertThrowsError(try BackupGzip.verify(gzipAtPath: gzURL.path, maxBytes: 32 * 1024)) { err in
            guard case BackupGzipError.corrupt = err else {
                return XCTFail("expected corrupt error, got \(err)")
            }
        }

        // Within limit still succeeds cleanly
        let hash = try BackupGzip.verify(gzipAtPath: gzURL.path, maxBytes: 256 * 1024)
        XCTAssertEqual(hash.count, 64)
        try BackupGzip.decompress(from: gzURL.path, to: outURL.path, maxBytes: 256 * 1024)
        XCTAssertEqual(try Data(contentsOf: outURL).count, 128 * 1024)
    }
}
