# Promises

These are the rules Vilya must **always** keep, whatever the ring sends: missing nights, zeros,
negative or silly numbers, odd sleep records. The list combines the first 12 promises with the
proposals of Antigravity (PR 70) and Codex (PR 71) and adds promises for features neither covered;
the repository owner approved it on 2026-12-13.

Each promise is checked by tests, except those on the "Waiting for their tests" line below: random made-up months (thousands of them) and fixed examples on
both sides of every threshold, with the numbers written into the tests rather than read from the
code. The phone's own promises are checked by Swift tests with answers worked out by hand.

If a change breaks a promise, a test fails and the change cannot merge as it is. Changing a promise
on purpose needs the repository owner's OK, and this page must change in the same pull request
(see AGENTS.md, "Promises").

How the scores themselves are worked out is in [SCORES.md](SCORES.md).

Waiting for their tests: N10, P2, V1-V5, W1. (The next pull requests add them; P2 and V1 to V5 need
the app on screen.)

Broken today, being fixed (the owner said go ahead on 2026-12-14; each has a test marked as an expected failure, or a
note here until it has one):

- **P4**: the Ambient look is on until you turn it off (`AmbientLook.defaultLook`).
- **D5**: each doctor report share removes only its own files, but the report page still clears every
  report's files when it opens or closes (which can remove another share's files mid-share), and
  nothing clears them at the next launch. A restore stopped
  midway (the app closed or killed) can leave its unlocked copy (`phone-restore-<id>`) or its
  unzipped copy (`ring-import-gz-<id>`) behind: the launch clean-up (`TempCopiesOnDisk`) removes only
  backup and Mac-import copies.
- **D4**: moving the cached summary out of the settings removes the old copy once the write succeeds,
  without reading the new file back; a summary over the 1 MB read limit would be written, then refused
  when read, and the old copy would be gone.
- **P2**: Privacy mode covers the text on Today and Trends only. The widget does not follow it (it
  hides its numbers only on a locked phone, an iPhone setting); VoiceOver still reads the scores,
  the vitals row, the morning note and the coverage cells; charts, rings and score colours stay
  visible; tapping a score or vital still opens its explainer with the numbers; and opening Trends
  marks the week as read while covered. (Found by Antigravity and an outside review, 2026-12-14.)
- **P1**: switching off "Export steps" (or "Export sleep") stops the next transfer to Apple Health,
  but a transfer already running finishes sending that kind's days.
- **D3**: a backup is checked before it is saved, but the next one is skipped when the folder holds
  a file of the same name and size as the last good copy, without reading that file again; a file
  damaged in the folder at the same size would count as good.
- **R3**: the list of nearby rings refuses two that match your pin, but the live search connects to
  the first signal carrying your ring's address (only a device pretending to be your ring could
  use this).
- **S10**: for the first 3 to 20 nights, before the normal range is ready, HRV is compared in plain
  milliseconds (5 ms below usual costs the same at 25 ms as at 80 ms), so the same 20 % drop scores
  70 for one person and 37 for another.
- **S3**: a negative step count for yesterday, or a negative sleep-stage length, is used instead of
  left out (the ring has never sent one; found by Antigravity).

## The scores (Sleep, Activity, Readiness)

- **S1** Every score, and every part that makes up a score, is a whole number from 0 to 100, or
  left blank. Never negative, never over 100, never "not a number".
- **S2** The same data always gives the same scores and the same nudge.
- **S3** A missing reading is left out of its score. It never counts as a zero, so it never pulls
  the score down. (A night with no sleep record has no Sleep score; a day with no step count has
  no steps part.) A day with 0 steps is a real count, not a missing one, except yesterday's 0
  steps for activity balance, which means the ring was not worn.
- **S4** Readiness waits for enough nights, as the app says:
  - it says it is still learning until one body reading (resting heart rate, HRV or skin
    temperature) has been seen on at least 3 of the 14 days before;
  - activity balance only counts once there are 7 days of steps;
  - with no overnight reading at all, there is no Readiness number;
  - the personal normal range is used only once it has 21 nights in its 28-night window and 3 in
    the last 7, last night one of them.
