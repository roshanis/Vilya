// RingStoreTests: whose folder is this? The folder check for the phone's backups folder.
// Synthetic numbers only.
import Foundation
import XCTest
@testable import RingStore

final class PhoneBackupFolderTests: XCTestCase {
    private let me = "owner-me"
    private let other = "owner-other"

    private func marker(owner: String, folder: String = "folder-1") -> PhoneBackupFolder.MarkerRead {
        .bytes(PhoneBackupFolder.markerData(owner: owner, folder: folder))
    }

    private func json(_ text: String) -> PhoneBackupFolder.MarkerRead { .bytes(Data(text.utf8)) }

    func testEmptyFolderIsReadyAndGetsAMarker() {
        XCTAssertEqual(PhoneBackupFolder.verdict(names: [], marker: .absent, owner: me),
                       .ready(writeMarker: true, folder: nil))
        // Other files (photos, notes, a leftover temporary copy) do not matter.
        XCTAssertEqual(PhoneBackupFolder.verdict(names: ["photo.jpg", "notes.txt", ".ring-phone-2026-11-19.db.tmp"],
                                                 marker: .absent, owner: me),
                       .ready(writeMarker: true, folder: nil))
    }

    func testMacFolderIsRefused() {
        for names in [["ring-2026-11-15.db"], [".ring-2026-11-15.db.icloud"], ["today.json"], [".today.json.icloud"],
                      ["ring-2026-11-15.db", PhoneBackupFolder.markerName]] {
            XCTAssertEqual(PhoneBackupFolder.verdict(names: names, marker: .absent, owner: me), .macFolder, "\(names)")
            // Also when this install's own marker is there.
            XCTAssertEqual(PhoneBackupFolder.verdict(names: names, marker: marker(owner: me), owner: me), .macFolder,
                           "\(names)")
            XCTAssertEqual(PhoneBackupFolder.verdict(names: names, marker: .notDownloaded, owner: me), .macFolder,
                           "\(names)")
        }
    }

    func testOwnMarkerIsReadyWithItsFolderNumber() {
        XCTAssertEqual(PhoneBackupFolder.verdict(names: [PhoneBackupFolder.markerName, "ring-phone-2026-11-18.db"],
                                                 marker: marker(owner: me, folder: "folder-7"), owner: me),
                       .ready(writeMarker: false, folder: "folder-7"))
    }

    func testOtherOwnerNeedsATakeover() {
        XCTAssertEqual(PhoneBackupFolder.verdict(names: [PhoneBackupFolder.markerName], marker: marker(owner: other),
                                                 owner: me), .otherOwner)
        XCTAssertEqual(PhoneBackupFolder.verdict(names: [PhoneBackupFolder.markerName, "ring-phone-2026-11-18.db"],
                                                 marker: marker(owner: other), owner: me), .otherOwner)
        // An empty owner number of this install never matches anything.
        XCTAssertEqual(PhoneBackupFolder.verdict(names: [PhoneBackupFolder.markerName], marker: marker(owner: me),
                                                 owner: ""), .otherOwner)
    }

    func testBrokenOrForeignMarkerNeedsATakeover() {
        for read in [json("not json"), json("{}"), json(""),
                     json(#"{"folder":"f","kind":"roshi-ring-phone-backups","owner":"owner-me","schema":2}"#),
                     json(#"{"folder":"f","kind":"something-else","owner":"owner-me","schema":1}"#),
                     json(#"{"folder":"f","kind":"roshi-ring-phone-backups","owner":"","schema":1}"#),
                     json(#"{"folder":"","kind":"roshi-ring-phone-backups","owner":"owner-me","schema":1}"#),
                     json(#"{"kind":"roshi-ring-phone-backups","owner":"owner-me","schema":1}"#),
                     json(#"{"folder":1,"kind":"roshi-ring-phone-backups","owner":"owner-me","schema":1}"#)] {
            XCTAssertEqual(PhoneBackupFolder.verdict(names: [PhoneBackupFolder.markerName], marker: read, owner: me),
                           .otherOwner, "\(read)")
        }
        // The same marker text with the right schema and kind is this install's.
        XCTAssertEqual(PhoneBackupFolder.verdict(
            names: [PhoneBackupFolder.markerName],
            marker: json(#"{"folder":"f","kind":"roshi-ring-phone-backups","owner":"owner-me","schema":1}"#), owner: me),
            .ready(writeMarker: false, folder: "f"))
    }

    func testPhoneBackupsWithoutMarkerNeedATakeover() {
        XCTAssertEqual(PhoneBackupFolder.verdict(names: ["ring-phone-2026-11-18.db"], marker: .absent, owner: me),
                       .otherOwner)
        XCTAssertEqual(PhoneBackupFolder.verdict(names: [".ring-phone-2026-11-18.db.icloud"], marker: .absent, owner: me),
                       .otherOwner)
    }

    func testMarkerNotDownloadedIsNotReadableNeverOtherOwner() {
        XCTAssertEqual(PhoneBackupFolder.verdict(names: [PhoneBackupFolder.markerPlaceholderName,
                                                         "ring-phone-2026-11-18.db"],
                                                 marker: .notDownloaded, owner: me), .notReadable)
        XCTAssertEqual(PhoneBackupFolder.verdict(names: [], marker: .notDownloaded, owner: me), .notReadable)
    }

    func testMarkerHoldsOnlySchemaKindOwnerAndFolder() throws {
        let data = PhoneBackupFolder.markerData(owner: "owner-1", folder: "folder-2")
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       #"{"folder":"folder-2","kind":"roshi-ring-phone-backups","owner":"owner-1","schema":1}"#)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object.keys.sorted(), ["folder", "kind", "owner", "schema"])
        XCTAssertEqual(PhoneBackupFolder.markerName, "roshi-ring-backups.json")
        XCTAssertEqual(PhoneBackupFolder.markerKind, "roshi-ring-phone-backups")
    }
}
