# Roshi Ring (Vilya)

[![tests](https://github.com/roshanis/Vilya/actions/workflows/ci.yml/badge.svg)](https://github.com/roshanis/Vilya/actions/workflows/ci.yml)

Local-first macOS toolkit and native iPhone app for smart rings: No Ads, no account, no cloud server, raw BLE replies stored before decoding in SQLite, daily Sleep / Readiness / Activity scores, Apple Health export, and verified backups.

## Guiding principle

**Vilya compares each person with their own history.** That applies to resting heart rate, HRV, skin temperature and sleep patterns. A number is read against your own usual, never against an average of other people.

How that works today ([docs/SCORES.md](docs/SCORES.md)):

- **Resting heart rate and HRV:** your last 7 nights against your own usual range, built from the 28 nights before them.
- **Skin temperature:** last night against your own 14-day average, using your own 28-night variability (between 0.15 °C and 0.50 °C, excluding outlier nights) once 14 nights exist.
- **Sleep patterns:** sleep timing in the Sleep score compares against your own 28-night circular midpoint once 14 steady nights exist; sleep need, sleep debt and regularity come from your own nights of the last weeks; the weekly summary, daily tags, experiments and the early-warning nudge all compare your nights with your other nights.
- **Not there yet:** the Sleep score still uses fixed targets for duration (7 to 9 hours asleep) and stage shares (deep and REM), and Activity uses 10,000 steps. Moving these to your own history is on the roadmap.

*Naming note:* **Vilya** is this repository; **Roshi Ring** is the app and companion name (the Xcode project folders still say `RingDiary`).

![Dashboard built from synthetic demo data](docs/img/dashboard-demo.png)

The screenshot shows synthetic demo data, not readings from a real person.

## Try it without a ring

Demo mode needs no ring and no Bluetooth. It writes made-up data to `demo.db` and builds `demo-dashboard.html` from it.

You need git and Python 3.11 or 3.12. If Terminal says `git` is missing, macOS offers to install the Command Line Tools: accept. Install Python 3.12 from python.org (macOS installer) or with Homebrew (`brew install python@3.12`).

```sh
git clone https://github.com/roshanis/vilya.git
cd vilya
python3.12 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
./vilya demo
open demo-dashboard.html
```

Python 3.11, 3.12 and 3.13 work (with 3.11, write `python3.11` instead of `python3.12`). Name the virtual environment `.venv` as above: the sync scripts call `.venv/bin/python` directly. To run the tests: `pip install -r requirements-dev.txt`, then `python -m pytest`. The tests that run the dashboard page's own script need `node` on the PATH and are skipped without it.

## What it does today

- **Native iPhone app (`ios/RingDiary`) & home-screen widget (`RingWidget`)**: syncs directly with the ring over CoreBluetooth via `RingKit` (Swift), computes the exact same scores as the Mac (checked by cross-language golden tests, see docs/ARCHITECTURE.md), displays Today / Trends / Weekly Review / Daily Tags / Early-Warning Nudge / Setup Check, optionally writes sleep and 15-minute steps to Apple Health, imports Mac backups, saves locked phone backups to a chosen folder and restores from one, makes a report for your doctor (a readable PDF and a FHIR R4 file of the last 30, 60 or 90 days, made on the phone and shared only when you share it), and can word the morning note with Apple's on-device model (off by default, nothing leaves the phone). See [docs/IPHONE.md](docs/IPHONE.md).
- **Reads up to 7 days of history** from the ring over Bluetooth: steps, calories and distance, heart rate, HRV, SpO2, sleep stages and skin temperature, plus today's stress values. These are the ring's own estimates from a consumer device, for general wellness; see [Accuracy and limits](docs/ACCURACY.md).
- **Raw-first storage**: stores every reply from the ring unchanged before decoding it. `python mac/ring_sync.py --reparse` (or `./vilya sync --reparse`, and `RingHistory.reparse()` on iPhone) rebuilds all decoded data from those stored replies, with no Bluetooth.
- **Clock & settings management**: sets the ring's clock to local time on Mac sync, and puts the ring's logging settings back to the profile in `mac/ring_sync.py` if they have changed (saving previous settings to a file first).
- **Write allow-list (`mac/ring_guard.py` / `RingGuard`)**: passes every packet written to the ring with a GATT write through an allow-list and logs it. [SECURITY.md](SECURITY.md) says what the guard does not check.
- **Daily wellness scores & early-warning nudge**: computes Sleep, Readiness and Activity scores (0 to 100) with plain-language explanations, plus a multi-night body-drift nudge when resting readings shift away from your usual.
- **Offline Mac dashboard (`dashboard.html`)**: 30-day scores, trends, selected day's charts, morning note, and ring battery history, with Chart.js bundled locally in `vendor/`.
- **Verified, compacted backups**: checks `ring.db`, compacts via `VACUUM INTO`, checks the copy, compresses with gzip (`.db.gz`), checks the archive, and skips writing when nothing changed.
- **Automatic morning sync & setup check (`mac/doctor.py`)**: optional macOS launchd morning sync with retries and low-battery notifications, plus a read-only `./vilya doctor` check whose output contains no readings, ring names, or paths.
- **Plain & optional AI morning note**: short morning summary worked out by fixed rules on your Mac (compares nothing with your usual before 7 nights and settles after 14). Optionally, and only if you switch it on, Claude words the same fixed facts each morning; see step 10.
- **CSV export**: exports readings, sleep, battery history and daily scores to CSV files.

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

These steps are for macOS. They come from the scripts in this repository (you can also use `./vilya <command>` as a shorthand for the common steps).

1. **Install.** Clone and set up `.venv` as in the demo section above. The scripts use zsh and the `sqlite3` tool, which come with every Mac. A script started with `sh` or `bash` restarts itself with zsh, and when `.venv` or `sqlite3` is missing it says what to run instead of stopping with a shell error.
2. **Free the ring.** The ring talks to one device at a time. Close the ring's phone app, or turn off Bluetooth on the phone.
3. **Pin your ring, once, by hand.** With the ring next to the Mac and not connected to a phone, run `./vilya pin` (or `.venv/bin/python mac/read_connected.py --pin`) in Terminal and type the last 4 characters of the ring's name. From then on the sync, `scripts/ring_check.sh` and the hand-run tools in `tools/` (`probe.py`, `diag.py`, `unpair_ring.py`) connect only to that ring. Without a pin they connect to none. `probe.py --name` / `--address` and `diag.py <name>` choose another ring for one run only.
4. **First sync, from Terminal.app.** Wear the ring near the Mac and run `./vilya sync` (or `./scripts/ring_sync.sh`). The first time, macOS asks whether Terminal may use Bluetooth. Allow it, then run the script again if it gave up. The script:
   - finds the ring (a ring that is advertising, or a link macOS already holds);
   - reads the battery level;
   - checks the ring's logging settings. If they differ from the Mac's settings (see **Mac settings** below; unless you change them: heart rate every 30 minutes, SpO2, stress, HRV and temperature on), it saves the old settings to `settings-backup-<date>-<time>.json` and writes the new ones;
   - reads the history and stores it in `ring.db`;
   - only then sets the ring's clock to local time (see the clock note below);
   - makes a backup, builds `dashboard.html` and opens it;
   - saves what it printed to `sync-<date>-<time>.txt`.

   To put back the settings the ring had before: `.venv/bin/python mac/read_connected.py --restore settings-backup-<date>-<time>.json`. The next sync sets them back to the Mac's settings, so to keep the old settings, change those to match with `./vilya settings` as well.
5. **Sync at least once a week.** The ring keeps about 7 days of history. The sync reads stress for the current day only, so stress history has gaps on days without a sync.
6. **Automatic morning sync (optional).** Run `./scripts/autosync_install.sh`. It builds a small helper app, `RingSync.app`, in the project folder (this needs `clang`, from the Xcode Command Line Tools) and registers it with launchd. It runs at 08:00, retries at 09:00 and 10:30, and runs at login. A run is skipped if a sync already succeeded after 05:00 that day. The first time, macOS asks once whether "Ring Sync" may use Bluetooth. The installer also adds a small job that records every 5 minutes whether macOS holds a Bluetooth link to the ring; the dashboard shows this as hours linked per day. `./scripts/linklog_install.sh` installs only that small job. Without a pin, each run only writes "no ring pinned on this Mac, so not syncing. To pin the ring, run this by hand in Terminal: .venv/bin/python mac/read_connected.py --pin" in `logs/auto-sync.log` and syncs nothing.
7. **Remove the automatic sync.** Run `./scripts/autosync_uninstall.sh`. It removes both launchd jobs and `RingSync.app`. Your data stays, and so does the folder `~/Library/Application Support/colmi-ring/` (the link log and a copy of `link_log.sh`); delete that folder by hand to remove them.
8. **Export.** `./vilya export` (or `.venv/bin/python mac/export_csv.py`) writes one CSV file per data type, plus sleep, battery and daily scores, to `exports/<date>/`.
9. **Setup check.** `./vilya doctor` (or `.venv/bin/python mac/doctor.py`) prints one line per check (database, last sync, ring link, backups, iCloud copy, phone summary, auto sync), each OK, CHECK or PROBLEM. It only reads, never talks to the ring, and prints no readings, ring names or paths, so you can paste it into a bug report.
10. **Bring the phone's history to the Mac (optional).** Copy a phone backup (`ring-phone-<date>.db.gz` or `.db`) to the Mac, then run `./vilya import-phone <file or folder>` (add `--dry-run` to only count). It only adds what `ring.db` lacks: a reading or night the Mac already has is kept as it is, nothing is replaced or deleted, the backup is never changed, and the same file is never imported twice. A locked backup (`.locked`) can only be opened on the iPhone. `./vilya` with no arguments lists its other commands (demo, pin, sync, dashboard, doctor, backup, export, note, probe), which run the same scripts as above.
11. **AI morning note (optional, off by default).** The plain morning note needs nothing. To let Claude word it, the Claude command-line tool must be installed and signed in on this Mac, and the automatic sync (step 6) must have worked once with the current version of this project. Then run, in the project folder: `./vilya note --enable` (or `.venv/bin/python mac/morning_note.py --enable`). It sends one made-up test summary from Terminal and one from inside Ring Sync, and switches the AI note on only if Claude answers from Ring Sync. Run it outside 07:55 to 10:35. For a notification with the plain note and nothing sent anywhere, use `--enable-plain` instead. Switch off with `./vilya note --disable`. What is sent, and what is not: [docs/PRIVACY.md](docs/PRIVACY.md#the-morning-note-off-unless-you-switch-it-on).

Where things live (all inside the project folder unless noted, and all ignored by git):

| What | Where |
|---|---|
| Database | `ring.db` |
| Daily backups (never deleted by the scripts) | `backups/daily/ring-<date>.db.gz` (older ones `ring-<date>.db`); a day with no change since the last copy gets no new file. To open one: `gunzip -k ring-<date>.db.gz` |
| Copy of the daily backup, if iCloud Drive exists and the iCloud copy is on | `Colmi Ring Backups` folder in iCloud Drive |
| The Mac's settings (`./vilya settings`) | `settings.local.json` |
| Dashboard | `dashboard.html` |
| Logs | `logs/`, `sync-*.txt` |
| CSV exports | `exports/<date>/` |
| Morning notes, and what was sent to Claude | `ring.db` (table `morning_notes`) |
| Morning note switch | `morning-note.local.json` |
| Which ring this Mac may sync | `ring-pin.local.json` |
| The time zone the ring's clock was last set in | `.ring-clock.local.json` |
| Code hash of `RingSync.app`, written by `scripts/autosync_install.sh` and used by a test | `ringsync.cdhash` |

### Mac settings

`./vilya settings` shows the Mac's settings and changes them, one at a time. They are kept in `settings.local.json` in the project folder; with no file, the defaults below are used.

| Setting | Values | Default | What it does |
|---|---|---|---|
| `heart-rate` | `5`, `10`, ... `60` (minutes), `on`, `off` | on, every 30 minutes | How often the ring measures heart rate by itself |
| `spo2`, `stress`, `hrv`, `temperature` | `on`, `off` | on | Whether the ring measures these by itself |
| `icloud` | `on`, `off` | on | Whether the backups and `today.json` are also copied into iCloud Drive. Off keeps them on this Mac only |

For example `./vilya settings heart-rate 15`, `./vilya settings spo2 off` or `./vilya settings icloud off`; `./vilya settings reset` goes back to the defaults, except that it never turns the iCloud copy on: if it was off, or the old file can't be read, it stays off until you run `./vilya settings icloud on`. A wrong value (say `heart-rate 7`) changes nothing and lists the values that work. `RING_DISABLE_ICLOUD=1` in the environment also keeps one backup run off iCloud. The ring gets the logging settings at the next Mac sync. These are the Mac's settings only: the iPhone app has its own, on its Ring tab, and whichever syncs last sets the ring. If `settings.local.json` cannot be used (for example after a mistake while editing it by hand, or when it is a link to another file or other users of the Mac can change it), the sync says why, leaves the ring's settings as they are and still reads the history, and the backup skips the iCloud copy for that run (the local copy is still made); `./vilya doctor` then shows the iCloud copy as CHECK.

### Known rough edges

- Moving the project folder: the helper app `RingSync.app` moves with it and finds `scripts/auto_sync.sh` next to itself, but the launchd job still names the app's old place. After a move, run `./scripts/autosync_install.sh` once in the new place (without `--rebuild-app`): it rewrites the launchd jobs and keeps the app, so macOS should not ask about Bluetooth again. Whether macOS keeps the Bluetooth permission for a moved app has not been tried on a Mac yet. `./vilya doctor` says when the morning sync is set up for another folder.
- If you installed the automatic morning sync before the programs moved into `mac/` and `scripts/`, its helper app holds the full path of the old `auto_sync.sh` and the morning sync does nothing. Run `./scripts/autosync_install.sh --rebuild-app` once and allow Bluetooth for "Ring Sync" again. The installer run without `--rebuild-app` stops and says so instead of keeping that app, and `./vilya doctor` shows it as a Problem on the Auto sync line. This is the last rebuild a move needs. Your data (`ring.db`, `backups/`, `logs/`) stays where it is.
- macOS can pair with the ring as if it were a mouse and then keep it connected. What triggers this is not established, so it cannot be ruled out. Reading the ring's Bluetooth "Human Interface Device" service may be one cause, so `tools/probe.py` no longer reads that service unless you add `--all`. `./vilya doctor` and the dashboard show whether macOS holds the ring. `tools/unpair_ring.py` removes that pairing (dry run by default; only the pinned ring). It uses an undocumented macOS interface, which Apple can change or remove; when it is missing, the tool prints the steps with Homebrew's `blueutil` instead.
- The ring's clock is set to local time. Moving it backwards, after travelling west or when daylight saving ends, was seen to make the ring drop that day's activity. The sync therefore reads all history first and sets the clock last, so what the ring had counted is already saved in `ring.db`, and it says so when the clock goes back (it remembers the last time zone in `.ring-clock.local.json`). The ring itself may still start that day's step count again from a lower number; that is inside the ring and cannot be changed from here.
- `scripts/ring_check.sh` and the scripts in `tools/` are diagnostics from development. To also record the Mac's keyboard, mouse and media-key events during its window, `scripts/ring_check.sh` needs two extra Python packages and the macOS Input Monitoring permission (macOS asks the first time). Install the packages with `.venv/bin/pip install -r requirements-diagnostics.txt`, which installs them together with the others so that pip picks matching versions. Without them the check still runs and says that the Mac's input events are left out.

## Supported rings

| Model | Hardware / Firmware | Status | Notes |
|---|---|---|---|
| **Colmi R09** | `RT09_V3.1` / `RT09_3.10.22` | Tested | Daily Mac and iPhone sync, sleep, HR, HRV, SpO2, skin temp, stress, steps, battery |
| **Colmi R02 / R06 / R10 / R12** | Protocol family | Untested | Uses the same Colmi UART/V2 protocol family; not yet verified on physical hardware |
| **Rebranded Colmi/Yawell clones** | Protocol family | Untested | Reports from owners of other models are welcome (please strip ring names, MAC/UUIDs, and personal readings before sharing) |

## How it works

1. `mac/ring_sync.py` connects with CoreBluetooth and asks the ring for each kind of history.
2. Each reply is stored unchanged in the `raw_packets` table first. Only then is it decoded (`mac/parsers.py`) into readings.
3. Because the raw replies are kept, a better decoder can re-read all old data later (`--reparse`).
4. Writes to the ring go through an allow-list. During a sync, the database refuses deletes of raw replies and of readings. A night of sleep can still be replaced by the ring's newer version of the same night.
5. After a sync, `scripts/backup_db.sh` checks the database, makes a compacted copy with SQLite's `VACUUM INTO`, checks the copy, compresses it with gzip and checks that, and only then puts it in `backups/daily/` (no new file when nothing changed since the last copy).
6. `mac/build_dashboard.py` computes the scores (`mac/scores.py`) and writes an HTML page that opens without a network connection. The charting library is bundled in `vendor/`.

More detail: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) (Mac + Swift layout and cross-language golden tests), [docs/PROTOCOL.md](docs/PROTOCOL.md) (the bytes on the wire), [docs/SCORES.md](docs/SCORES.md) (how the scores are computed), [docs/IPHONE.md](docs/IPHONE.md) (the iPhone app), [docs/PROVENANCE.md](docs/PROVENANCE.md) (how the code was written).

## Privacy

Your ring data stays on your Mac and in the Roshi Ring app on your iPhone. There is no account and no server. Four exceptions: the Mac's daily backup is also copied into your own iCloud Drive folder when iCloud Drive is set up (`./vilya settings icloud off` turns that off); only if you choose a backups folder in the app, the phone saves locked copies of its database there, with a key kept in your iCloud Keychain (if the folder is in iCloud Drive, iCloud uploads the locked copies to your Apple account); only if you switch on Apple Health in the app, the ring's sleep and steps are written to the Health app on the iPhone, where other apps you allow can read them; and, only if you switch on the AI morning note, a short list of phrases about your night and yesterday's steps, without measurements, is sent to Claude (Anthropic) each morning. The dashboard shows the exact phrases and instructions that were sent. The Claude tool also adds a few details of its own, such as the date and your account's identifier (see docs/PRIVACY.md). If the project folder is inside Documents or Desktop and your Mac syncs those folders to iCloud, the database is uploaded too. The ring itself has no pairing security, so anyone in Bluetooth range with suitable software can read the history stored on it while it is not connected. Details, file locations and what to remove before sharing: [docs/PRIVACY.md](docs/PRIVACY.md).

## Accuracy and limits

This is not a medical device. It is a hobby project for personal wellness interest. The sleep stages come from the ring's firmware and may be unreliable. HRV and SpO2 readings from this ring have not been compared with a reference device. The scores are simple documented estimates. They are not the algorithms of Oura or any other ring maker. The decoder has passed this repository's tests and was checked against real data from the one ring tested, which shows that it decodes consistently, not that the ring measures accurately. The morning note uses the length and timing of the ring's sleep record and the step count. It uses the night heart rate and skin temperature only for one fixed sentence, which is never sent to Claude. When it says "Written by Claude", Claude only chose the words. Every number and comparison was worked out by this project's code. Outside the fixed phrases, the checks allow only words from a short fixed list, and every sentence must hold one of the facts. It is wellness information, not advice from anyone qualified to give it. More in [docs/ACCURACY.md](docs/ACCURACY.md).

## Roadmap

Shipped on `main`:
- Native iPhone app (`RingDiary` + `RingKit` + `RingWidget`) with direct CoreBluetooth sync, Apple Health export, daily tags, weekly review, early-warning nudge, Mac history import, locked phone backups with restore, the report for your doctor, and the on-device morning note ([docs/IPHONE.md](docs/IPHONE.md)).
- Read-only setup check (`mac/doctor.py` on Mac and Setup check in the iPhone app).
- Compacted `ring.db` schema and gzipped `.db.gz` backups with unchanged-day skipping.

Planned / in progress:
- Encrypted phone backups sealed with an iCloud Keychain key.
- In-app restore screen for phone backups (`RingHistory.importPhoneBackup` is already built and tested in `RingKit`).
- One unified CLI command instead of separate scripts, plus a Mac importer for phone backups.
- Sleep and Activity scores measured against your own history instead of fixed targets (the guiding principle above).
- On the Mac dashboard: sleep debt and regularity and daily tags (the iPhone app has them), plus monthly reports.
- The ring's logging settings written from the phone without a sync (the phone already sets the clock), and simple motion gestures.

## Credits

- [colmi_r02_client](https://github.com/tahnok/colmi_r02_client) by Wesley Ellis (MIT): the connection layer until 2026-12; `mac/ring_client.py` now sends the same packets itself.
- The [Gadgetbridge](https://gadgetbridge.org/) project (AGPL-3.0-or-later): its support code for Colmi and Yawell rings was read to learn the protocol, see [docs/PROVENANCE.md](docs/PROVENANCE.md).

The code and documents were written with AI coding agents and tested with one ring. See [docs/PROVENANCE.md](docs/PROVENANCE.md).

## License

MIT, see [LICENSE](LICENSE). Third-party code and its licenses are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Colmi and other names are trademarks of their owners. This project is not affiliated with or endorsed by any of them.
