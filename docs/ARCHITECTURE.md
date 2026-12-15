# Architecture

Vilya (Roshi Ring) is a local-first Apple-platform Swift suite for Colmi smart rings. The iPhone app is the single Bluetooth collector; `RingKit` and `RingDiaryCore` serve as the shared core across iOS, the native macOS SwiftUI companion app (`VilyaMac`), and the offline Swift CLI (`vilya-cli`).

## System overview

```text
                       Colmi Smart Ring (BLE)
                                 |
                      CoreBluetooth (RingSync)
                                 v
                     +----------------------+
                     |    iPhone (Swift)    |
                     |  (single collector)  |
                     +----------------------+
                     | RingGuard            |
                     | RingProtocol         |
                     | RingDecode           |
                     | RingIngest           |
                     | RingStore (SQLite)   |
                     | RingScores           |
                     | RingHealth (Health)  |
                     | RingReport (PDF/CSV) |
                     | RingDiaryCore        |
                     | RingDiary (SwiftUI)  |
                     | RingWidget (Keychain)|
                     +----------------------+
                                 |
                                 v
                  ring.db + chosen backups folder
                   (ring-phone-YYYY-MM-DD.db.gz)
                      /                    \
         read-only + live watch         read-only CLI
                    v                        v
         +--------------------+    +--------------------+
         | VilyaMac (macOS)   |    | vilya-cli (Swift)  |
         | MenuBar + SwiftUI  |    | summary / nights / |
         | Dark Mode, Tags,   |    | reparse / import / |
         | Weekly Review, PDF |    | backup / report    |
         +--------------------+    +--------------------+
```

## Single Bluetooth collector

Colmi smart rings maintain a single BLE connection at a time. The iPhone app (`ios/RingDiary`) is the sole Bluetooth collector so nothing on macOS competes for the ring's link. Both `macos/VilyaMac` and `vilya-cli` are strictly read-only against backups and contain no Bluetooth or network code.

## Core design principles

1. **Raw replies first.** `RingIngestor` writes every raw Bluetooth reply into `raw_packets` before decoding it into `samples` and `sleep_sessions`. Running `RingHistory.reparse()` (or `vilya-cli reparse`) rebuilds all derived rows offline whenever a decoder improves.
2. **Allow-listed writes only.** Every outgoing GATT write passes through `RingGuard`. Writes outside the allow-list (history and battery reads, clock sync after history pull, logging settings, live readings) are refused; destructive opcodes (`0x08` power-off, `0xFF` reset, settings delete) are permanently blocked.
3. **Append-only during sync and import.** `RingDatabase` wraps syncs and imports in a no-delete guard (`withNoDeletes`) so raw replies and prior readings cannot be deleted accidentally.
4. **No network requests in the apps.** Automated tests verify that neither the iOS app nor `VilyaMac` contains network code. Data leaves the phone only through explicit, opt-in Apple OS boundaries: a user-chosen backups folder (such as iCloud Drive), Apple Health, or a manual share sheet action (Report for your doctor / Share plain data).
5. **Single Swift source of truth.** `RingKit` and `RingDiaryCore` are the sole implementation of packet decoding, database rules, history import, scores, body drift, dashboard metrics, Daily Tags, Weekly Review, and plain morning-note wording, verified directly by native Swift unit, fuzz, and randomized promise property tests on both macOS and Linux.

## Repository layout

| Path | Role |
|---|---|
| `ios/RingKit/` | Cross-platform Swift package (builds and tests on Linux CI and macOS/iOS): `RingTime`, `RingProtocol`, `RingGuard`, `RingDecode`, `RingStore`, `RingIngest`, `RingScores`, `RingSync`, `RingHealth`, `RingReport`, `VilyaCLICore`, and `vilya-cli` |
| `ios/RingDiaryCore/` | Shared pure-Swift UI logic: wording rules, backup state, Daily Tags, Weekly Review, widget snapshot rules |
| `ios/RingDiary/` | SwiftUI iPhone app (`RingDiary`, single BLE collector) and Home Screen widget extension (`RingWidget`) |
| `macos/VilyaMac/` | Native macOS 14+ SwiftUI menu-bar and dashboard companion app (`VilyaMacCore`, `VilyaMac`, `VilyaMacTests`) |
| `scripts/autosync_uninstall.sh` | Cleanup helper for Macs that installed the retired legacy morning sync |
| `tools/make_ios_local_config.py` | Stdlib-only helper that creates git-ignored `Local.xcconfig` for free Apple ID signing |
| `tools/ios_screenshots.sh` | Simulator screenshot runner powered by `vilya-cli demo --write-db` |
| `tests/` | Repo-level privacy, documentation, and Xcode project verification tests (`pytest`) |

## Running checks locally

```sh
swift test --package-path ios/RingKit
swift test --package-path ios/RingDiaryCore
swift test --package-path macos/VilyaMac
.venv/bin/python -m pytest -q
```

## Database and backup storage

- `ring.db` uses `WITHOUT ROWID` on `samples(kind, ts)` (removing redundant primary-key index storage) and stores `raw_packets.hex` as compact binary `BLOB`s while staying backward-compatible with legacy hex-text rows.
- `ThreeYearPerformanceTests` (`ios/RingKit/Tests/RingKitTests/ThreeYearPerformanceTests.swift`) builds a 1,095-day synthetic SQLite database once per test run to verify `EXPLAIN QUERY PLAN` index usage (no full-table scans) and time cold Today, 90-day and 365-day Trends, backup + gzip + lock, and `reparse()`.
- Backups are never plain file copies: `RingDatabase.writeBackup` uses `sqlite3_backup_init`, checks integrity and ring tables, streams gzip via `zlib`, verifies the decompressed SHA-256, seals phone backups with AES-256-GCM using a 256-bit key in iCloud Keychain (`BackupLock`), and writes atomically through a temporary name.