- **S5** The scores match examples worked out by hand (Sleep 70, Activity 62, Readiness 78; see the
  tests). (That the phone and the Mac give the same numbers is now an internal check, below, not a
  promise: the owner's choice, 2026-12-14.)
- **S6** A resting heart rate, HRV or skin temperature of 0, below 0, or not a real number counts
  as missing everywhere: in the scores, in your usual, in the normal range and in the nudge.
- **S7** A reading from a later day never changes the score or the nudge of an earlier day.
- **S8** Sleep-stage codes the app does not know count as neither sleep nor awake, and the chart
  leaves a gap for them. A night with only unknown codes has no Sleep score.
- **S10** Compared only with you: two people with different usual levels (45 and 72 bpm, 25 and
  80 ms, 35.0 and 36.2 °C, an early sleeper and a night owl) get the same points for the same
  change from their own usual.
- **S11** "Why this score?" shows points that add up exactly to the score, out of 100.
- **S12** The app never tells you to push when it is also telling you to rest: while the
  early-warning nudge shows, or your body signals or Readiness say take it easy, the daily activity
  target never says "Push day" and Readiness never says "Good to go."
- **S13** "Compared with you" uses the median of your own scores on the 28 days before the day
  shown. The day itself never counts, and it needs 7 scored days first. A day with no step readings
  at all has no Activity score and is left out: the ring stores nothing for such a day, so the app
  cannot tell 0 steps from a day the ring was not worn.

(There is no S9. It said a 1-unit change never moved a score much, but a score can jump in rare cases;
the owner chose to drop it on 2026-12-13. The jumps are listed in SCORES.md, "Where a score can jump".)

## The early-warning nudge and its notice

- **N1** It never shows before 3 off nights in a row, and never counts more than 14.
- **N2** The line suggesting a chat with your doctor appears from 5 nights in a row, never before.
- **N3** A night and the 7 nights just before it never count in that night's "usual". (A run that
  goes on for more than 8 nights starts to have its oldest nights in the usual of its newest ones;
  the nudge's own tests describe this.)
- **N4** A night that is not off, has no reading or cannot be judged ends the run: the count is
  exactly the off nights in a row up to today.
- **N5** It judges nothing until there are 2 weeks of nights to make a "usual" from.
- **N6** Its words never name an illness, never say "abnormal" and never talk about treatment
  (wellness wording; see SCORES.md, "Early-warning nudge").
- **N7** One kind of reading alone, however far off, never shows the nudge: at least 2 must be off
  on the same night, whether the other readings are missing or sitting steady at your usual.
- **N8** Exactly on the limit counts: 3 bpm higher, 15 % lower HRV and 0.3 °C warmer are all off.
- **N9** Showing or hiding the nudge never changes a score.
- **N10** The early-warning notice is off until you turn it on, shows no numbers or signal names on
  the lock screen, comes only between your wake time and 21:00, and a failed or denied notice
  does not use up the next one.

## Ring safety

- **R1** Every write to the ring passes the allow-list. Power-off, reboot, factory reset and
  settings delete are always refused.
- **R2** History is read before the ring's clock is set, on the phone and the Mac.
- **R3** Sync connects only to your own pinned ring, and refuses rather than guesses.

## Your data

- **D1** The ring's raw replies are saved before they are decoded, and a normal sync never deletes
  a reading.
- **D2** Imports only add, and importing the same file twice changes nothing.
- **D3** A damaged database or a failed backup never replaces the last good backup.
- **D4** When a file is moved or upgraded, the old copy stays until the new one reads back.
- **D5** Temporary copies and exports are removed after sharing, cancelling or a failure, or at
  the next launch.
- **D6** Export files hold no name, ring or device identifier; one row per day, at most 90 days and
  256 KB; a missing value is left empty, never zero.
- **D7** Restoring a backup only adds history: it never overwrites or deletes, and a locked backup
  without its key is refused with "nothing was changed".

## Privacy

- **P1** The app and the widget have no network code. Data leaves the phone only when you share it
  or turn on a setting, and turning it off stops later transfers.
- **P2** Privacy mode hides readings everywhere: text, charts, colours, animations, notifications
  and VoiceOver.
- **P3** Diagnostics and the repository's files carry no personal readings or identifiers.
- **P4** Every optional extra is off until you turn it on: sharing, reminders, check-in first,
  Apple AI wording, the Ambient look and the early-warning notice.

## Display

- **V1** Look choices (Plain or Ambient, folded cards, check-in first) never change a score, a sync
  or a stored reading.
- **V2** Colour never carries meaning on its own: every tint has words beside it.
- **V3** Grey text stays readable (4.5:1 contrast), also over the Ambient backdrop.
- **V4** Check-in first never locks the numbers away: Skip always shows them, and so does a
  check-in file that cannot be read.
- **V5** Folded cards remove nothing, and every card still opens.

## Wording

- **W1** Wellness wording everywhere (nudge, notice, check-in, weekly review, overnight sentence,
  doctor report, export notes, Apple Health): no illness names, no "abnormal", no diagnosis or
  treatment.

## Where the checks are

| Promise | Mac (Python) | Phone (Swift) |
|---|---|---|
| S1 to S8, S10, N1 to N9 | `tests/test_promises.py` (random), `tests/test_promises_fixed.py` (each threshold, hand-worked examples) | `PromiseScoreTests` (hand-worked), `PromiseGoldenTests` (same numbers as the Mac), `BodyDriftGoldenTests` (N6) |
| S8 (the chart), S11 to S13 | `tests/test_promises_fixed.py` (S12: the nudge caps Readiness's line) | `PromiseDisplayTests` (RingDiaryCore), `PromiseScoreTests.test_S12_…` (the nudge caps Readiness's line) |
| R1 to R3 | `tests/test_promises_safety.py` (random packets, a stand-in ring, the pin) | `PromiseGuardTests` (random packets), `PromiseSyncTests` (FakeRing, the pin) |
| D1 to D7 | `tests/test_promises_safety.py` (D1) | `PromiseIngestTests` (D1), `PromiseRestoreTests` (D2, D7), `PhoneBackupSaveTests.test_D3_…`, `PromiseDataTests` (D4, D5, D7 wording), `PromiseExportTests` (D6) |
| P1, P3, P4 | `tests/test_promises_safety.py` | |

## Internal checks (not promises)

- **Phone and Mac agree.** Forty random months (some deliberately odd) and six short ones (where
  Readiness is still learning) are scored on the Mac and saved in
  `ios/RingKit/Tests/RingScoresTests/Golden/promises.json`; the phone's tests score the same months
  and must get the same numbers, parts, "still learning" flag and nudge (`PromiseGoldenTests`,
  `tests/test_promises_fixed.py`). The Mac's Python is the second, independent copy of the maths that
  catches a slip in either. Until 2026-12-14 this was part of promise S5.

The random months come from `tools/make_promise_golden.py`. After a deliberate change to
`reference/scores.py` or `reference/body_drift.py`, run it again so the saved months match, and check the phone's copy
gives the same numbers.
