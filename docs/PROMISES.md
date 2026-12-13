# Promises

These are the rules Vilya must **always** keep, whatever the ring sends: missing nights, zeros,
negative or silly numbers, odd sleep records, interrupted syncs, or damaged backups. Score and
nudge rules are checked on thousands of random made-up months as well as fixed examples on either
side of each threshold (with the numbers written into the tests rather than read from the code).
Ring safety, data safety, privacy, and contrast rules are checked directly against the code and
data layers.

If a change breaks a promise, a test fails and the change cannot merge as it is. Changing a promise
on purpose needs the repository owner's OK, and this page must change in the same pull request
(see AGENTS.md, "Promises").

How the scores themselves are worked out is in [SCORES.md](SCORES.md).

## The scores (Sleep, Activity, Readiness)

- **S1** Every score, and every part that makes up a score, is a whole number from 0 to 100, or
  left blank. Never negative, never over 100, never "not a number".
- **S2** The same data always gives the same scores and the same nudge.
- **S3** A missing reading is left out of its score. It never counts as a zero, so it never pulls
  the score down. (A night with no sleep record has no Sleep score; a day with no step count has
  no steps part.)
- **S4** Readiness waits for enough nights, as the app says:
  - it says it is still learning until one body reading (resting heart rate, HRV or skin
    temperature) has been seen on at least 3 of the 14 days before;
  - activity balance only counts once there are 7 days of steps;
  - with no overnight reading at all, there is no Readiness number;
  - the personal normal range is used only once it has 21 nights in its 28-night window and 3 in
    the last 7.
- **S5** The phone and the Mac give exactly the same numbers. Forty random months (some
  deliberately odd) and six short ones (where Readiness is still learning) are scored on the Mac and saved in
  `ios/RingKit/Tests/RingScoresTests/Golden/promises.json`; the phone's tests score the same months
  and must get the same Sleep, Activity and Readiness numbers and parts, the same "still learning"
  flag and the same nudge, and check S1 and N1 to N2 on what they get.
- **S6** No sudden score cliffs on tiny changes: a 1-step change in daily steps (or yesterday's
  steps once recorded, 1 or more), a 1-minute change in sleep duration, or a 1 bpm shift against a
  14-day resting heart rate baseline never swings a score by more than 2 points.
- **S7** Unrecognized sleep stage codes never count as sleep or awake. A night with only unknown
  stage codes has no Sleep score (blank) and adds no sleep part to Readiness; unknown minutes in a
  mixed night are never added to light, deep, REM, or awake totals.
- **S8** Compared only with your own history, never with an average of other people:
  - once calibrated, two people with different usual resting heart rates (such as 45 bpm and
    72 bpm) get the exact same resting heart rate score at their own usual and at the same bpm
    shift above it; the same holds for skin temperature shifts;
  - HRV normal-range points depend on the ratio to your own usual (two people with different usual
    HRV levels get the same score at the same relative change);
  - once calibrated, sleep timing compares against your own 28-night usual midpoint, so a steady
    night owl or shift worker gets the same timing score on their own schedule as an early sleeper.
- **S9** No contradictory daily guidance: when body signals or Readiness flag caution, daily
  activity guidance (`DynamicDailyTarget`) never recommends a "Push day", even when Readiness is
  high.

## The early-warning nudge

- **N1** It never shows before 3 off nights in a row, and never counts more than 14.
- **N2** The line suggesting a chat with your doctor appears from 5 nights in a row, never before.
- **N3** A night and the 7 nights just before it never count in that night's "usual". (A run that
  goes on for more than 8 nights starts to have its oldest nights in the usual of its newest ones;
  the nudge's own tests describe this.)
- **N4** One night that is not off ends the run: the count is exactly the off nights in a row up to
  today.
- **N5** It judges nothing until there are 2 weeks of nights to make a "usual" from.
- **N6** Its words never name an illness, never say "abnormal" and never talk about treatment
  (wellness wording; see SCORES.md, "Early-warning nudge").
- **N7** One kind of reading alone, however far off, never shows the nudge: at least 2 must be off
  on the same night (whether the other readings are missing or sitting steady at baseline).

## Ring safety

