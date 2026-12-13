# iPhone promises

These 24 rules apply to Vilya on iPhone, including days with missing or unusable ring data.
[How the scores work](SCORES.md) gives the formulas. Expected answers in the iPhone tests
come from worked examples, independently of the code under test.

A broken promise blocks a merge. To change one deliberately, describe the change at the top
of the pull request, update this page and its tests together, and get the repository owner's
approval in their own comment. See [the project rules](../AGENTS.md#promises).

## Scores

- **S1** Every Sleep, Activity and Readiness score and every contributor is a whole number
  from 0 to 100 or blank.
- **S2** The same inputs, day and calculation version always give the same scores and nudge.
- **S3** Leave missing readings out and redistribute their weights. With no contributors,
  leave the score blank. Activity distinguishes a zero-step day from a missing count.
- **S4** Readiness keeps learning until one body signal has at least 3 valid nights in the
  previous 14 days. Activity balance needs 7 days of steps. With no overnight evidence,
  Readiness stays blank. A personal normal range needs 21 valid nights in its 28-night
  baseline and 3 in the most recent 7, including the night being scored.
- **S5** The iPhone must match independently calculated examples for each score. Changes to
  scoring code must never automatically rewrite the expected answers below.
- **S6** Ignore zero, negative and non-finite resting heart rate, HRV and skin temperature
  readings in scores, calibration, personal baselines, normal ranges and nudges.
- **S7** A reading from a later day can never influence a score for an earlier day.
- **S8** An unknown sleep stage counts as neither sleep nor awake. Show a gap in the
  chart and keep the minutes out of known-stage totals. A night of only unknown stages
  has no Sleep score.
- **S9** A person can reconstruct a score from the displayed contributions, weights and
  calculation version. The available points total 100 and earned points total the score,
  including when readings are missing. Add the earned points to avoid rounding twice.

### Worked examples for version 2

| Score | Made-up inputs | Expected answer |
|---|---|---|
| Sleep | 480 minutes of light sleep starting at midnight | 35 for duration + 15 for efficiency + 10 for restfulness + 10 for timing = **70** |
| Activity | 5,000 steps and 8 active hours | 50 × 60% + 80 × 40% = **62** |
| Readiness | Previous 3 nights at 55 bpm and 40 ms HRV, then 55 bpm and 35 ms, no other contributors | Equal weights for 85 and 70 give 77.5, rounded to **78** |

## Early-warning nudge and reminders

- **N1** Wait for at least 3 consecutive off nights. Count at most 14.
- **N2** Show the optional line about talking to a doctor only from the fifth consecutive night.
- **N3** Exclude each night and the 7 nights immediately before it from that night's usual.
  Recompute the window for each night, even during a long run.
- **N4** One ordinary, missing or unjudgeable night ends the run. Count only consecutive off
  nights ending on the day shown.
- **N5** A signal needs at least 14 valid nights in its 28-night comparison window before
  it can be judged.
- **N6** Use general wellness wording. Never name an illness, label a reading “abnormal”
  or recommend treatment.
- **N7** At least two signals must cross their thresholds on the same night. One signal
  alone can never trigger a nudge.
- **N8** Include the thresholds themselves. Resting heart rate up 3 bpm, HRV down 15%
  and skin temperature up 0.3 °C each qualify. Test just below, exactly at and just above
  each documented cutoff, including the night counts.
- **N9** Showing or suppressing a nudge never changes a score.
- **N10** An unsuccessful notification attempt never consumes eligibility. A failed, denied
  or suppressed request must leave the next eligible notification possible.

## Personal data

- **D1** A failed backup must preserve the last verified copy, even on a same-day replacement.
- **D2** A migration must keep the last readable copy until it has verified the replacement
  through the normal read path.
- **D3** Remove temporary exports after sharing, cancellation or failure. Clean up interrupted
  exports at the next launch. A late writer must never reopen sharing or erase another export.
- **D4** Personal data leaves the iPhone only through a sharing action or setting the person
  explicitly authorizes. Turning a setting off stops future automatic transfers.
- **D5** Privacy mode must not reveal hidden readings through text, charts, colors, animations,
  notifications or accessibility labels.

## How to check the promises

Run both iPhone packages with synthetic data.

```sh
swift test --package-path ios/RingKit --filter 'IPhonePromiseTests|PhoneBackupSaveTests.test_D1'
swift test --package-path ios/RingDiaryCore --filter IPhoneDataPromiseTests
```

| Test class | What it checks |
|---|---|
| `IPhonePromiseTests` | S1–S9 and N1–N9, including fixed inputs and boundaries |
| `PhoneBackupSaveTests` | D1, including an interrupted replacement |
| `IPhoneDataPromiseTests` | S8 chart rows, S9 points, N10 retry eligibility and D2–D5 |

### Checks on an iPhone

Use sample mode or made-up data. These checks cover system and screen behavior beyond the unit tests.

- Inspect a sleep chart with a missing stage between two known ones. Verify the gap and totals.
- Hide readings on Today and Trends with VoiceOver enabled. Change tabs and return. Check for
  spoken values, a flash of the previous chart, score colors and revealing notification previews.
- Deny notifications, then allow them again. Verify the next eligible reminder can appear once.
- Cancel sharing, interrupt an export, then relaunch. Check that no temporary files remain.
  Turn off sharing settings and confirm subsequent syncs do not transfer new data.
