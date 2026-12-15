<div align="center">

# Vilya

**Local-first Apple-platform Swift suite for smart rings (iPhone collector + macOS companion + Swift CLI).**
No Ads. No account. No cloud server. No subscription. Raw Bluetooth replies stored before decoding in SQLite.

[![Tests](https://github.com/roshanis/Vilya/actions/workflows/ci.yml/badge.svg)](https://github.com/roshanis/Vilya/actions/workflows/ci.yml)
![iOS · Swift 6](https://img.shields.io/badge/iOS-Swift%206%20%2F%20SwiftUI-0A84FF?logo=swift&logoColor=white)
![macOS · SwiftUI](https://img.shields.io/badge/macOS-SwiftUI%20%2B%20CLI-000000?logo=apple&logoColor=white)
![Storage · SQLite](https://img.shields.io/badge/storage-SQLite%20(local--first)-003B57?logo=sqlite&logoColor=white)
[![License · MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

[Quick Start](#quick-start-no-ring-required) · [What's Included](#whats-included) · [Architecture](#architecture) · [Supported Rings](#supported-rings) · [Documentation](#documentation) · [Privacy](#privacy)

</div>

---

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

All core tests and the CLI run offline on deterministic synthetic data with Swift 6 (no ring, no Bluetooth, and no Python BLE stack required):

```sh
git clone https://github.com/roshanis/Vilya.git
cd Vilya

# Run core Swift tests (macOS and Linux)
swift test --package-path ios/RingKit
swift test --package-path ios/RingDiaryCore

# Try the native Swift CLI on synthetic 35-day data
swift run --package-path ios/RingKit vilya-cli demo --drift

# Build and test the native macOS SwiftUI menu-bar + dashboard app (macOS 14+)
swift test --package-path macos/VilyaMac
swift run --package-path macos/VilyaMac VilyaMac
```

Repository-level documentation, privacy, and Xcode project checks run via `pytest`:

```sh
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements-dev.txt
python -m pytest -q
```

---

## One Swift core, one Bluetooth collector

**The iPhone app is the single Bluetooth collector.** It talks to the ring directly over CoreBluetooth via `RingSync`, stores raw Bluetooth replies first in SQLite, computes all scores and insights on device, and writes opt-in encrypted backups.

**macOS shares the exact same Swift core (`RingKit` + `RingDiaryCore` + `RingReport`) without competing for the ring:**
- **`macos/VilyaMac`:** a lightweight native macOS 14+ SwiftUI menu-bar and dashboard app. Point it at your iPhone backups folder (e.g. in iCloud Drive) or a local `ring.db` copy for automatic live folder-watching reloads, native macOS Dark Mode, Daily Tags, Weekly Review, Swift Charts trends, and Doctor Report export — strictly read-only on backups with zero network and zero Bluetooth code.
- **`vilya-cli` (`ios/RingKit`):** a local Swift CLI for inspecting `summary` / `nights`, offline `reparse`, add-only `import`, verified SQLite `backup`, `report` export (PDF, FHIR R4, CSV, JSON), and synthetic `demo` data.

The legacy dual-stack Python reference copy, golden generators, JSON goldens, `PyMath.swift`, and the iPhone app's `"Your Mac"` / `today.json` switcher have been removed.

## What's included

All readings are consumer-ring estimates for general wellness; see [docs/ACCURACY.md](docs/ACCURACY.md).

| Area | iPhone app (`ios/RingDiary` + `RingWidget`) | macOS companion (`macos/VilyaMac`) & Swift CLI (`vilya-cli`) |
|---|---|---|
| **Bluetooth sync** | Single BLE collector via `RingSync` (`RingKit`) with live sync stages, pinned ring verification, history pulled before clock sync, and configurable HR interval (`5/10/15/30 min`) + sensor toggles | Read-only (zero Bluetooth contention): live folder watcher reloads whenever iPhone writes a new backup |
| **Write safety** | `RingGuard` allow-lists every outgoing GATT packet and blocks destructive opcodes (`0x08` power-off, `0xFF` reset, settings delete) | Never connects to the ring; read-only on ring databases and backup folders |
| **Raw-first storage** | Every raw BLE reply saved in SQLite before decoding; `RingHistory.reparse()` rebuilds decoded rows offline | Reads the exact same SQLite schema; `vilya-cli reparse` and `vilya-cli import` run the exact same `RingKit` code offline |
| **Scores & insights** | Today (Readiness as one large number with "Compared with you: 5 above your usual", from your own last 28 days; Sleep and Activity in a row below it; "Why this score?" shows Readiness as points per part; the cards below fold to one line until tapped; an optional "Check in before the score" asks how you feel first and covers the numbers until you answer or skip; a Plain or Ambient look, Ambient adding a faint tint and horizon that follow where Readiness stands next to your usual), Trends (7d / 30d), Interactive Daily Timeline, Score Revision History, Weekly Review, Daily Tags (with undo), Personal Experiments, Morning Check-in, Data Coverage Calendar, Weekend Sleep & Step Pace comparisons, Early-Warning Drift (with an optional notice, off by default, no numbers on the lock screen), optional on-device Apple Intelligence morning note (iOS 26+, off by default, nothing leaves the phone) | Shared `RingScores` + `RingDiaryCore` engine: macOS Menu Bar Extra, native Dark Mode, Today hero rings, morning note, early-warning nudge, 7d/30d Swift Charts trends, Weekly Review, and Daily Tags |
| **Display & privacy** | Home Screen & Lock Screen widgets (`RingWidget`, reading a summary shared through Keychain), Privacy Mode redaction (a switch under Ring tab > Display, no button on Today or Trends), App Store privacy manifests (no tracking, no collected data), size-capped file reads, Metric/Imperial units, Compact dashboard, Hide stress/calories, long-press score comparisons | Native macOS System / Light / Dark appearance; zero network code and zero Bluetooth code (enforced by tests) |
| **Backups & export** | Locked phone backups sealed with an AES-256-GCM key in iCloud Keychain, in-app restore screen, report for your doctor (30, 60, or 90 days as PDF and FHIR R4, made on the phone and shared only via the share sheet), plain daily data as JSON and CSV for a spreadsheet or AI tool you choose (no name or device details), per-kind Apple Health export (Sleep / Steps) | Verified `.db.gz` backup creation (`vilya-cli backup`), add-only import (`vilya-cli import`), and offline Doctor Report PDF + FHIR R4 + CSV + JSON export in both `VilyaMac` and `vilya-cli report` |

---

## Architecture

```mermaid
flowchart LR
    Ring["Colmi Smart Ring (BLE)"] --> Guard["RingGuard Allow-List\n(iPhone single collector)"]
    Guard --> Raw["SQLite raw_packets\n(append-only source of truth)"]
    Raw --> Decode["RingDecode\n(pure Swift decoders)"]
    Decode --> Tables["RingStore (SQLite)\nsamples · sleep · battery"]
    Tables --> Scores["RingScores + RingDiaryCore\n(personal baselines, tags, weekly review)"]
    Scores --> iOS["iPhone App & Widget\n(ios/RingDiary + HealthKit)"]
    Tables --> Backups["Verified Backups\n(iCloud Drive / local .db.gz)"]
    Backups --> Mac["macOS Menu-Bar & Dashboard\n(macos/VilyaMac, read-only)"]
    Backups --> CLI["Local Swift CLI\n(vilya-cli, offline)"]
```

`ios/RingKit` and `ios/RingDiaryCore` build and test natively on both Linux and macOS CI; `macos/VilyaMac` builds and tests natively on macOS 14+. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

---

## Repository layout

```text
ios/RingKit/          Shared cross-platform Swift core (RingTime, RingProtocol, RingGuard, RingDecode, RingStore, RingIngest, RingScores, RingSync, RingHealth, RingReport, VilyaCLICore, vilya-cli)
ios/RingDiaryCore/    Shared pure-Swift UI logic (wording, Daily Tags, Weekly Review, widget rules, backup state)
ios/RingDiary/        Native SwiftUI iPhone app (single BLE collector) and Home Screen widget (RingWidget)
macos/VilyaMac/       Native macOS 14+ SwiftUI menu-bar and dashboard companion app (read-only + live folder watch)
scripts/              Legacy macOS autosync uninstaller (autosync_uninstall.sh)
tools/                Free Apple ID local config helper (make_ios_local_config.py), Simulator screenshot runner, and Apple Intelligence note trial
tests/                Repo-level privacy, documentation, and Xcode project verification tests (pytest)
docs/                 Architecture, protocol, scoring, promises, iPhone, privacy, FAQ, and accuracy documentation
```

## Use it with your ring

- **On iPhone (single collector):** Build and install `ios/RingDiary` with Xcode using a free or paid Apple ID; see [docs/IPHONE.md](docs/IPHONE.md) for the step-by-step guide.
- **On macOS (read-only companion):** Open `macos/VilyaMac/Package.swift` in Xcode (or run `swift run --package-path macos/VilyaMac VilyaMac`) and choose your iPhone backups folder (or try built-in Demo mode).
- **From Terminal (`vilya-cli`):** Run `swift run --package-path ios/RingKit vilya-cli help` for `summary`, `nights`, `backup`, `reparse`, `import`, `report`, and `demo`.
- **Removing a legacy morning sync:** A Mac that installed the old launchd morning sync can still remove it with `./scripts/autosync_uninstall.sh` (data stays untouched).

---

## Supported rings

| Model | Hardware / Firmware | Status | Notes |
|---|---|---|---|
| **Colmi R09** | `RT09_V3.1` / `RT09_3.10.22` | Tested | Daily iPhone sync: sleep, HR, HRV, SpO2, skin temp, stress, steps, battery |
| **Colmi R02 / R06 / R10 / R12** | Colmi UART/V2 family | Untested | Same protocol family; not yet verified on physical hardware |
| **Rebranded Colmi/Yawell clones** | Colmi UART/V2 family | Untested | Hardware reports welcome (strip ring names, MAC/UUIDs, and personal readings before sharing) |

---

## Documentation

| Document | Contents |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Shared Apple-platform Swift architecture (`RingKit`, `RingDiaryCore`, `RingDiary`, `VilyaMac`, `vilya-cli`) |
| [docs/IPHONE.md](docs/IPHONE.md) | Building, installing, and using the native iPhone app and widget |
| [docs/FAQ.md](docs/FAQ.md) | Common questions: 10-year storage growth, backups, raw packets, privacy, and supported rings |
| [docs/SCORES.md](docs/SCORES.md) | Exact formulas for Sleep, Readiness, Activity, usual ranges, sleep debt, weekly review, daily tags, and check-ins |
| [docs/PROMISES.md](docs/PROMISES.md) | The 42 rules Vilya must always keep (scores, early-warning nudge, ring safety, your data, privacy, display, wording), the tests that check them, and the promises broken today |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | Colmi R09 BLE GATT services, UART/V2 framing, and command bytes |
| [docs/EXPORT.md](docs/EXPORT.md) | The plain daily data export (JSON and CSV, version 1): fields, units and limits |
| [docs/PRIVACY.md](docs/PRIVACY.md) | Data locations, iCloud / HealthKit / morning-note disclosures, and what to strip before sharing |
| [docs/ACCURACY.md](docs/ACCURACY.md) | Sensor limitations, firmware sleep-staging caveats, and non-medical scope |
| [docs/FIRMWARE_SPEC.md](docs/FIRMWARE_SPEC.md) | Open/ODM ring firmware specification and GATT blueprint |
| [docs/APP-DESIGN.md](docs/APP-DESIGN.md) | iOS visual system, accessibility, and card conventions |
| [docs/DECODER-NOTES.md](docs/DECODER-NOTES.md) & [docs/PARSER-INTERFACE.md](docs/PARSER-INTERFACE.md) | Edge-case decoder notes and parser contract |
| [docs/PROVENANCE.md](docs/PROVENANCE.md) | Protocol provenance and how the project was built |
| [docs/BUILD-FAQ.md](docs/BUILD-FAQ.md) | Short questions and answers about the app, how it was built with coding agents, the principles, and what went wrong |
| [SECURITY.md](SECURITY.md), [CONTRIBUTING.md](CONTRIBUTING.md) & [AGENTS.md](AGENTS.md) | Vulnerability reporting, guard boundaries, DCO sign-off, and three-agent cross-review rules |

---

## Privacy

Your ring data stays in the iPhone app (and on your Mac if you open an iPhone backup in `VilyaMac` or `vilya-cli`). There is no account and no server. Neither the iPhone app nor `VilyaMac` contains network code. A report for your doctor leaves the phone only when you share it yourself, and Apple Intelligence morning-note wording runs on-device with nothing leaving the phone. Two explicit exceptions, both off until you turn them on:

1. **Locked phone backups (opt-in):** Only if you choose a backups folder in the iPhone app, it writes encrypted copies sealed with a key in your iCloud Keychain.
2. **Apple Health (opt-in):** Only if you switch on Sleep and/or Steps export in the Ring tab, those readings are written to Apple Health on your iPhone.

Note that stock Colmi ring firmware has no BLE pairing security, so anyone within Bluetooth range can read history stored on an unconnected ring. Full details in [docs/PRIVACY.md](docs/PRIVACY.md).

## Accuracy and limits

This is not a medical device; it is a personal wellness project. Sleep stages come from the ring's firmware and are not validated against polysomnography, and the ring's HRV and SpO2 values have not been checked against a clinical reference device. All scores are simple, documented estimates, not the algorithms of Oura or any other ring maker. See [docs/ACCURACY.md](docs/ACCURACY.md).

---

## Roadmap

Current release: **0.2.0** (tag `v0.2.0`, 2026-12-14). What each release holds is in [CHANGELOG.md](CHANGELOG.md).

### Shipped on `main`
- Native iPhone app (`RingDiary` + `RingKit` + `RingWidget`) as the single Bluetooth collector, with configurable sensor logging, Apple Health per-kind switches, daily tags, personal experiments, morning check-in, interactive daily timeline, score revision history, weekly review, early-warning drift, privacy mode, metric/imperial units, report for your doctor (PDF and FHIR R4), and optional on-device Apple Intelligence morning note.
- Shared Apple-platform Swift core powering both the iPhone app, the native macOS 14+ SwiftUI menu-bar/dashboard companion (`macos/VilyaMac` with Dark Mode, live backup-folder watching, Daily Tags, Weekly Review, and Doctor Report export), and the local Swift CLI (`vilya-cli`).
- Locked phone backups sealed with an AES-256-GCM key in iCloud Keychain, plus in-app restore.
- Compacted `ring.db` schema (`WITHOUT ROWID`) and verified `.db.gz` backups with unchanged-day skipping.
- Safer phone file handling: temporary database copies cleaned up, size-capped reads, imports that refuse anything but real tables, and App Store privacy manifests.
- Nights with sleep-stage codes the app can't read yet are shown as such, never as sleep or awake.

### Planned / in progress
- Personal baselines for Sleep score (duration and stage shares; timing already compares against your own 28-night midpoint) and Activity targets (replacing fixed defaults).
- Writing ring logging settings from the iPhone without a full sync, plus simple motion gestures.

---

## Credits & License

- [colmi_r02_client](https://github.com/tahnok/colmi_r02_client) by Wesley Ellis (MIT): historical connection reference during initial exploration.
- [Gadgetbridge](https://gadgetbridge.org/) (AGPL-3.0-or-later): Colmi/Yawell protocol reference (see [docs/PROVENANCE.md](docs/PROVENANCE.md)).
- Built with AI coding agents and tested on physical Colmi R09 hardware.

Released under the [MIT License](LICENSE). Third-party notices are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Colmi and other names are trademarks of their respective owners; this project is not affiliated with or endorsed by any of them.