- **R1** Every write to the ring passes through the allow-list guard (`mac/ring_guard.py` /
  `PacketGuard`). Destructive opcodes (power-off, reboot, factory reset, settings delete) and
  unknown channels are always refused.
- **R2** History is read before the ring's clock is set on both the iPhone (`SyncEngine`, enforced
  by `PacketGuard`) and the Mac (`mac/ring_sync.py`), so stepping the clock backward after travel
  west or daylight saving does not discard a day's activity before it is read.
- **R3** Sync connects only to the user's pinned ring (`mac/ring_pin.py`, `RingSyncModel`). Without
  a pin, or when a nearby ring does not match the pin, sync refuses rather than guessing.

## Data safety

- **D1** Raw replies are saved unchanged before decoding, and normal sync sessions (`no_deletes` /
  `withNoDeletes`) refuse `DELETE` on `raw_packets` and `samples`.
- **D2** Backup imports are add-only and idempotent, run with `PRAGMA trusted_schema = OFF`, and
  refuse SQLite views masquerading as ring tables.
- **D3** A damaged database never overwrites a good backup: both `scripts/backup_db.sh` and
  `PhoneBackup` check `PRAGMA integrity_check` and verify compressed archives before publishing.

## Privacy

- **P1** The iPhone app and widget contain no network code (`URLSession`, `NWConnection`,
  `CFNetwork`); nothing leaves the phone unless the user enables an opt-in export/backup or taps
  Share.
- **P2** Privacy mode and the lock screen never expose health readings: Today's cards and folded
  VoiceOver labels stay redacted under `.placeholder`, and the widget hides numbers while locked.
- **P3** Diagnostics (`./vilya probe`) and tracked repository files contain no personal readings,
  names, home paths, ring names, MAC addresses, or Bluetooth UUIDs.
- **P4** Optional sharing, reminders, check-in gates, and on-device AI wording default to off until
  explicitly enabled by the user.

## Wording and readability

- **W1** General wellness wording only across user-facing copy (early-warning nudge, check-in,
  weekly review, doctor report, and Apple Health copy): never diagnosis, illness names, "abnormal",
  or treatment advice.
- **W2** Text contrast keeps WCAG AA (`4.5:1` or higher; `5.1:1+` on card inks) in both light and
  dark modes, and dark-mode track text stays at least `5.2:1`.

## Where the checks are

| Promise | Mac (Python) | Phone (Swift) |
|---|---|---|
| S1 to S4 | `tests/test_promises.py`, `tests/test_promises_fixed.py` (each threshold) | `PromiseGoldenTests` (S1) |
| S5 | `tests/test_promises_fixed.py` (the saved months are current) | `PromiseGoldenTests` (same numbers) |
| S6 to S9 | `tests/test_promises.py` (S6–S8), `tests/test_promises_fixed.py` (S6–S9) | `PromiseGoldenTests` (S7, S8), `CardioStrainTests` (S9) |
| N1 to N7 | `tests/test_promises.py`, `tests/test_promises_fixed.py` (N1, N2, N7) | `PromiseGoldenTests` (N1, N2), `BodyDriftGoldenTests` (N6) |
| R1 to R3 | `tests/test_promises_fixed.py`, `tests/test_ring_guard.py`, `tests/test_clock_moved_back.py` | `RingGuardTests`, `SyncEngineTests` |
| D1 to D3 | `tests/test_promises_fixed.py`, `tests/test_data_safety.py`, `tests/test_pr903_gzip_backups.py` | `HistoryImportEdgeTests`, `PhoneBackupTests` |
| P1 to P4 | `tests/test_promises_fixed.py`, `tests/test_repo_privacy.py`, `tests/test_ios_project.py` | `WidgetTests`, `FileSafetyTests` |
| W1 to W2 | `tests/test_promises_fixed.py`, `tests/test_app_colours.py`, `tests/test_health_docs.py` | `DoctorReportWordingTests`, `CheckInFirstTests` |

The random months come from `tools/make_promise_golden.py`. After a deliberate change to
`mac/scores.py` or `mac/body_drift.py`, run it again so the saved months match, and check the phone's copy
gives the same numbers.
