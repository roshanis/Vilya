# Promises

These are the rules the scores and the early-warning nudge must **always** keep, whatever the ring
sends: missing nights, zeros, negative or silly numbers, odd sleep records. Each one is checked by a
test that tries it on thousands of random made-up months, not just a few hand-picked examples, and
the thresholds (3 nights, 7 days of steps, 5 nights for the doctor line) are also checked on fixed
examples either side of them, with the numbers written into the tests rather than read from the code.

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
  on the same night.

## Where the checks are

| Promise | Mac (Python) | Phone (Swift) |
|---|---|---|
| S1 to S4 | `tests/test_promises.py`, `tests/test_promises_fixed.py` (each threshold) | `PromiseGoldenTests` (S1) |
| S5 | `tests/test_promises_fixed.py` (the saved months are current) | `PromiseGoldenTests` (same numbers) |
| N1 to N7 | `tests/test_promises.py`, `tests/test_promises_fixed.py` (N1, N2 thresholds) | `PromiseGoldenTests` (N1, N2), `BodyDriftGoldenTests` (N6) |

The random months come from `tools/make_promise_golden.py`. After a deliberate change to
`mac/scores.py` or `mac/body_drift.py`, run it again so the saved months match, and check the phone's copy
gives the same numbers.
