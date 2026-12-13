# Architecture

Vilya (Roshi Ring) is a local-first, dual-platform companion for Colmi smart rings: a Python toolkit for macOS and a native SwiftUI app for iPhone, sharing one SQLite database format and verified to match through cross-language golden tests.

## System overview

```text
                       Colmi Smart Ring (BLE)
                      /                      \
       CoreBluetooth (bleak)            CoreBluetooth (RingSync)
            /                                        \
   +--------------------+                   +----------------------+
   |   macOS (Python)   |                   |    iPhone (Swift)    |
   +--------------------+                   +----------------------+
   | ring_pin.py        |                   | RingGuard            |
   | ring_guard.py      |  allow-list       | RingProtocol         |
   | read_connected.py  |  every GATT write | RingDecode           |
   | ring_sync.py       |                   | RingIngest           |
   | parsers.py         |                   | RingStore (SQLite)   |
   | ingest.py          |                   | RingScores           |
   | store.py (SQLite)  |                   | RingHealth (Health)  |
   | scores.py          |                   | RingDiaryCore        |
   | body_drift.py      |                   | RingDiary (SwiftUI)  |
   | note_facts.py      |                   | RingWidget (Keychain)|
   | build_dashboard.py |                   +----------------------+
   | doctor.py          |                             |
   | backup_db.sh       |                             |
   +--------------------+                             |
            |                                         |
            v                                         v
     ring.db + backups/                     ring.db + chosen folder
     (ring-YYYY-MM-DD.db.gz,                (ring-phone-YYYY-MM-DD.db.gz,
      today.json in iCloud Drive)            roshi-ring-backups.json)
```

## Which side is the product

The iPhone app is the product and works without a Mac. The Python side is kept as the executable reference that the Swift is checked against (see "Cross-language golden parity" below) and as a frozen spare manual sync (`./vilya sync`). Mac-only extras (automatic morning sync, `RingSync.app`, the iCloud Drive copy of Mac backups, `dashboard.html`, the Mac morning note, `doctor.py`, CSV export, the phone-backup importer) are frozen and will be removed; `AGENTS.md` lists which file is which.

## Core design principles

1. **Raw replies first.** Both `ring_sync.py` (Python) and `RingIngestor` (Swift) write every raw Bluetooth reply into `raw_packets` before decoding it into `samples` and `sleep_sessions`. Running `--reparse` (or `RingHistory.reparse()`) rebuilds all derived rows offline whenever a decoder improves.
2. **Allow-listed writes only.** Every outgoing GATT write passes through `ring_guard.py` (Python) or `RingGuard` (Swift). Writes outside the allow-list (history and battery reads, the clock, the logging settings, live heart rate) are refused; on the Mac every packet, sent or refused, is logged to `logs/ring-tx.log`.
3. **Append-only during sync and import.** `store.py` and `RingDatabase` wrap syncs and imports in a no-delete guard (`withNoDeletes`) so raw replies and prior readings cannot be deleted accidentally.
4. **Zero network code in the iPhone app.** Automated tests verify that the iOS app contains no networking APIs. Data leaves the phone only through explicit, opt-in Apple OS boundaries: a user-chosen backups folder (such as iCloud Drive) or Apple Health.
5. **Single source of truth via golden files.** Python is the executable reference for packet decoding, database rules, history import, scores, body drift, dashboard day metrics, and plain morning-note wording. Swift modules mirror those rules and are checked against generated JSON fixtures on every CI run.

## Repository layout

