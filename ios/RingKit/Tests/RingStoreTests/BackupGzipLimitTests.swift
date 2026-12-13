import XCTest
@testable import RingStore

final class BackupGzipLimitTests: XCTestCase {
    func testDefaultImportLimitIsFourGiBAndVerifyHasNoDefaultLimit() throws {
        XCTAssertEqual(BackupGzip.maxDecompressedBytes, 4 * 1024 * 1024 * 1024)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringstore-gzip-limit-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let rawURL = dir.appendingPathComponent("payload.bin")
        let gzURL = dir.appendingPathComponent("payload.bin.gz")
        let outURL = dir.appendingPathComponent("out.bin")
        try Data(repeating: 0x41, count: 128 * 1024).write(to: rawURL)
        try BackupGzip.compress(from: rawURL.path, to: gzURL.path)

        // verify() has no default size limit so self-verifying a backup the app just wrote never blocks backups.
        let unboundedHash = try BackupGzip.verify(gzipAtPath: gzURL.path)
        XCTAssertEqual(unboundedHash.count, 64)

        // Decompression enforces an explicit cap with its own tooLarge error (not corrupt) and cleans up temp output.
        XCTAssertThrowsError(try BackupGzip.decompress(from: gzURL.path, to: outURL.path, maxBytes: 32 * 1024)) { err in
            XCTAssertEqual(err as? BackupGzipError, .tooLarge(limitBytes: 32 * 1024))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path), "oversized temp output must be cleaned up")

        XCTAssertThrowsError(try BackupGzip.verify(gzipAtPath: gzURL.path, maxBytes: 32 * 1024)) { err in
            XCTAssertEqual(err as? BackupGzipError, .tooLarge(limitBytes: 32 * 1024))
        }

        // HistoryImportError.tooLarge has its own plain description, distinct from damaged.
        let importErr = HistoryImportError.tooLarge(limitBytes: BackupGzip.maxDecompressedBytes)
        XCTAssertTrue(importErr.description.contains("4 GiB"))
        XCTAssertFalse(importErr.description.lowercased().contains("damaged"))

        // Within limit still succeeds cleanly.
        let hash = try BackupGzip.verify(gzipAtPath: gzURL.path, maxBytes: 256 * 1024)
        XCTAssertEqual(hash, unboundedHash)
        try BackupGzip.decompress(from: gzURL.path, to: outURL.path, maxBytes: 256 * 1024)
        XCTAssertEqual(try Data(contentsOf: outURL).count, 128 * 1024)
    }
}
