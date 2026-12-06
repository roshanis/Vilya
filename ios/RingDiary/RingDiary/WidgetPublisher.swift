import Foundation
import RingDiaryCore
import Security
import WidgetKit

/// Writes the home screen widget's snapshot, `widget.json`, as one keychain entry (`WidgetKeychain`) in the
/// app's own keychain group, which the widget joins, and asks WidgetKit to draw the widget again. The entry
/// holds only what `WidgetSnapshot` holds: no notes, steps, vitals, battery, ring name or identifier.
///
/// It is written only when its content changed (`WidgetSnapshot.differs`). It can be read after the phone's
/// first unlock since it restarted, so a sync can write it while the phone is locked, and only on this phone:
/// it never goes to iCloud Keychain or to another phone. The widget itself gets no time to run while the phone
/// is locked (its Data Protection is Complete). An update the keychain refuses leaves the old entry, and nothing
/// here deletes it. An entry left by an earlier install of the app (keychain items can outlive deleting the
/// app) is not read back: the first write replaces it, and only then does `current()` trust it. On the main
/// actor, as its callers are.
@MainActor
enum WidgetPublisher {
    /// The entry this install wrote, or nil when there is none, it does not decode, or this install has not
    /// written it yet. A small blocking keychain call on the main actor, made once per publish.
    static func current() -> WidgetSnapshot? {
        guard UserDefaults.standard.bool(forKey: WidgetShare.writtenKey),
              let data = WidgetKeychain.read().data else { return nil }
        return try? WidgetSnapshot.decode(data)
    }

    /// Stores `snapshot` when it differs from the entry, then reloads the widget's timelines.
    static func publish(_ snapshot: WidgetSnapshot) {
        guard snapshot.differs(from: current()), let data = try? snapshot.encoded(), store(data) else { return }
        UserDefaults.standard.set(true, forKey: WidgetShare.writtenKey)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetShare.widgetKind)
    }

    /// Whether this launch has already asked WidgetKit to read the entry again (`reloadOnceAfterLaunch`).
    private static var reloadedThisLaunch = false

    /// The first time the app comes to the front after a launch, asks WidgetKit once to read the entry again,
    /// so a widget left on the placeholder (its read was refused before the phone's first unlock) catches up
    /// without waiting for its own retry. Later calls do nothing.
    static func reloadOnceAfterLaunch() {
        guard !reloadedThisLaunch else { return }
        reloadedThisLaunch = true
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetShare.widgetKind)
    }

    /// Replaces the entry's bytes, or adds the entry when there is none, with its protection set this once.
    private static func store(_ data: Data) -> Bool {
        let entry = WidgetKeychain.query
        let status = SecItemUpdate(entry as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var add = entry
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
