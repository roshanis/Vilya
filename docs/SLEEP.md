# Sleep calculations in Vilya

This page brings together every sleep calculation across Vilya (both the Python reference copy in `reference/` and the iPhone app in `ios/RingKit` and `ios/RingDiaryCore`). All calculations run locally on your device, compare your nights against your own history wherever possible, and are consumer-ring wellness estimates rather than clinical measurements. See [ACCURACY.md](ACCURACY.md) and [PROMISES.md](PROMISES.md).

## 1. Inputs and ring sensor limits

- **Night assignment.** Each calendar day takes the longest sleep session whose end timestamp falls on that wake day (`store.sleep_for_day` / `RingHistory.sleepRecord(for:)`). When a day has no sleep session, overnight heart rate, HRV, skin temperature, and SpO2 fall back to readings between `00:00` and `07:00` for scoring and vitals; sleep-specific calculations that require a sleep record skip that night instead of filling in zero.
- **Time in bed vs. time asleep.**
  - **Time in bed** is the sleep record from start to end (`end - start`, awake minutes included). This is the number used for Sleep balance, sleep debt, regularity, daily tags, personal experiments, and the morning note.
  - **Asleep** is `light + deep + REM` minutes from the firmware stage records.
  - For Sleep score efficiency, **in bed** is `max(end - start, asleep + awake)`.
- **Usable-night filter.** Across sleep timing baselines, regularity, sleep debt, Sleep balance, weekly summary, daily tags, personal experiments, and chronobiology, a sleep record counts only when its start-to-end length is between **3 hours (180 minutes) and 16 hours (960 minutes)** inclusive. Shorter fragments (such as brief ring removals or naps) and implausibly long records are left out.
- **Unreadable stage codes (`SleepStagesState`).** Firmware stage codes the decoder does not recognise are never counted as sleep or as awake. A session with zero recognised sleep minutes (`asleep == 0`) produces no Sleep score; the iPhone Last night card shows a plain notice instead of a chart or a zero. When only part of a night has unknown codes, that span is drawn as a gap on the hypnogram and its duration is noted separately. Raw Bluetooth replies remain untouched in `raw_packets` so an updated decoder can rebuild them offline via `RingHistory.reparse()`.
- **Ring revisions.** A Colmi ring may resend an updated sleep record on a later sync (for example after finishing a morning wake transition). All sleep calculations follow the latest decoded record for that wake day.
- **Why Sleep balance ignores sleep stages.** Stock Colmi firmware sleep stages are not validated against polysomnography (see [ACCURACY.md](ACCURACY.md)). Start and end times are the most consistent sleep output the ring provides, and comparing a night's start-to-end duration against your own past nights' start-to-end durations cancels most constant time-in-bed offset.

## 2. Sleep score (version 2)

Computed identically in `reference/scores.py` and `ios/RingKit/Sources/RingScores/Scores.swift` (checked by cross-language golden tests). Requires a sleep record with `asleep > 0`. Each contributor scores from `0` to `100`; missing contributors are omitted and remaining weights scale up proportionally; totals round to whole integers.

"Ramp from A to B" means `0` at A, `100` at B, linear between A and B, and clamped outside `[0, 100]`.

| Contributor | Weight | Formula |
|---|---:|---|
| **Total sleep** | 35 | `100` for `7 h` to `9 h` asleep. Below `7 h`: ramp `4 h` (`0`) to `7 h` (`100`). Above `9 h`: ramp `12 h` (`0`) to `9 h` (`100`). |
| **Efficiency** | 15 | `asleep / max(end - start, asleep + awake)`: ramp `0.70` (`0`) to `0.90` (`100`). |
| **Deep sleep** | 15 | `deep / asleep`: ramp `5%` (`0`) to `16%` (`100`). |
| **REM sleep** | 15 | `rem / asleep`: ramp `8%` (`0`) to `20%` (`100`). |
| **Restfulness** | 10 | Awake minutes inside the sleep record: ramp `90 m` (`0`) to `15 m` (`100`). |
| **Timing** | 10 | Sleep midpoint `(start + length / 2) mod 1440`. Once at least **14 usable nights** (`3 h` to `16 h`) exist in the 28 prior days with a steady schedule (sample SD under `3 h` after unwrapping across the longest empty gap on the 24-hour clock): `100` within `45 m` of your own 28-night circular median midpoint, losing `30` points per hour past `45 m`, down to `0`. While learning or when nights are scattered: `100` between `00:00` and `04:00`, losing `30` points per hour outside. |

