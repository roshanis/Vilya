<div align="center">

# Vilya

**Local-first iPhone app for smart rings, with a Python reference toolkit.**
No Ads. No account. No cloud server. No subscription. Raw Bluetooth replies stored before decoding in SQLite.

[![Tests](https://github.com/roshanis/Vilya/actions/workflows/ci.yml/badge.svg)](https://github.com/roshanis/Vilya/actions/workflows/ci.yml)
![iOS · Swift 6](https://img.shields.io/badge/iOS-Swift%206%20%2F%20SwiftUI-0A84FF?logo=swift&logoColor=white)
![macOS · Python 3.11–3.12](https://img.shields.io/badge/macOS-Python%203.11--3.12-3776AB?logo=python&logoColor=white)
![Storage · SQLite](https://img.shields.io/badge/storage-SQLite%20(local--first)-003B57?logo=sqlite&logoColor=white)
[![License · MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

[Quick Start](#quick-start-no-ring-required) · [What's Included](#whats-included) · [Architecture](#architecture) · [Supported Rings](#supported-rings) · [Documentation](#documentation) · [Privacy](#privacy)

</div>

---

![Vilya offline dashboard built from synthetic demo data](docs/img/dashboard-demo.png)

<p align="center"><sub>Offline dashboard built from synthetic demo data (<code>./vilya demo</code>). No readings from a real person.</sub></p>

## Guiding principle

**Vilya compares each person with their own history.** That applies to resting heart rate, HRV, skin temperature, and sleep patterns. A number is read against your own usual, never against an average of other people.

| Signal | How it compares today ([docs/SCORES.md](docs/SCORES.md)) |
|---|---|
| **Resting heart rate & HRV** | Your last 7 nights against your own usual range built from the 28 nights before them (using median-of-lowest-3 overnight HR to ignore loose-fit dropouts). |
| **Skin temperature** | Last night against your own 14-day average, using your own 28-night variability (between 0.15 °C and 0.50 °C, excluding outlier nights) once 14 nights exist. |
| **Sleep patterns** | Sleep timing in the Sleep score compares against your own 28-night circular midpoint once 14 steady nights exist. Sleep need, sleep debt, regularity, weekly summary, daily tags, personal experiments, and early-warning body drift all compare your nights against your other nights. |
| **Still migrating** | The Sleep score still uses fixed targets for duration (7 to 9 hours asleep) and stage shares (deep and REM), and Activity uses 10,000 steps; moving them to your own history is on the roadmap. |

*Naming note:* **Vilya** is this repository; **Roshi Ring** is the app and companion name (the Xcode project folders still say `RingDiary`).

---

## Quick start (no ring required)

Demo mode needs no ring and no Bluetooth. It generates synthetic data into `demo.db` and builds an offline `demo-dashboard.html`.

Requires `git` and Python 3.11 or 3.12 (macOS Xcode Command Line Tools provide `git`; install Python via `brew install python@3.12` or python.org).

```sh
git clone https://github.com/roshanis/Vilya.git
cd Vilya
python3.12 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
./vilya demo
open demo-dashboard.html
```

Name the virtual environment `.venv` as above (the sync scripts call `.venv/bin/python` directly). Run the test suite with:

```sh
pip install -r requirements-dev.txt
python -m pytest
```

Tests that execute the dashboard's bundled JavaScript require `node` on `PATH` and are skipped otherwise.

---

## The iPhone app is the product

The iPhone app does everything on its own: sync, scores, backups, the report for your doctor. The Python in `mac/` is kept as the **reference copy**: on every pull request the same made-up data runs through the Python and the phone's Swift, and both must give the same answers. A **manual Mac sync** (`./vilya pin`, `./vilya sync`) stays as a frozen spare that can read the ring's last week if the phone app ever cannot. No new Mac-only features are being added. The automatic morning sync, the iCloud Drive copy of Mac backups, the `dashboard.html` page and the Mac morning note are frozen and will be removed later; `AGENTS.md` has the full list. Building the iPhone app still needs Xcode on a Mac.

## What's included

Vilya ships two first-class clients backed by identical SQLite schemas and cross-language golden tests checking identical sentences and matching scores between Python and Swift (within a small floating-point tolerance for log-scale HRV). All readings are consumer-ring estimates for general wellness; see [docs/ACCURACY.md](docs/ACCURACY.md).

| Area | Native iPhone App (`ios/RingDiary`) | macOS Toolkit (`./vilya`) |
|---|---|---|
| **Bluetooth sync** | Direct CoreBluetooth via `RingKit` with live sync stages, pinned ring verification, configurable HR interval (`5/10/15/30 min`) and sensor toggles | CoreBluetooth sync via `mac/ring_client.py` with pinned ring (`ring-pin.local.json`), history pulled before clock sync, optional `launchd` morning auto-sync |
| **Write safety** | `RingGuard` allow-lists every outgoing GATT packet and blocks destructive opcodes (`0x08` power-off, `0xFF` reset, settings delete) | `mac/ring_guard.py` enforces the same allow-list and logs every TX packet to `logs/ring-tx.log` |
| **Raw-first storage** | Every raw BLE reply saved in SQLite before decoding; `RingHistory.reparse()` rebuilds decoded rows offline | `raw_packets` stored first; `mac/ring_sync.py --reparse` replays history offline without Bluetooth |
| **Scores & insights** | Today (Readiness as one large number with "Compared with you: 5 above your usual", from your own last 28 days; Sleep and Activity in a row below it; "Why this score?" shows Readiness as points per part), Trends (7d / 30d), Interactive Daily Timeline, Score Revision History, Weekly Review, Daily Tags (with undo), Personal Experiments, Morning Check-in, Data Coverage Calendar, Weekend Sleep & Step Pace comparisons, Early-Warning Drift, optional on-device Apple Intelligence morning note (iOS 26+, off by default, nothing leaves the phone) | Offline `dashboard.html` (30-day scores, trends, intraday charts, battery drain & Mac link hours, bundled Chart.js) + plain or opt-in AI morning note + `tools/replay_scores.py` multi-year simulator |
| **Display & privacy** | Home Screen & Lock Screen widgets (`RingWidget`, reading a summary shared through Keychain), Privacy Mode redaction, Metric/Imperial units, Compact dashboard, Hide stress/calories, long-press score comparisons | Offline-only HTML page (zero external network calls), read-only `mac/doctor.py` setup check |
| **Backups & export** | Locked phone backups sealed with an AES-256-GCM key in iCloud Keychain, in-app restore screen, Mac backup import, report for your doctor (30, 60, or 90 days as PDF and FHIR R4, made on the phone and shared only via the share sheet), per-kind Apple Health export (Sleep / Steps) | Compacted (`VACUUM INTO`) & verified `.db.gz` daily backups (skips unchanged days), add-only phone backup importer (`./vilya import-phone`), CSV export |

---

## Architecture

```mermaid
flowchart LR
    Ring["Colmi Smart Ring (BLE)"] --> Guard["Write Allow-List\nRingGuard / ring_guard.py"]
    Guard --> Raw["SQLite raw_packets\n(append-only source of truth)"]
    Raw --> Decode["Decoders\nRingDecode / parsers.py\n(cross-language goldens)"]
    Decode --> Tables["SQLite Readings\nsamples · sleep · battery"]
    Tables --> Scores["Personal-Baseline Scoring\nRingScores / scores.py"]
    Scores --> iOS["iPhone App & Widget\n(SwiftUI + HealthKit)"]
    Scores --> Mac["Offline Mac Dashboard\n(dashboard.html + CSV)"]
    Tables --> Backups["Verified Backups\nEncrypted iOS / Gzipped Mac"]
```

Both the Swift packages (`ios/RingKit`, `ios/RingDiaryCore`) and the Python modules are checked continuously on Linux and macOS CI against shared synthetic golden vectors. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

---

## Repository layout

```text
vilya                 Unified macOS CLI (demo, pin, sync, dashboard, doctor, backup, export, note, import-phone, probe)
ios/                  Native iPhone app (RingDiary), Swift package (RingKit), core models (RingDiaryCore), and widget (RingWidget)
mac/                  macOS Python modules (BLE sync, decoders, SQLite store, scoring, dashboard builder, morning note, doctor)
scripts/              macOS shell scripts (ring_sync.sh, backup_db.sh, auto_sync.sh, launchd installers) and RingSync.app launcher
tools/                Golden-file generators, score replay simulator, BLE diagnostics, and screenshot helpers
tests/                Automated Python test suite and synthetic protocol vectors
docs/                 Architecture, protocol, scoring, iPhone, privacy, and accuracy documentation
vendor/               Locally bundled Chart.js for the offline Mac dashboard
```

## Use it with your ring

- **On iPhone:** Build and install `ios/RingDiary` with Xcode using a free or paid Apple ID; see [docs/IPHONE.md](docs/IPHONE.md) for the step-by-step guide (no Mac sync required).
- **On macOS:** Run `./vilya` to see all subcommands (`demo`, `pin`, `sync`, `dashboard`, `doctor`, `backup`, `export`, `import-phone`, `note`, `probe`).

<details>
<summary><strong>Full macOS setup, automatic morning sync, and CLI workflow</strong></summary>

1. **Install.** Clone the repo and create `.venv` as in [Quick start](#quick-start-no-ring-required).
2. **Free the ring.** The ring talks to one device at a time. Close any ring phone app, or turn off Bluetooth on the phone.
3. **Pin your ring once, by hand.** With the ring next to the Mac and not connected to a phone, run `.venv/bin/python mac/read_connected.py --pin` (or `./vilya pin`) and enter the last 4 characters of the ring's advertised name.
4. **First sync from Terminal.app.** Wear the ring near the Mac and run `./scripts/ring_sync.sh` (or `./vilya sync`). Allow Bluetooth when macOS prompts, then re-run if needed. A sync:
   - finds the pinned ring (advertising, or an existing macOS link);
   - reads battery and checks logging settings against `PROFILE` in `mac/ring_sync.py` (heart rate every 30 min; SpO2, stress, HRV, and temperature on), backing up previous settings to `settings-backup-<date>-<time>.json` before writing changes;
   - pulls up to 7 days of history (steps, HR, HRV, stress, SpO2, sleep, temperature) and stores raw replies first in `ring.db`;
   - sets the ring's clock to local wall time *after* pulling history (so stepping the clock backward after travel never discards unsynced activity);
   - writes a verified `.db.gz` backup, rebuilds `dashboard.html`, and opens it.

   To restore previous ring settings: `.venv/bin/python mac/read_connected.py --restore settings-backup-<date>-<time>.json` (update `PROFILE` in `mac/ring_sync.py` as well if you want them kept on future syncs).
5. **Sync at least once a week.** The ring stores roughly 7 days of history (today only for stress).
6. **Automatic morning sync (optional).** Run `./scripts/autosync_install.sh` to build `RingSync.app` (requires `clang` from Xcode Command Line Tools) and install `launchd` jobs for 08:00 (retries at 09:00 and 10:30, plus login; skipped once a sync succeeds after 05:00) plus a 5-minute macOS HID link logger (`./scripts/linklog_install.sh` installs only the link logger). Uninstall both jobs and `RingSync.app` with `./scripts/autosync_uninstall.sh` (`~/Library/Application Support/colmi-ring/` is kept as data).
7. **Setup check & exports.** Run `./vilya doctor` (read-only health check safe to paste in bug reports: no readings, ring names, or paths) and `./vilya export` (writes CSVs to `exports/<date>/`).
8. **Import phone backups onto your Mac (optional).** Run `./vilya import-phone <file-or-folder>` (`--dry-run` to preview). Imports are strictly add-only: existing Mac rows are never overwritten or deleted, and files are deduplicated by SHA-256. Locked phone backups can only be opened on the iPhone.
9. **AI morning note (optional, off by default).** Plain-rule notes run locally with zero external calls. To let the local Claude CLI word the same fixed non-numeric phrases on macOS after automatic sync is working, run `.venv/bin/python mac/morning_note.py --enable` outside 07:55–10:35 (or `--enable-plain` for local notifications only; `--disable` to turn off). See [docs/PRIVACY.md](docs/PRIVACY.md#the-morning-note-off-unless-you-switch-it-on).

</details>

<details>
<summary><strong>Where local files live (all git-ignored)</strong></summary>

| What | Where |
|---|---|
| SQLite database | `ring.db` |
| Daily backups (never pruned by Mac scripts) | `backups/daily/ring-<date>.db.gz` (decompress with `gunzip -k`) |
| iCloud Drive backup copy (when iCloud Drive exists) | `Colmi Ring Backups` in iCloud Drive |
| Offline Mac dashboard | `dashboard.html` |
| Sync & TX guard logs | `logs/`, `sync-*.txt` |
| CSV exports | `exports/<date>/` |
| Morning notes & sent-payload audit | `ring.db` (`morning_notes` table) |
| Local switches & ring pin | `morning-note.local.json`, `ring-pin.local.json`, `ringsync.cdhash` |

</details>

<details>
<summary><strong>Known rough edges</strong></summary>

- **Mac logging profile:** Configured via the `PROFILE` dictionary at the top of `mac/ring_sync.py` (no Mac GUI settings screen; invalid values are skipped safely).
- **Platform assumptions:** Mac shell scripts assume `zsh`, `.venv`, and macOS `sqlite3`.
- **Ring pinning:** Automatic and manual sync connect only to the pinned ring (`ring-pin.local.json`); developer tools under `tools/` still match by name.
- **Moving the project folder:** `RingSync.app` and `launchd` plists embed the folder path; after moving, run `./scripts/autosync_install.sh --rebuild-app` (macOS will ask for Bluetooth permission again).
- **Installed before the programs moved:** If you installed the automatic morning sync before the programs moved into `mac/` and `scripts/`, its helper app still points at the old place of `auto_sync.sh` and the morning sync does nothing. Run `./scripts/autosync_install.sh --rebuild-app` once and allow Bluetooth for "Ring Sync" again. The installer run without `--rebuild-app` stops and says so instead of keeping that app, and `./vilya doctor` shows it as a Problem on the Auto sync line. Your data (`ring.db`, `backups/`, `logs/`) stays where it is.
- **iCloud Drive copy:** `scripts/backup_db.sh` copies backups into iCloud Drive whenever the iCloud Drive folder exists. Set `RING_DISABLE_ICLOUD=1` in the environment to keep backups local-only without editing the script.
- **macOS HID pairing:** macOS occasionally bonds the ring as a HID device; `tools/unpair_ring.py` (dry run by default) removes that bond using an undocumented macOS interface.
- **Developer diagnostics:** `scripts/ring_check.sh` requires extra packages (`.venv/bin/pip install -r requirements.txt hidapi pyobjc-framework-Quartz`) and Input Monitoring permission.

</details>

---

## Supported rings

| Model | Hardware / Firmware | Status | Notes |
|---|---|---|---|
| **Colmi R09** | `RT09_V3.1` / `RT09_3.10.22` | Tested | Daily Mac and iPhone sync: sleep, HR, HRV, SpO2, skin temp, stress, steps, battery |
| **Colmi R02 / R06 / R10 / R12** | Colmi UART/V2 family | Untested | Same protocol family; not yet verified on physical hardware |
| **Rebranded Colmi/Yawell clones** | Colmi UART/V2 family | Untested | Hardware reports welcome (strip ring names, MAC/UUIDs, and personal readings before sharing) |

---

## Documentation

| Document | Contents |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Python + Swift module layout and cross-language golden parity tests |
| [docs/IPHONE.md](docs/IPHONE.md) | Building, installing, and using the native iPhone app and widget |
| [docs/SCORES.md](docs/SCORES.md) | Exact formulas for Sleep, Readiness, Activity, usual ranges, sleep debt, weekly review, daily tags, and check-ins |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | Colmi R09 BLE GATT services, UART/V2 framing, and command bytes |
| [docs/PRIVACY.md](docs/PRIVACY.md) | Data locations, iCloud / HealthKit / morning-note disclosures, and what to strip before sharing |
| [docs/ACCURACY.md](docs/ACCURACY.md) | Sensor limitations, firmware sleep-staging caveats, and non-medical scope |
| [docs/FIRMWARE_SPEC.md](docs/FIRMWARE_SPEC.md) | Open/ODM ring firmware specification and GATT blueprint |
| [docs/APP-DESIGN.md](docs/APP-DESIGN.md) | iOS visual system, accessibility, and card conventions |
| [docs/DECODER-NOTES.md](docs/DECODER-NOTES.md) & [docs/PARSER-INTERFACE.md](docs/PARSER-INTERFACE.md) | Edge-case decoder notes and parser contract |
| [docs/PROVENANCE.md](docs/PROVENANCE.md) | Protocol provenance and how the project was built |
| [SECURITY.md](SECURITY.md), [CONTRIBUTING.md](CONTRIBUTING.md) & [AGENTS.md](AGENTS.md) | Vulnerability reporting, guard boundaries, DCO sign-off, and three-agent cross-review rules |

---

## Privacy

Your ring data stays on your Mac and in the iPhone app. There is no account and no server. A report for your doctor leaves the phone only when you share it yourself, and Apple Intelligence morning-note wording runs on-device with nothing leaving the phone. Four explicit cloud/external exceptions:

1. **Mac iCloud copy:** `scripts/backup_db.sh` copies daily backups to your iCloud Drive folder when iCloud Drive is set up (set `RING_DISABLE_ICLOUD=1` to keep backups local-only; iCloud Desktop/Documents sync also uploads `ring.db` if the repo lives in those folders).
2. **Locked phone backups (opt-in):** Only if you choose a backups folder in the iPhone app, it writes encrypted copies sealed with a key in your iCloud Keychain.
3. **Apple Health (opt-in):** Only if you switch on Sleep and/or Steps export in the Ring tab, those readings are written to Apple Health on your iPhone.
4. **Mac AI morning note (opt-in, off by default):** Only if switched on, fixed non-numeric phrases (never raw measurements) are sent to Claude; the dashboard displays the exact prompt sent.

Note that stock Colmi ring firmware has no BLE pairing security, so anyone within Bluetooth range can read history stored on an unconnected ring. Full details in [docs/PRIVACY.md](docs/PRIVACY.md).

## Accuracy and limits

This is not a medical device; it is a personal wellness project. Sleep stages come from the ring's firmware and are not validated against polysomnography, and the ring's HRV and SpO2 values have not been checked against a clinical reference device. All scores are simple, documented estimates, not the algorithms of Oura or any other ring maker. See [docs/ACCURACY.md](docs/ACCURACY.md).

---

## Roadmap

### Shipped on `main`
- Native iPhone app (`RingDiary` + `RingKit` + `RingWidget`) with direct CoreBluetooth sync, configurable sensor logging, Apple Health per-kind switches, daily tags, personal experiments, morning check-in, interactive daily timeline, score revision history, weekly review, early-warning drift, privacy mode, metric/imperial units, report for your doctor (PDF and FHIR R4), and optional on-device Apple Intelligence morning note.
- Locked phone backups sealed with an AES-256-GCM key in iCloud Keychain, plus in-app restore.
- Unified `./vilya` CLI and add-only Mac importer for phone backups (`./vilya import-phone`).
- Compacted `ring.db` schema (`WITHOUT ROWID`) and verified `.db.gz` backups with unchanged-day skipping.
- Read-only `doctor.py` setup check and multi-year synthetic score replay tool (`tools/replay_scores.py`).

### Planned / in progress
- Personal baselines for Sleep score (timing, duration, stage comparisons) and Activity targets (replacing fixed defaults).
- Removing the frozen Mac-only extras (automatic morning sync, iCloud Drive copy of Mac backups, `dashboard.html`, Mac morning note) and renaming `mac/` to show it is the reference copy.
- Writing ring logging settings from the iPhone without a full sync, plus simple motion gestures.

---

## Credits & License

- [colmi_r02_client](https://github.com/tahnok/colmi_r02_client) by Wesley Ellis (MIT): connection layer used until 2026-12; `mac/ring_client.py` now sends the same packets directly.
- [Gadgetbridge](https://gadgetbridge.org/) (AGPL-3.0-or-later): Colmi/Yawell protocol reference (see [docs/PROVENANCE.md](docs/PROVENANCE.md)).
- Built with AI coding agents and tested on physical Colmi R09 hardware.

Released under the [MIT License](LICENSE). Third-party notices are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Colmi and other names are trademarks of their respective owners; this project is not affiliated with or endorsed by any of them.
