# Frequently Asked Questions

Plain-English answers about Vilya (Roshi Ring): estimated storage growth over time, backups and recovery caveats, privacy, supported hardware, and how scores work.

---

## How big will my data grow on the iPhone?

Over **10 full years** of daily wear at default logging settings, the live database on your iPhone is estimated to stay around **110 to 140 MB** (smaller than a 30-second 4K iPhone video, and roughly 0.1% of a 128 GB phone).

**Synthetic 1-year check (`mac/demo_data.py`):** building 365 synthetic days (`99,938` sample rows, `365` sleep sessions, `7,052` sleep stages) gives a **3.69 MB** database after `VACUUM` (**0.61 MB** gzipped). Adding `62,050` synthetic binary `BLOB` rows to `raw_packets` (~170 packets/day) brings it to **7.79 MB** (**0.88 MB** gzipped).

Because active daily wear with all sensors on records more sample rows (~740 rows/day, or ~270,000 rows/year at ~30 bytes/row) than `demo_data.py`, the table below gives working **estimates** for steady daily use at default intervals (heart rate every 30 minutes, steps/calories/distance every 15 minutes, plus overnight SpO2, HRV, skin temperature, and daytime stress):

| What is stored | Estimated / year | Estimated / 10 years | Notes |
|---|---:|---:|---|
| **Decoded readings (`samples`)** | ~7 to 8 MB | ~70 to 80 MB | ~740 rows/day (~30 bytes/row). Stored in a `WITHOUT ROWID` table on `(kind, ts)`, so SQLite keeps no duplicate primary-key index. |
| **Raw Bluetooth replies (`raw_packets`)** | ~3 to 5 MB | ~30 to 50 MB | Exact ring replies saved as compact binary `BLOB`s before decoding (2 to 4 syncs/day). |
| **Sleep, battery, sync logs, tags & check-ins** | ~1 MB | ~10 MB | Sleep sessions and stages (~4 MB/10 yr), plus small local JSON files and the Apple Health export ledger. |
| **Rolling / overwritten caches** | < 50 KB | < 50 KB | `score-revisions.json` keeps only the last 14 days; `today.json` and the widget cache overwrite in place. |
| **Estimated total live storage on iPhone** | **~11 to 14 MB** | **~110 to 140 MB** | Switching heart-rate logging from 30 min (48/day) to 5 min (288/day) adds 240 rows/day (~980 rows/day total, about a third more sample rows). |

SQLite stays fast even after 10 years because Today and Trends read indexed date ranges via `(kind, ts)` instead of scanning every row.

---

## How much space do backups take, and what do they cover?

App folder backups are **separate from the live database** and **separate from Apple's own iPhone iCloud Backup** (which includes app data automatically if you have iCloud Backup turned on in iOS Settings). App folder backups are **off unless you choose a folder** (Ring tab > **Your backups**).

- **How each backup is made:** on iPhone, Vilya copies `ring.db` using SQLite's online backup API (`sqlite3_backup_init`), checks the copy, compresses it with gzip (~5 to 6x smaller), verifies the archive, and seals it on-device with AES-256-GCM before writing `ring-phone-YYYY-MM-DD.db.gz` into your chosen folder. (The spare Mac script `scripts/backup_db.sh` compacts with `VACUUM INTO` instead.)
- **Estimated size per file:** at the end of Year 1, a single locked backup is roughly **1.5 to 2.2 MB** (~15 to 22 MB at Year 10).
- **When backups run:** on iPhone, a backup is written when you first choose a folder and whenever you tap **Back up now** (never automatically in the background, and unchanged days are skipped).
- **Recovery caveats (read before deleting old copies):**
  1. **Requires its encryption key:** a locked `ring-phone-YYYY-MM-DD.db.gz` file opens only with its matching 256-bit key stored in your **iCloud Keychain**. If iCloud Keychain is turned off on your iPhone, the key stays on that phone only; losing the phone leaves locked copies unreadable.
  2. **Covers `ring.db` only:** each backup contains your ring database (raw replies, decoded readings, sleep sessions, battery history, and sync runs). It does **not** include your separate local JSON files (`day-tags.json`, `morning-checkins.json`, `experiments.json`) or app settings.