- **One-line Sleep insight (`scores.insights`).** States hours asleep and up to two weakest contributors below `80`. When Total sleep is low, names whether the night was short (`< 7 h`) or long (`> 9 h`). Adds `"Aim for an earlier bedtime tonight."` only after a short night or low REM on a night of `9 h` or less (never on a night over `9 h`, where a long duration thins REM percentage).
- **Known score jump (`tests/test_scores_jumps.py`).** Because a contributor enters once it has at least one minute, the first recorded minute of a stage adds that contributor's weight (for example, a 5-minute light-only record scores `35`; adding 1 minute of deep sleep makes it `50`).
- **Effect on Readiness.** The day's Sleep score contributes `25%` of the Readiness score (`docs/SCORES.md`). Neither the 7-night debt nor the 14-night Sleep balance ever enters Sleep, Readiness, or Activity.

## 3. Overnight heart rate nadir sentence

Phone only, under the overnight heart rate chart on the Last night card (`ios/RingDiaryCore/Sources/RingDiaryCore/OvernightHRCurve.swift`). Does not affect any score.

- Uses only heart rate readings inside the sleep record (`start <= t <= end`) within `30` to `180` bpm.
- Requires a sleep record of `3 h` to `16 h` with stages, at least **6 valid readings** total, and at least **2 readings in each third** of the night.
- Requires the chart's marked lowest reading to lie inside the sleep record, within `30` to `180` bpm, and match the lowest reading used by the sentence.
- **Steady night:** when `max - min <= 3 bpm` (and no inside-record reading exceeds `180` bpm), states the sleep window and the narrow bpm band.
- **Otherwise:** finds the earliest reading within `2 bpm` of the night's lowest and reports its clock time and third of the night (`first`, `middle`, or `last`).

## 4. Seven-night Sleep debt, regularity, and Tonight's bedtime

Phone only, shown inline on the Last night card (`ios/RingKit/Sources/RingScores/SleepBalance.swift` and `ios/RingDiaryCore/Sources/RingDiaryCore/TonightBedtime.swift`). Does not affect any score.

