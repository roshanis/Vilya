import Foundation
import RingDiaryCore
import RingKit
import RingSync
import UIKit

extension RingSyncModel {
    // MARK: history from the Mac

    /// Imports the newest backup from the picked backups folder and shows what it added.
    func importFromMac() {
        guard !isDemo, !isImporting, syncTask == nil else { return }
        start()
        guard let store else { return }
        guard let bookmark = defaults.data(forKey: SummaryModel.folderBookmarkKey) else {
            importSummary = ImportSummary(title: MacBackupCopy.noFolder, lines: [])
            return
        }
        isImporting = true
        importSummary = nil
        Task {
            var imported = false
            let copied = await SummaryModel.runBlockingIO {
                MacBackupCopy.newest(bookmark: bookmark)
            }
            switch copied {
            case .failure(let problem):
                importSummary = ImportSummary(title: problem.text, lines: [])
            case .success(let copy):
                do {
                    let report = try await store.importBackup(atPath: copy.path, now: Date())
                    importSummary = Self.summary(of: report)
                    imported = true
                } catch PhoneRingStore.StoreError.busy {
                    importSummary = ImportSummary(title: "A ring sync is running. Try again when it's done.", lines: [])
                } catch let error as HistoryImportError {
                    importSummary = ImportSummary(title: Self.text(for: error), lines: [])
                } catch {
                    importSummary = ImportSummary(title: "The import didn't work, and nothing was changed. Try again later.",
                                                  lines: [])
                }
                copy.remove()
            }
            isImporting = false
            await refreshPhoneSummary()
            if imported { HealthExportModel.shared.trigger(.importEnded) }
        }
    }

    // MARK: the phone's own backups

    /// Restores history from a chosen phone backup file (locked, or a plain `.db.gz` / `.db` from before
    /// locking) using the same add-only, `withNoDeletes` import path as `importFromMac`. A locked copy is
    /// opened with the keys in this phone's keychain (`BackupKeychain.all()`).
    func restorePhoneBackup(from url: URL) {
        guard !isDemo, !isImporting, syncTask == nil, !backups.isSaving else { return }
        start()
        guard let store else { return }
        isImporting = true
        restoreSummary = nil
        Task {
            var imported = false
            let copied = await SummaryModel.runBlockingIO {
                MacBackupCopy.copyPickedBackup(url)
            }
            switch copied {
            case .failure(let problem):
                restoreSummary = ImportSummary(title: problem.text, lines: [])
            case .success(let copy):
                do {
                    let keys = BackupKeychain.all()
                    let report = try await store.importPhoneBackup(atPath: copy.path, keys: keys,
                                                                   sealer: AESGCMBackupSealer(), now: Date())
                    restoreSummary = Self.summary(of: report)
                    imported = true
                } catch PhoneRingStore.StoreError.busy {
                    restoreSummary = ImportSummary(title: "A ring sync is running. Try again when it's done.", lines: [])
                } catch let error as BackupLockError {
                    restoreSummary = ImportSummary(title: Self.restoreText(for: error), lines: [])
                } catch let error as HistoryImportError {
                    restoreSummary = ImportSummary(title: Self.restoreText(for: error), lines: [])
                } catch {
                    restoreSummary = ImportSummary(title: PhoneBackupRestoreWording.restoreFailed, lines: [])
                }
                copy.remove()
            }
            isImporting = false
            await refreshPhoneSummary()
            if imported { HealthExportModel.shared.trigger(.importEnded) }
        }
    }

    static func restoreText(for error: BackupLockError) -> String {
        switch error {
        case .wrongKey: return PhoneBackupRestoreWording.noKey
        case .newerVersion: return PhoneBackupRestoreWording.newerVersion
        case .damaged, .notLocked: return PhoneBackupRestoreWording.damaged
        case .badKey: return PhoneBackupRestoreWording.restoreFailed
        }
    }

    static func restoreText(for error: HistoryImportError) -> String {
        switch error {
        case .notSQLite, .notRingDatabase: return PhoneBackupRestoreWording.notABackup
        case .damaged: return PhoneBackupRestoreWording.damaged
        case .tooLarge: return PhoneBackupRestoreWording.tooLarge
        case .cannotRead: return PhoneBackupRestoreWording.copyFailed
        case .sameDatabase: return text(for: error)
        }
    }

    /// Whether a sync, Choose my ring or the Mac import is running, so Back up now waits.
    var busyForBackup: Bool { syncTask != nil || isSyncing || isImporting || isFinding }

    /// The person picked a folder for this phone's backups (Ring tab > Your backups). The first backup
    /// after the folder check reads whether the phone has data and whether a sync runs as they are then.
    func chooseBackupFolder(_ url: URL) {
        guard !isDemo else { return }
        start()
        backups.chooseFolder(url, store: store) { [weak self] in
            (hasData: self?.phoneHasData ?? false, busy: self?.busyForBackup ?? true)
        }
    }

    /// Back up now (Ring tab > Your backups). Never starts a sync and never asks the ring for anything.
    func backUpNow() {
        guard !isDemo else { return }
        start()
        backups.backUpNow(store: store, hasData: phoneHasData, busy: busyForBackup)
    }

    /// The size of the phone's database now, for the alert before the folder picker (0 when unknown).
    func databaseBytes() async -> Int64 {
        await store?.databaseBytes() ?? 0
    }

    static func summary(of report: HistoryImportReport) -> ImportSummary {
        if report.alreadyImported {
            return ImportSummary(title: "Your Mac's newest backup is already here. Nothing new to add.", lines: [])
        }
        let added = Wording.steps(report.rowsAdded) ?? "\(report.rowsAdded)"
        var lines: [String] = []
        for (table, label) in [("samples", "Readings"), ("sleep_sessions", "Nights"), ("raw_packets", "Raw ring data"),
                               ("sync_runs", "Syncs"), ("battery_log", "Battery readings")] {
            guard let c = report.tables[table], c.source > 0 else { continue }
            var line = "\(label): \(Wording.steps(c.added) ?? "0") new, \(Wording.steps(c.present) ?? "0") already here"
            if c.conflicts > 0 { line += ", \(Wording.steps(c.conflicts) ?? "0") kept as they are on this phone" }
            lines.append(line)
        }
        return ImportSummary(title: "Added \(added) readings from your Mac's backup.", lines: lines)
    }

    static func text(for error: HistoryImportError) -> String {
        switch error {
        case .notSQLite, .notRingDatabase:
            return "That file isn't a ring backup from your Mac. Nothing was changed."
        case .damaged:
            return "The newest backup didn't pass its check. Nothing was changed. Tomorrow's backup will be tried."
        case .tooLarge:
            return PhoneBackupRestoreWording.tooLarge
        case .cannotRead:
            return MacBackupCopy.notCopied
        case .sameDatabase:
            return "That is this phone's own data. Nothing was changed."
        }
    }

}
