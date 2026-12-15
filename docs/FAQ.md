# Frequently Asked Questions

Plain-English answers about Vilya (Roshi Ring): estimated storage growth over time, backups and recovery caveats, privacy, supported hardware, and how scores work.

---

## How big will my data grow on the iPhone?

Over **10 full years** of daily wear at default logging settings, the live database on your iPhone is estimated to stay around **180 to 290 MB** today (about **~18 to 29 MB/year**, typical ~24 MB/year, before raw-reply deduplication; smaller than a 1-minute 4K iPhone video, and under 0.3% of a 128 GB phone).

**Synthetic 1-year measurements (`store.py` / `reference/demo_data.py`):**
- **Full-slot synthetic year (30-minute HR):** filling every slot of every sensor (`504` sample rows/day: `96 × 3` 15-minute steps/calories/distance rows, `48` each for HR, HRV, stress, and skin temperature, plus `24` hourly SpO2 rows; `183,960` sample rows/year, plus 365 sleep sessions) gives a **5.83 MB** database after `VACUUM` (**0.57 MB** gzipped). Repeated syncs upsert the same `(kind, ts)` key rather than duplicating rows.
- **Full-slot synthetic year (5-minute HR):** adds `240` HR rows/day (`744` sample rows/day, `271,560` rows/year, ~48% more sample rows) and gives **8.01 MB** after `VACUUM` (**0.79 MB** gzipped).
- **Demo generator (`reference/demo_data.py`, 365 days):** `99,938` sample rows, `365` sleep sessions, and `7,052` stages gives **3.69 MB** after `VACUUM` (**0.61 MB** gzipped); adding `62,050` synthetic binary `BLOB` rows to `raw_packets` (~170 packets/day) brings it to **7.79 MB** (**0.88 MB** gzipped).

Separating decoded readings from raw packet storage (which depends on how often you sync), the table below gives working **estimates** for steady daily use at default intervals:

| What is stored | Estimated / year | Estimated / 10 years | Notes |
|---|---:|---:|---|
| **Decoded readings (`samples`)** | ~5.8 MB | ~58 MB | Up to **504 rows/day** (183,960/year) with every slot filled at 30-minute HR. Stored in a `WITHOUT ROWID` table on `(kind, ts)`, so SQLite keeps no duplicate primary-key index and repeated syncs upsert in place. |
| **Raw Bluetooth replies (`raw_packets`)** | ~12 to 22 MB | ~120 to 220 MB | Separate from `samples`; grows with sync frequency. Exact ring replies saved as compact binary `BLOB`s before decoding. Because each morning's 7-day pull currently stores repeated days unchanged, measured growth is **~18 to 29 MB/year total** (~24 MB/year on a typical day) until repeat deduplication ships. |
| **Sleep, battery, sync logs, tags & check-ins** | ~1 MB | ~10 MB | Sleep sessions and stages (~4 MB/10 yr), plus small local JSON files and the Apple Health export ledger. |
| **Rolling / overwritten caches** | < 50 KB | < 50 KB | `score-revisions.json` keeps only the last 14 days; `today.json` and the widget cache overwrite in place. |
| **Estimated total live storage on iPhone** | **~18 to 29 MB** (typical ~24 MB) | **~180 to 290 MB** | Switching heart-rate logging from 30 min (48/day) to 5 min (288/day) adds 240 rows/day (**744 rows/day** total, ~8.0 MB/year for `samples`). Deduplicating repeated raw replies is planned to bring total growth down toward ~10 MB/year. |

SQLite stays fast even after 10 years because Today and Trends read indexed date ranges via `(kind, ts)` instead of scanning every row.

---

## How much space do backups take, and what do they cover?

App folder backups are **separate from the live database** and **separate from Apple's own iPhone iCloud Backup** (which includes app data automatically if you have iCloud Backup turned on in iOS Settings). App folder backups are **off unless you choose a folder** (Ring tab > **Your backups**).

- **How each backup is made:** on iPhone, Vilya copies `ring.db` using SQLite's online backup API (`sqlite3_backup_init`), checks the copy, compresses it with gzip (~5 to 6x smaller), verifies the archive, and seals it on-device with AES-256-GCM before writing `ring-phone-YYYY-MM-DD.db.gz` into your chosen folder. (The spare Mac script `scripts/backup_db.sh` compacts with `VACUUM INTO` instead.)
- **Estimated size per file:** at the end of Year 1, a single locked backup is roughly **0.9 to 1.5 MB** (~9 to 15 MB at Year 10).
- **When backups run:** on iPhone, a backup is written when you first choose a folder and whenever you tap **Back up now** (never automatically in the background, and unchanged days are skipped).
- **Recovery caveats (read before deleting old copies):**
  1. **Requires its encryption key:** a locked `ring-phone-YYYY-MM-DD.db.gz` file opens only with its matching 256-bit key stored in your **iCloud Keychain**. If iCloud Keychain is turned off on your iPhone, the key stays on that phone only; losing the phone leaves locked copies unreadable.
  2. **Covers `ring.db` only:** each backup contains your ring database (raw replies, decoded readings, sleep sessions, battery history, and sync runs). It does **not** include your separate local JSON files (`day-tags.json`, `morning-checkins.json`, `experiments.json`) or app settings.
- **No automatic pruning:** Vilya **never deletes old backup files automatically**. Because each file is a full copy of `ring.db` whose size grows with your history, total folder size depends on how often you tap **Back up now**:
  - **Weekly backups (~52/year):** estimated ~25 to 40 MB in Year 1, ~0.7 to 1.0 GB over 5 years.
  - **Daily backups (365/year):** estimated ~170 to 280 MB in Year 1, ~4.5 to 7 GB over 5 years (which can outgrow Apple's free 5 GB iCloud tier).

Managing or deleting older snapshots in the Files app is your own choice; keep the key and scope caveats above in mind before removing copies.

---

## Why does Vilya keep raw Bluetooth packets?

The ring itself only holds about **7 days** of history. Saving every raw reply unchanged in `raw_packets` before decoding means that if a future app update improves sleep-stage parsing or adds support for a previously unknown sensor code, Vilya can re-decode your entire history offline (`RingHistory.reparse()` on iPhone or `reference/ring_sync.py --reparse` on the spare Mac sync) with no Bluetooth needed.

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

No for daily use. The iPhone app handles Bluetooth sync, scoring, widgets, Apple Health export, encrypted backups, and doctor/plain-data exports completely on its own. Building the iPhone app from source currently requires Xcode on a Mac. The Python code in `reference/` stays in the repository as the executable reference copy that Swift is tested against, plus a frozen spare manual sync (`./vilya pin`, `./vilya sync`).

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