- **7-night sleep need.** Median start-to-end length (lower of the two middle values on even counts) of usable nights (`3 h` to `16 h`) in the 28 days before the last 7 days, clamped to `7 h` to `9 h`. Defaults to `8 h` when fewer than 7 prior nights exist.
- **7-night sleep debt.** Sum of `max(0, need - nightLength)` across usable nights in the last 7 days (including today's wake day). Requires at least **4 of 7 nights**. Extra sleep does not pay back debt in this summary. Bands: `0` = None, `< 2 h` = Low, `2 h` to `5 h` = Moderate, `> 5 h` = High.
- **Bedtime and wake regularity (`0` to `100`).** Over the same 4 to 7 nights, computes the population SD of bedtimes (minutes since noon, so `23:30` and `00:30` are 1 hour apart) and wake times (minutes since `18:00`), then averages the two (`spread`). Scores `100` at `<= 15 m`, `0` at `>= 90 m`, linear in between. Labels: `>= 85` Steady, `70` to `84` Fairly steady, `< 70` Irregular.
- **Tonight's bedtime (`TonightBedtime`).** On today's page only, once 4 nights exist and no morning body-signals rule fired: `wakeMinute - needMinutes` wrapped across midnight and rounded down to the nearest 5 minutes. Omitted if the morning note already advises your usual bedtime, or if another line advises an earlier night while this clock time is not earlier than last night's bedtime.

## 5. Two-week Sleep balance and chronobiology

Phone only, opened from the Last night card via **Sleep balance and body clock** (`ios/RingKit/Sources/RingScores/SleepDebtModel.swift`, `ios/RingDiaryCore/Sources/RingDiaryCore/SleepDebtWording.swift`, and `ios/RingDiary/RingDiary/SleepDebtDetailSheet.swift`). Never part of Sleep, Readiness, or Activity scores.

### 5.1 Fourteen-night recency-weighted ledger and half-credit payback

Lab studies of cumulative sleep restriction show shortfalls accumulate across two weeks and recover slowly and only partially on longer nights.

- **Window and weights.** Covers the **14 nights** ending on the chosen day:
  - **Nights 1 to 7 (most recent 7):** weight `1.0x` (counted in full).
  - **Nights 8 to 14 (earlier week):** weight `0.5x` (counted at half value).
- **Minimum coverage.** Shows a balance total once at least **5 of the 14 nights** AND at least **2 of the most recent 7 nights** have a usable sleep record (`3 h` to `16 h`), so a week with no ring wear never reads as "Caught up". Missing nights are skipped and never counted as zero sleep.
- **Per-night update (oldest to newest):**
  - Let `delta = inBedMinutes - needMinutes`.
  - **Short night (`delta < 0`):** adds `round(|delta| * weight)` minutes to shortfall (tracked separately as **acute** during the last 7 nights and **chronic** during nights 8 to 14).
  - **Long night (`delta > 0`):** repays prior carried shortfall at **half value (`0.5x`)** times the night's weight (`min(90, delta) * 0.5 * weight`, capped at `90 m` of surplus, i.e. at most `45 m` repayment in the recent week and `22.5 m` in nights 8 to 14), so one weekend lie-in cannot erase a full short week. During the recent 7 nights, payback reduces acute shortfall first and then carried chronic shortfall; during nights 8 to 14 it reduces chronic shortfall. Total shortfall never drops below `0` (no "banked" negative debt).
- **Bands (calm wording, no red or alarm colours):** `0` = Caught up (or "At updated target" when the automatic target moved down by `>= 10 m` over the past week), `1` to `119 m` = Slightly short, `120` to `299 m` = Moderate shortfall, `>= 300 m` = Larger shortfall.
- **Recovery nights estimate.** Rolls the actual 14-night ledger forward day-by-day, dropping the oldest night out of the window each evening while adding one `need + 30 m` night, until effective shortfall falls below `60 m` (capped at `14` nights).

### 5.2 Drift-resistant 12-week personal sleep need and manual target

A short 4-week rolling median can absorb a prolonged short-sleep stretch: sleeping `7 h` every night after an `8 h` habit shifts the 4-week median down to `7 h` around day 21 and resets reported debt to `0`.

`SleepDebtModel` protects against both baseline drift and sudden overnight cliffs in five steps:

1. **Disjoint 12-week lookback (`84` days, strictly before the 14-night window).** Reads only usable nights in days `14..<98` before the chosen day (never reading nights `0..<14`, so lengthening any night inside the evaluated 14-night window can never raise your target or increase shortfall in Automatic mode). Requires at least `7` prior nights; otherwise starts at `8 h` (`480 m`).
2. **Smooth trimmed center (interquartile mean).** Uses the rounded mean of the middle 50% of sorted prior lengths (`interquartileMeanInt`), which stays robust to extreme outlier nights while transitioning smoothly by ~1 to 2 minutes per day across multi-month schedule changes rather than dropping abruptly on a single night.
3. **Well-rested physiological anchor and weekend rebound.** Computes the median length of prior nights (`14..<98`) with strong overnight HRV or resting HR (`>= 7` nights, blending halfway upward when above the 12-week center), and tracks weekend vs. weekday rebound (`freeDayGapMinutes` strictly over `14..<98`, requiring `>= 4` weekend and `>= 6` weekday nights). If weekends run `>= 30 m` longer, the automatic anchor can lift toward `weekdayMedian + freeDayGap / 2` (capped at the weekend median) and the sheet shows a plain weekend-gap clue.
4. **Target-shift transparency and bounds.** Automatic need stays within **7 hours to 9 hours** (`420` to `540 m`). The engine also computes the previous week's automatic need (`21..<105`) to report `needShiftMinutes`: whenever the automatic target moved by `>= 10 m` over the past week, the sheet notes that baseline change separately from overnight recovery. Whenever the 14-night sheet's target differs by `>= 10 m` from the Last night card's 7-night 4-week target, the sheet explains both targets plainly.
5. **Optional manual target.** Users who know their own sleep need can pick a target from `7 h 00 m` to `9 h 00 m` in `15 m` steps (`SleepDebtPreferences.customNeedKey`, defaulting to `0` = Automatic per promise P4). Programmatic overrides clamp to `6 h` to `10 h` (`360` to `600 m`). Target changes persist only after recomputation succeeds; if a Bluetooth sync is running (`busy`), the picker stays aligned with the shown chart and retries automatically when sync completes.

### 5.3 Personal week comparison and 90-day recovery pattern

- **Past-week comparison (`PersonalWeekComparison`).** Evaluates the same two-week balance at weekly steps (`7, 14, ..., 84` days earlier). Once at least **8 prior weeks** have enough nights, compares today's balance against your own past weeks (for example, `"Higher than 10 of your last 12 weeks."`) instead of relying solely on fixed thresholds.
- **90-day recovery profile (`PersonalRecoveryProfile`).** Scans up to 90 prior days to learn how your own overnight readings behave during shortfall:
  - Compares mean overnight HRV (`%` difference) and mean resting HR (`bpm` difference) on higher-shortfall days (`>= 180 m`) against rested days (`< 90 m`), once at least `5` valid readings exist in each bucket.
  - Tracks completed recovery episodes (rising to `>= 150 m` shortfall, counting nights at or above sleep need until shortfall returns below `60 m`) to report your median observed recovery nights (`typicalRecoveryNights`, requiring at least `2` completed episodes).
  - Computes Pearson correlations between a combined overnight recovery z-score (HRV and inverted RHR, each needing `>= 14` readings) and (a) time in bed vs. (b) bedtime alignment with your circular mean midpoint (`>= 21` paired nights; correlation threshold `0.15`, labelled `both` when both meet `0.15` and lie within `0.08` of each other).

### 5.4 Circadian phase, social jetlag, and Tonight's Sleep Gate

Circadian alignment stays orthogonal to the shortfall sum so that sleeping longer never raises your shortfall total.

- **Nonparametric actigraphy (`L5` / `M10`).** Averages 24-hour hourly step profiles across the last 14 days (requiring at least 5 active days with recorded steps) to find:
  - **`L5` midpoint:** circular midpoint of the least-active 5 consecutive hours.
  - **`M10` midpoint:** circular midpoint of the most-active 10 consecutive hours.
  - **Relative Amplitude (`RA`):** `(M10 - L5) / (M10 + L5)` in `[0, 1]`.
- **Overnight HR nadir and biological mid-sleep anchor.** Computes the circular mean clock minute of the lowest valid overnight heart rate reading across the last 14 nights (`>= 4` nights). Combines `L5` midpoint and HR nadir (when both exist, weighted equally on the 24-hour circle; otherwise whichever is present, falling back to recent sleep midpoint) into `biologicalMidpointMinute`.
- **Social jetlag (Roenneberg).** Absolute circular difference between weekend (Saturday/Sunday wake day) and weekday sleep midpoints across the last **28 days** (`>= 4` weekday and `>= 2` weekend nights).
- **Tonight's Sleep Gate and Wake Maintenance Zone (WMZ) (today's page only).**
  - Shown only on today's page (past dates show historical circadian rhythm only, never offering "Tonight").
  - Estimates habitual sleep onset from the circular mean of recent bedtimes (`>= 4` nights, else `biologicalMidpoint - need / 2`), rounded to 5 minutes.
  - Marks the evening **Wake Maintenance Zone** from `habitualOnset - 180 m` to `habitualOnset - 60 m` (3 hours to 1 hour before habitual onset), the biological window of peak evening alertness when trying to go to bed much earlier often causes lying awake.
  - Advances tonight's suggested 30-minute sleep gate (`gateCenter - 15 m` to `gateCenter + 15 m`) gently by at most **30 minutes**: `0 m` when shortfall `< 60 m`, otherwise `min(30, max(15, (totalDebtMinutes / 60) * 5))` rounded to 5 minutes (`15 m` for `1` to `3 h`, `20 m` at `4 h`, `25 m` at `5 h`, `30 m` at `6 h` or more). Even at maximum advance (`30 m`), the gate starts at `habitualOnset - 45 m`, staying strictly clear of the Wake Maintenance Zone (`.. habitualOnset - 60 m`) across midnight.
  - When shortfall is `>= 90 m` and a biological midpoint exists, adds an optional early-afternoon rest window anchored around `biologicalMidpoint + 12 h` (kept inside `12:00` to `15:30` and ending at least `7` hours before `gateStart`).

