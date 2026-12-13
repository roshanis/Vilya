import Foundation
import RingKit
import Security

/// The keys that lock Your backups (#128): random 256-bit keys, each its own item in the keychain,
/// marked synchronizable so iCloud Keychain (end-to-end encrypted) keeps them on the owner's other
/// devices and brings them to a new iPhone on the same Apple account. With iCloud Keychain off they stay
/// on this phone. A key is never shown, logged or sent by the app, and never overwritten or removed:
/// a new one is made only when none is there, so a key that arrives later from iCloud is kept beside it
/// and every copy keeps the key that opens it (`BackupLock.key(for:among:)`).
enum BackupKeychain {
    private static let service = "roshi-ring.backup-key"

    /// Every backup key this phone holds, newest first.
    static func all() -> [Data] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items
            .sorted { ($0[kSecAttrCreationDate as String] as? Date ?? .distantPast)
                    > ($1[kSecAttrCreationDate as String] as? Date ?? .distantPast) }
            .compactMap { $0[kSecValueData as String] as? Data }
            .filter { $0.count == 32 }
    }

    /// The key new copies are locked with: the newest key held, or a new one made and kept now. Nil when
    /// the keychain cannot be read or written (for example before the first unlock after a restart).
    static func current() -> Data? {
        if let key = all().first { return key }
        let key = AESGCMBackupSealer.newKey()
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: BackupLock.keyID(key).map { String(format: "%02x", $0) }.joined(),
            kSecAttrSynchronizable as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecAttrLabel as String: "Roshi Ring backup key",
            kSecValueData as String: key,
        ]
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess ? key : nil
    }
}
