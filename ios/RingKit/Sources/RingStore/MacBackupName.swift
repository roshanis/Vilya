// RingStore: the names of the Mac's dated backups. Source of truth: backup_db.sh, which writes a
// checked, gzip-compressed ring.db each day to "iCloud Drive/Colmi Ring Backups/ring-YYYY-MM-DD.db.gz"
// (and earlier versions wrote uncompressed "ring-YYYY-MM-DD.db"), one file per day, moved into place
// from a temporary ".ring-YYYY-MM-DD.db.gz.<process id>.tmp". The same folder holds today.json and
// its own temporary files, which are not backups.
//
// Names only: the app lists the folder and passes the names in, so this is tested without files.
import RingTime

/// One dated backup of the Mac's ring.db, recognised from its file name.
public struct MacBackupName: Hashable, Comparable, Sendable {
    /// The name as listed in the folder.
    public let listedName: String
    /// The day in the name (the Mac's local date of the backup).
    public let day: RingDay
    /// True for iCloud Drive's stand-in for a file it has not downloaded yet
    /// (".ring-YYYY-MM-DD.db.gz.icloud" or ".ring-YYYY-MM-DD.db.icloud"): the app must have it
    /// downloaded before it can be copied.
    public let isCloudPlaceholder: Bool
    /// True for a gzip-compressed backup ("ring-YYYY-MM-DD.db.gz"), false for legacy uncompressed ".db".
    public let isCompressed: Bool

    /// The backup's own file name, "ring-YYYY-MM-DD.db.gz" or "ring-YYYY-MM-DD.db" (also for a placeholder).
    public var fileName: String { isCompressed ? "ring-\(day.iso).db.gz" : "ring-\(day.iso).db" }

    /// Nil unless `listedName` is exactly "ring-YYYY-MM-DD.db.gz" or "ring-YYYY-MM-DD.db" with a real
    /// date, or its iCloud stand-in ".ring-YYYY-MM-DD.db(.gz).icloud". Temporary copies (".ring-….tmp"),
    /// other names and paths are nil.
    public init?(_ listedName: String) {
        var core = Substring(listedName)
        var placeholder = false
        if core.hasPrefix("."), core.hasSuffix(".icloud") {
            core = core.dropFirst().dropLast(".icloud".count)
            placeholder = true
        }
        let compressed: Bool
        let iso: Substring
        if core.utf8.count == 21, core.hasPrefix("ring-"), core.hasSuffix(".db.gz") {
            compressed = true
            iso = core.dropFirst(5).dropLast(6)
        } else if core.utf8.count == 18, core.hasPrefix("ring-"), core.hasSuffix(".db") {
            compressed = false
            iso = core.dropFirst(5).dropLast(3)
        } else {
            return nil
        }
        guard let day = RingDay(iso: String(iso)) else { return nil }
        self.listedName = listedName
        self.day = day
        self.isCloudPlaceholder = placeholder
        self.isCompressed = compressed
    }

    /// Older day first; on the same day a placeholder sorts before a downloaded file, and a legacy
    /// uncompressed ".db" sorts before a compressed ".db.gz" so `newest(in:)` prefers ".db.gz".
    public static func < (a: MacBackupName, b: MacBackupName) -> Bool {
        if a.day != b.day { return a.day < b.day }
        if a.isCloudPlaceholder != b.isCloudPlaceholder { return a.isCloudPlaceholder }
        if a.isCompressed != b.isCompressed { return !a.isCompressed }
        return a.listedName < b.listedName
    }

    /// The folder in iCloud Drive that backup_db.sh writes to.
    public static let folderName = "Colmi Ring Backups"

    /// Every dated backup in a folder listing, oldest first. Other names are left out.
    public static func backups(in names: [String]) -> [MacBackupName] {
        names.compactMap(MacBackupName.init).sorted()
    }

    /// The newest dated backup in a folder listing (the downloaded file when both it and its
    /// placeholder are listed, and ".db.gz" over ".db" on the same day), or nil when there is none.
    public static func newest(in names: [String]) -> MacBackupName? {
        backups(in: names).last
    }
}