### 5.5 Check-ins vs. overnight readings (Adaptation blindness)

During multi-night sleep restriction, people often stop feeling progressively sleepier even while overnight physiological markers shift (`SleepDebtModel.checkAdaptationBlindness`).

- Pairs the last **5 mornings** of local Morning Check-in entries (`morning-checkins.json`, mapped Poor = 1, Okay = 2, Good = 3, Great = 4; never read in sample mode) with the profile's shortfall and recent 3-night physiology shifts compared against your 28-day usual.
- Displays a calm wellness observation only when ALL four hold:
  1. Multi-night shortfall is at least `150 m` (`2 h 30 m`) across at least **3 distinct short nights** (each short by `>= 30 m`, with either `>= 2` in the last 7 nights or carried chronic shortfall `>= 45 m`), so a single short night never triggers a multi-night message.
  2. At least `3` of the last `5` mornings were rated Good or Great, with no Poor ratings.
  3. At least one objective overnight shift occurred over the last 3 nights: HRV `<= -8%`, resting HR `>= +2.0 bpm`, or overnight HR nadir delayed `>= 45 m`.
  4. Never diagnoses any condition, never names a medical outcome, and uses no alarm colours.

### 5.6 Anti-orthosomnia display controls

- **Words-only mode (`SleepDebtPreferences.wordsOnlyKey`, off by default).** Hides exact shortfall hours and minutes on the Sleep balance sheet, showing calm band wording and your own relative week history instead.
- **No red, no streaks, no alarms.** Uses the app's calm `Metric.sleep` / `Metric.sleepInk` palette and plain language (promise W1).

