# Frequently Asked Questions

Plain-English answers about Vilya (Roshi Ring): storage growth over time, backups, privacy, supported hardware, and how scores work.

---

## How big will my data grow on the iPhone?

Over **10 full years** of daily wear, the live database on your iPhone stays around **110–140 MB** (smaller than a 30-second 4K iPhone video, and roughly 0.1% of a 128 GB phone).

Here is where that space goes with default ring logging (heart rate every 30 minutes, steps/calories/distance every 15 minutes, plus overnight SpO2, HRV, skin temperature, and daytime stress):

| What is stored | Per year | Over 10 years | Notes |
|---|---:|---:|---|
| **Decoded readings (`samples`)** | ~7–8 MB | ~70–80 MB | ~740 readings/day (~30 bytes/row). Stored in a `WITHOUT ROWID` table on `(kind, ts)`, so SQLite keeps no duplicate primary-key index. |
| **Raw Bluetooth replies (`raw_packets`)** | ~3–5 MB | ~30–50 MB | Exact ring replies saved as compact binary `BLOB`s before decoding (2–4 syncs/day). |
| **Sleep, battery, sync logs, tags & check-ins** | ~1 MB | ~10 MB | Sleep sessions and stages (~4 MB/10 yr), plus small local JSON files and the Apple Health export ledger. |
| **Rolling / overwritten caches** | < 50 KB | < 50 KB | `score-revisions.json` keeps only the last 14 days; `today.json` and widget cache overwrite in place. |
| **Total live storage on the iPhone** | **~11–14 MB** | **~110–140 MB** | Switching heart-rate logging to every 5 minutes roughly doubles `samples` (~18–22 MB/yr). |

SQLite stays fast even after 10 years because Today and Trends read indexed date ranges via `(kind, ts)` instead of scanning every row.

---

## How much space do backups take?

Backups are **separate from the live database** on the phone and are **off unless you choose a backups folder** (Ring tab > **Your backups**).

- Each backup compacts `ring.db`, compresses it with gzip (~5–6× smaller), verifies the archive, and seals it on-device with AES-256-GCM (`ring-phone-YYYY-MM-DD.db.gz`).
- At the end of Year 1, a single locked backup is about **1.5–2.2 MB** (~15–22 MB at Year 10).
- On the iPhone, a backup is written when you first choose a folder and whenever you tap **Back up now** (never automatically in the background, and unchanged days are skipped).
- **Important:** Vilya **never deletes old backup files automatically**. Because each file is a full standalone restore point whose size grows with your history, total folder size depends on how often you tap **Back up now**:
  - **Weekly backups (~52/year):** ~40–60 MB in Year 1, ~1.1–1.4 GB over 5 years.
  - **Daily backups (365/year):** ~300–400 MB in Year 1, ~7–10 GB over 5 years (which would eventually outgrow Apple's free 5 GB iCloud tier).

You can delete older snapshots yourself anytime in the Files app; every remaining `ring-phone-YYYY-MM-DD.db.gz` file is a complete standalone restore point.

---

## Why does Vilya keep raw Bluetooth packets?

The ring itself only holds about **7 days** of history. Saving every raw reply unchanged in `raw_packets` before decoding means that if a future app update improves sleep-stage parsing or adds support for a previously unknown sensor code, Vilya can re-decode your entire history offline (`RingHistory.reparse()` on iPhone or `mac/ring_sync.py --reparse` on Mac) with no Bluetooth needed.

---

## Does any of my data leave my iPhone?

No by default. There is no account, no cloud server, no analytics, and no network code in the iPhone app. Data leaves the app only if you explicitly enable or trigger an opt-in feature:

1. **Your backups (off by default):** Saves AES-256-GCM-encrypted `ring-phone-YYYY-MM-DD.db.gz` copies to a folder you choose, sealed with a 256-bit key stored in your iCloud Keychain.
2. **Apple Health (off by default):** Writes sleep stages and/or 15-minute steps to Apple Health on the same iPhone when authorized.
3. **Report for your doctor (manual share only):** Generates PDF and FHIR R4 files locally and hands them to the iOS share sheet only when you tap **Share report**.
4. **Apple Intelligence morning-note wording (off by default, iOS 26+):** Runs entirely on-device; nothing leaves the phone.

Full file-by-file details live in [docs/PRIVACY.md](PRIVACY.md).

---

## Do I need a Mac to use Vilya?

No for daily use. The iPhone app handles Bluetooth sync, scoring, widgets, Apple Health export, encrypted backups, and doctor reports completely on its own. Building the iPhone app from source currently requires Xcode on a Mac. The Python code in `mac/` stays in the repository as the executable reference copy that Swift is tested against, plus a frozen spare manual sync.

---

## What happens if I switch to a new ring?

Choosing a different ring in the Ring tab resets device-specific sync state (last sync time, battery reading, and logging confirmation) while keeping all of your historical wellness readings intact, so the next sync performs a fresh full pull from the new ring.

---

## Which smart rings are supported?

- **Colmi R09** (`RT09_V3.1` / `RT09_3.10.22`): tested for daily iPhone and Mac sync (sleep, HR, HRV, SpO2, skin temperature, stress, steps, battery).
- **Colmi R02 / R06 / R10 / R12 and compatible Yawell clones**: share the same Colmi UART/V2 protocol family, but are not yet verified on physical hardware.

---

## Are the scores medical advice or Oura's algorithm?

Neither. Vilya is a personal wellness project, not a medical device. Its scores are simple, open, documented heuristics that compare you only against **your own history** — never against population averages. Every formula is documented in [docs/SCORES.md](SCORES.md), accuracy limits are in [docs/ACCURACY.md](ACCURACY.md), and the invariants every release must preserve are in [docs/PROMISES.md](PROMISES.md).