- **No automatic pruning:** Vilya **never deletes old backup files automatically**. Because each file is a full copy of `ring.db` whose size grows with your history, total folder size depends on how often you tap **Back up now**:
  - **Weekly backups (~52/year):** estimated ~40 to 60 MB in Year 1, ~1.1 to 1.4 GB over 5 years.
  - **Daily backups (365/year):** estimated ~300 to 400 MB in Year 1, ~7 to 10 GB over 5 years (which would outgrow Apple's free 5 GB iCloud tier).

Managing or deleting older snapshots in the Files app is your own choice; keep the key and scope caveats above in mind before removing copies.

---

## Why does Vilya keep raw Bluetooth packets?

The ring itself only holds about **7 days** of history. Saving every raw reply unchanged in `raw_packets` before decoding means that if a future app update improves sleep-stage parsing or adds support for a previously unknown sensor code, Vilya can re-decode your entire history offline (`RingHistory.reparse()` on iPhone or `mac/ring_sync.py --reparse` on the spare Mac sync) with no Bluetooth needed.

---

## Does any of my data leave my iPhone?

No by default. There is no account, no cloud server, and no analytics, and the iPhone app makes no network requests. Data leaves the app only if you explicitly enable or trigger an opt-in feature (aside from iOS's own iCloud Backup if enabled in iOS Settings):

1. **Your backups (off by default):** saves AES-256-GCM-encrypted `ring-phone-YYYY-MM-DD.db.gz` copies of `ring.db` to a folder you choose, sealed with a 256-bit key stored in your iCloud Keychain.
2. **Apple Health (off by default):** writes sleep stages and/or 15-minute steps to Apple Health on the same iPhone when authorized.
3. **Report for your doctor & Share plain data (manual share only):** generates PDF/FHIR R4 or JSON/CSV files locally and hands them to the iOS share sheet only when you tap **Share report** or **Share plain data**.
4. **Apple Intelligence morning-note wording (off by default, iOS 26+):** runs entirely on-device; nothing leaves the phone.

Full file-by-file details live in [docs/PRIVACY.md](PRIVACY.md).

---

## Do I need a Mac to use Vilya?

No for daily use. The iPhone app handles Bluetooth sync, scoring, widgets, Apple Health export, encrypted backups, and doctor/plain-data exports completely on its own. Building the iPhone app from source currently requires Xcode on a Mac. The Python code in `mac/` stays in the repository as the executable reference copy that Swift is tested against, plus a frozen spare manual sync (`./vilya pin`, `./vilya sync`).

---

## What happens if I switch to a new ring?

Choosing a different ring in the Ring tab resets device-specific sync state (last sync time, battery reading, and logging confirmation) while keeping all of your historical wellness readings intact, so the next sync performs a fresh full pull from the new ring.

---

## Which smart rings are supported?

- **Colmi R09** (`RT09_V3.1` / `RT09_3.10.22`): tested for daily iPhone sync and the spare Mac sync (sleep, HR, HRV, SpO2, skin temperature, stress, steps, battery).
- **Colmi R02 / R06 / R10 / R12 and compatible Yawell clones**: share the same Colmi UART/V2 protocol family, but are not yet verified on physical hardware.

---

## Are the scores medical advice or Oura's algorithm?

Neither. Vilya is a personal wellness project, not a medical device. Its scores are simple, open, documented estimates. Resting heart rate, HRV, skin temperature, and sleep timing compare against **your own history**, never against population averages. Sleep duration (7 to 9 hours asleep), stage shares (deep and REM), and Activity (10,000 steps) still use fixed targets today and are on the roadmap to move to your own history. Every formula is documented in [docs/SCORES.md](SCORES.md), accuracy limits are in [docs/ACCURACY.md](ACCURACY.md), and the invariants every release must preserve are in [docs/PROMISES.md](PROMISES.md).