| Path | Role |
|---|---|
| `mac/read_connected.py`, `mac/ring_pin.py`, `mac/ring_guard.py`, `mac/ring_sync.py` | macOS BLE discovery, pinning, write guard, and sync loop |
| `mac/parsers.py`, `mac/ingest.py`, `mac/store.py` | Packet decoders, raw-packet replay, and SQLite schema/queries |
| `mac/scores.py`, `mac/body_drift.py`, `mac/battery_stats.py`, `mac/note_facts.py` | Sleep / Readiness / Activity scores, multi-night drift nudge, battery stats, plain note facts |
| `mac/build_dashboard.py`, `mac/dashboard_template.html`, `vendor/` | Offline single-file HTML dashboard generator + bundled Chart.js |
| `scripts/backup_db.sh`, `mac/export_csv.py`, `mac/doctor.py`, `mac/morning_note.py` | Verified gzipped backups, CSV exports, read-only setup check, optional morning note |
| `ios/RingKit/` | Cross-platform Swift package (builds and tests on both Linux CI and macOS/iOS): `RingTime`, `RingProtocol`, `RingGuard`, `RingDecode`, `RingStore`, `RingIngest`, `RingScores`, `RingSync`, `RingHealth` |
| `ios/RingDiaryCore/` | Pure Swift core for the iPhone app: `today.json` decoding, wording rules, backup state, tags, weekly review, widget snapshot |
| `ios/RingDiary/` | SwiftUI iPhone app (`RingDiary`) and home-screen widget extension (`RingWidget`) |
| `tools/make_*_golden.py` | Generators and `--check` verifiers for cross-language golden fixtures |
| `tests/` | Python unit, property (Hypothesis), dashboard JS (Node), doc-rule, and iOS project-rule tests |

## Cross-language golden parity

Generator scripts under `tools/` keep Python and Swift aligned without duplicating test logic by hand. The main ones:

| Generator | Verifies parity for |
|---|---|
| `tools/make_protocol_golden.py` | Outgoing BLE command bytes and packet checksums |
| `tools/make_guard_golden.py` | Write allow-list decisions (`ring_guard.py` <-> `RingGuard`) |
| `tools/make_decode_golden.py` | UART and V2 BigData packet decoding (`parsers.py` <-> `RingDecode`) |
| `tools/make_store_golden.py` | SQLite schema and upsert/dedup semantics (`store.py` <-> `RingStore`) |
| `tools/make_import_golden.py` | Add-only history import and conflict counting (`HistoryImport`) |
| `tools/make_scores_golden.py` | Daily Sleep / Readiness / Activity scores (`scores.py` <-> `RingScores`) |
| `tools/make_drift_golden.py` | Multi-night body-drift early-warning nudge (`body_drift.py` <-> `RingScores`) |
| `tools/make_promise_golden.py` | Separate regression comparison for 40 synthetic months and 6 short histories. The [iPhone promises](PROMISES.md) have independent expected answers. |
| `tools/make_note_wording_golden.py` | Plain morning-note sentences (`note_facts.py` <-> `NoteWording`) |
| `tools/make_dashboard_golden.py` | Dashboard day metrics, trends, and battery overview |
| `tools/make_e2e_golden.py` | End-to-end raw packet ingest -> SQLite -> scores replay |
| `tools/make_today_fixture.py` | `today.json` payload contract between Mac and iPhone |

Run every parity check locally with:

```sh
for s in tools/make_*_golden.py; do .venv/bin/python "$s" --check; done
swift test --package-path ios/RingKit
swift test --package-path ios/RingDiaryCore
.venv/bin/python -m pytest -q
```

## Database and backup storage

- `ring.db` uses `WITHOUT ROWID` on `samples(kind, ts)` (removing redundant primary-key index storage) and stores `raw_packets.hex` as compact binary `BLOB`s while staying backward-compatible with legacy hex-text rows.
- Backups are never plain file copies: the Mac uses `sqlite3 ... "VACUUM INTO ..."`, checks `PRAGMA integrity_check`, compresses deterministically with `gzip -n`, verifies with `gzip -t`, and skips writing when unchanged. The iPhone uses `sqlite3_backup_init`, checks integrity and ring tables, streams gzip via `zlib`, verifies the decompressed SHA-256, and writes atomically through a temporary name.
