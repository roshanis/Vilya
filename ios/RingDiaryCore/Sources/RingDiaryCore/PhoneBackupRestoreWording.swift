// RingDiaryCore: wording for Ring tab > Your backups > Restore from a backup.
// Wellness wording only, no em-dashes, 24-hour times.
import Foundation

public enum PhoneBackupRestoreWording {
    public static let buttonTitle = "Restore from a backup"
    public static let restoring = "Restoring backup\u{2026}"
    public static let confirmTitle = "Restore from a backup?"
    public static let confirmMessage =
        "Choose a backup file (ring-phone-YYYY-MM-DD.db.gz or .db) to add any history this phone doesn't have yet. Nothing already on this phone is overwritten or deleted, and the backup file isn't changed."
    public static let confirmChoose = "Choose a backup file"
    public static let confirmCancel = "Cancel"
    public static let stillDownloading =
        "That backup is still downloading from iCloud. Try again in a minute, with the phone online."
    public static let copyFailed =
        "Roshi Ring couldn't read that backup file. Try again in a minute, with the phone online."
    public static let restoreFailed =
        "The restore didn't work, and nothing was changed. Try again later."
}