## 6. Other sleep summaries in Vilya

- **Weekdays vs. weekends** (Trends, `ios/RingDiaryCore/Sources/RingDiaryCore/WellnessInsights.swift`): compares nights ending Sat/Sun against Mon to Fri over the last 30 days (`>= 4` weekday and `>= 2` weekend usable nights). See [SCORES.md](SCORES.md#weekdays-vs-weekends-data-coverage-and-step-pace).
- **Weekly summary** (Trends, `WeekReview.swift`): averages asleep time (`light + deep + REM`), median bedtime/wake time, and 7-night regularity for the last full Monday-to-Sunday week against the 4 weeks before. See [SCORES.md](SCORES.md#weekly-summary).
- **Daily tags and Personal experiments** (`DailyTags.swift`, `PersonalExperiments.swift`): pairs each tagged day with the usable sleep record ending the next calendar morning, comparing time in bed and resting HR. See [SCORES.md](SCORES.md#daily-tags).
- **Morning note "your usual" sleep** (`reference/note_facts.py`, `NoteWording.swift`): median time in bed of the latest 14 usable nights in the 28 days before the day (unclamped, averaging the two middle values on even counts). Because it uses a different window and no `7 h` to `9 h` bounds, it can differ from Sleep balance's need estimate on the same day.

## 7. Sleep balance promises (verified by tests)

Checked automatically by `SleepDebtModelTests`, `SleepDebtHistoryTests`, and `SleepDebtWordingTests`:

1. **Never below zero:** shortfall is always `>= 0` minutes; extra sleep never creates negative banked debt.
2. **Missing nights are skipped:** a night with no usable sleep record is never treated as zero sleep.
3. **Longer sleep never increases shortfall:** increasing any night's time in bed never raises `totalDebtMinutes` (checked across randomized 14-night histories).
4. **No short-stretch baseline erasure:** a steady 21-to-28-day short stretch after an established longer habit does not reset automatic sleep need down to the short stretch.
5. **Outside every score:** Sleep balance and chronobiology never alter Sleep, Readiness, or Activity scores or golden fixtures.
6. **Calm wellness wording and off-by-default controls:** no medical or clinical terms, no em-dashes, no alarm colours, and both optional controls (custom sleep need and words-only mode) start at Automatic / off (promises W1 and P4).

## 8. Related documents and references

- [SCORES.md](SCORES.md): full formulas for Sleep, Readiness, Activity, normal ranges, and early-warning drift.
- [ACCURACY.md](ACCURACY.md): ring sensor limits and firmware stage caveats.
- [PROMISES.md](PROMISES.md): repository-wide invariants and automated tests.
- [IPHONE.md](IPHONE.md): where each screen and control lives in the iPhone app.

Scientific background consulted when choosing the model parameters (wellness estimates only; no ring measurement here has been lab-validated):

1. Van Dongen HPA, Maislin G, Mullington JM, Dinges DF. The cumulative cost of additional wakefulness: dose-response effects on neurobehavioral functions and sleep physiology from chronic sleep restriction and total sleep deprivation. *Sleep.* 2003;26(2):117-126.
2. Kitamura S, Katayose Y, Nakazaki K, et al. Estimating individual optimal sleep duration and potential sleep debt. *Sci Rep.* 2016;6:35812.
3. Klerman EB, Dijk DJ. Interindividual variation in sleep duration and its association with sleep debt in young adults. *Sleep.* 2005;28(10):1253-1263.
4. Ochab JK, Szwed J, Oles K, et al. Observing changes in human functioning during induced sleep deficiency and recovery periods. *PLoS One.* 2021;16(9):e0255771.
5. Depner CM, Melanson EL, Eckel RH, et al. Ad libitum weekend recovery sleep fails to prevent metabolic dysregulation during a repeating pattern of insufficient sleep and weekend recovery sleep. *Curr Biol.* 2019;29(6):957-967.
6. Windred DP, Burns AC, Lane JM, et al. Sleep regularity is a stronger predictor of mortality risk than sleep duration: a prospective cohort study. *Sleep.* 2024;47(1):zsad253.
7. Baron KG, Abbott S, Jao N, Manalo N, Mullen R. Orthosomnia: are some patients taking the quantified self too far? *J Clin Sleep Med.* 2017;13(2):351-354.
8. Roenneberg T, Wirz-Justice A, Merrow M. Life between clocks: daily temporal patterns of human chronotypes. *J Biol Rhythms.* 2003;18(1):80-90.
9. Van Someren EJW, Swaab DF, Colenda CC, Cohen W, McCall WV, Rosenquist PB. Bright light therapy: improved sensitivity to its effects on rest-activity rhythms in Alzheimer patients by application of nonparametric methods. *Chronobiol Int.* 1999;16(4):505-518.
10. Lavie P. Ultrashort sleep-waking schedule. III. 'Gates' and 'forbidden zones' for sleep. *Electroencephalogr Clin Neurophysiol.* 1986;63(5):414-425.
