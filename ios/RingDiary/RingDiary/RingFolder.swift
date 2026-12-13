import Foundation

/// The app's own folder for the ring data: `Library/Application Support/Ring`, where ring.db is. Made when
/// missing, protected until the phone is first unlocked after a restart (as `PhoneRingStore.open` makes it),
/// so a background sync can write while the phone is locked. Every file the app keeps there is in this folder.
enum RingFolder {
    /// The folder, made when missing; throws when Application Support or the folder cannot be made.
    static func url() throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("Ring", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir
    }

    /// The file `name` in the folder.
    static func file(_ name: String) throws -> URL {
        try url().appendingPathComponent(name, isDirectory: false)
    }
}
