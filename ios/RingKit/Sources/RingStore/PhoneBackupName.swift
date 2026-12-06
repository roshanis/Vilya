// RingStore: the names of the phone's own backups in the folder its owner chose, and which of them
// this install wrote. The twin of MacBackupName: the phone writes "ring-phone-YYYY-MM-DD.db" (the
// phone's local date), through a temporary ".ring-phone-YYYY-MM-DD.db.tmp" (or, when that name is
// taken by a leftover, ".ring-phone-YYYY-MM-DD.1.db.tmp" up to ".9.db.tmp") and a rename. iCloud Drive
// may list a file it has not downloaded as ".ring-phone-YYYY-MM-DD.db.icloud".
//
// A Mac backup name ("ring-YYYY-MM-DD.db", 18 characters) is never a phone backup name (24 characters,
// "ring-phone-" first), and the other way round.
//
// Names and sizes only: the app lists the folder and passes them in, so this is tested without files.
import RingTime

/// One dated backup the phone saved, recognised from its file name.
public struct PhoneBackupName: Hashable, Comparable, Sendable {
    /// The name as listed in the folder.
    public let listedName: String
    /// The day in the name (the phone's local date when the copy was made).
    public let day: RingDay
    /// True for iCloud Drive's stand-in for a file it has not downloaded yet
    /// (".ring-phone-YYYY-MM-DD.db.icloud").
    public let isCloudPlaceholder: Bool

    /// Nil unless `listedName` is exactly "ring-phone-YYYY-MM-DD.db" with a real date, or its iCloud
    /// stand-in ".ring-phone-YYYY-MM-DD.db.icloud". Temporary copies, Mac backups, other names and
    /// paths are nil.
    public init?(_ listedName: String) {
        var core = Substring(listedName)
        var placeholder = false
        if core.hasPrefix("."), core.hasSuffix(".icloud") {
            core = core.dropFirst().dropLast(".icloud".count)
            placeholder = true
        }
        guard core.utf8.count == 24, core.hasPrefix(Self.prefix), core.hasSuffix(".db"),
              let day = RingDay(iso: String(core.dropFirst(Self.prefix.count).dropLast(3))) else { return nil }
        self.listedName = listedName
        self.day = day
        self.isCloudPlaceholder = placeholder
    }

    /// The backup of `day` as the phone writes it.
    public init(day: RingDay) {
        self.listedName = "ring-phone-\(day.iso).db"
        self.day = day
        self.isCloudPlaceholder = false
    }

    static let prefix = "ring-phone-"

    /// The backup's own file name, "ring-phone-YYYY-MM-DD.db" (also for a placeholder).
    public var fileName: String { "ring-phone-\(day.iso).db" }

    /// The temporary name the copy has while it is written, ".ring-phone-YYYY-MM-DD.db.tmp": the first
    /// of `tempNames`.
    public var tempName: String { ".ring-phone-\(day.iso).db.tmp" }

    /// How many more temporary names follow the first one (".1" to ".9").
    public static let moreTempNames = 9

    /// The temporary name number `number` of this day: 0 is `tempName`, then
    /// ".ring-phone-YYYY-MM-DD.1.db.tmp" and so on. No random or identifying part, never a backup name.
    public func numberedTempName(_ number: Int) -> String {
        number == 0 ? tempName : ".ring-phone-\(day.iso).\(number).db.tmp"
    }

    /// Every temporary name a copy of this day may be written under, in the order they are tried: a try
    /// takes the first one that is not listed, so a leftover from a cut-off try never blocks a later one.
    public var tempNames: [String] { (0...Self.moreTempNames).map { numberedTempName($0) } }

    /// iCloud Drive's stand-in name for this day's file, ".ring-phone-YYYY-MM-DD.db.icloud".
    public var placeholderName: String { ".ring-phone-\(day.iso).db.icloud" }

    /// Older day first; on the same day a placeholder sorts before the downloaded file.
    public static func < (a: PhoneBackupName, b: PhoneBackupName) -> Bool {
        if a.day != b.day { return a.day < b.day }
        if a.isCloudPlaceholder != b.isCloudPlaceholder { return a.isCloudPlaceholder }
        return a.listedName < b.listedName
    }

    /// Every phone backup in a folder listing, oldest first. Other names are left out.
    public static func backups(in names: [String]) -> [PhoneBackupName] {
        names.compactMap(PhoneBackupName.init).sorted()
    }

    /// The days that have a phone backup (a file or its stand-in), newest first, each once.
    public static func days(in names: [String]) -> [RingDay] {
        var seen = Set<RingDay>()
        return backups(in: names).reversed().compactMap { seen.insert($0.day).inserted ? $0.day : nil }
    }

    /// The newest phone backup in a folder listing (the downloaded file when both it and its
    /// placeholder are listed), or nil when there is none.
    public static func newest(in names: [String]) -> PhoneBackupName? {
        backups(in: names).last
    }
}

/// One name in a folder listing, with its size in bytes: nil for an iCloud stand-in, a folder, or a
/// file whose size could not be read.
public struct ListedBackup: Hashable, Sendable {
    public let name: String
    public let bytes: Int64?

    public init(name: String, bytes: Int64?) {
        self.name = name
        self.bytes = bytes
    }
}

/// One copy this install wrote: the folder number of the marker it was written under, the day in its
/// name ("YYYY-MM-DD") and its size right after the write. RingDiaryCore's `PhoneBackupState.Copy`
/// has the same three fields.
public struct WrittenCopy: Codable, Hashable, Sendable {
    public var folder: String
    public var day: String
    public var bytes: Int64

    public init(folder: String, day: String, bytes: Int64) {
        self.folder = folder
        self.day = day
        self.bytes = bytes
    }
}

public enum PhoneBackupRetention {
    /// Whether the file of `day` in this folder is a copy this install wrote, so it may be replaced:
    /// the day's file is listed as a downloaded file (not only its stand-in), and `written` has an entry
    /// with this folder's number, that day and exactly the listed size. Anything else is someone else's.
    public static func isOwnCopy(day: RingDay, listing: [ListedBackup], written: [WrittenCopy],
                                 folder: String) -> Bool {
        let name = PhoneBackupName(day: day).fileName
        guard !folder.isEmpty, let listed = listing.first(where: { $0.name == name }), let bytes = listed.bytes else {
            return false
        }
        return written.contains { $0.folder == folder && $0.day == day.iso && $0.bytes == bytes }
    }
}
