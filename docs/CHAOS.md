# The chaos loop

The chaos loop is a test that tries to break the phone's sync and saved data on purpose, then
checks that a short list of rules still holds. It runs a made-up ring (`FakeRing`, synthetic data
only) against the real sync engine and a real database file, many times over, with a fixed random
seed so every failure can be replayed.

The idea comes from running a service on a staging copy and attacking it for weeks before launch.
Raavu has no server, so the "service" here is the path from the ring to the screen: the Bluetooth
sync, the decoders, the database on the phone and the numbers on Today.

Test: `ios/RingKit/Tests/RingSyncTests/ChaosLoopTests.swift`.

## The rules

| # | Rule |
|---|---|
| C1 | A reading the phone has saved is never lost. A value replaced by a later sync is kept in `past_samples`, a replaced night in `past_sleep`. |
| C2 | Nothing is made up: every saved reading and night is one the ring really holds, and no reading a body cannot give is saved. |
| C3 | The database file is never damaged (`PRAGMA integrity_check`), also in the copy a killed app leaves behind. |
| C4 | Every sync ends in bounded time and lets go of the ring. |
| C5 | Ring safety: settings are never written, and the clock is set only after every history read came back whole (promise R2). |
| C6 | Today's numbers can always be worked out: no error, and every score is 0 to 100 or blank. |
| C7 | It heals: one plain sync after the trouble leaves every reading a never-troubled phone has. |

## The trouble

Before most syncs the loop picks one or more of these at random:

- **The ring:** drops the link partway through a reply; stops answering partway through; sends a
  packet whose checksum (or a frame whose CRC) is wrong; sends random bytes; sends the whole reply
  twice; answers with an error; sends packets nobody asked for in the middle of a reply; answers
  slowly but correctly; sends a big-data frame in the wrong order; cannot be reached at all.
- **The ring's firmware (round 2):** packets that pass every checksum but carry nonsense: heart
  rates of 0 to 3 and 240 to 255, HRV and stress of 255, SpO2 of 255 %, skin temperature of 45.5 °C,
  65,535 steps and 65 km in one quarter hour, a night whose stages add up to 17 times its length,
  and an activity slot dated 2099 inside an otherwise healthy reply.
- **The phone:** the app goes to the background (the sync is cancelled at a random request); the
  app is killed (the database files are copied as they are at that moment and opened as the next
  launch would open them); the app is closed and opened again between syncs.

Each round is a new phone with 2 to 6 troubled syncs, then one plain sync to check C7.

## Running it

CI runs 40 rounds (about 6 seconds). For a longer run:

```sh
CHAOS_ROUNDS=2000 CHAOS_SEED=99 swift test --package-path ios/RingKit \
  --filter RingSyncTests.ChaosLoopTests
```

A failure message names the round, the sync and the trouble picked, so the same seed replays it.

## What it found

| # | Date | Finding | Fix |
|---|---|---|---|
| 1 | 2026-12-15 | When the first packet of an activity reply (its header) was lost or damaged, the data packets were read without the header's calorie-scale flag, so calories were saved **ten times too small**, and they replaced the right values. They stayed wrong until a later whole sync of that day, and a day that had left the ring's 7-day window stayed wrong for good. Steps and distance were right. | A reply with no header now saves steps and distance but leaves calories out, so the stored calories stay as they were (`RingDecoder.steps`, `parsers.parse_steps`, DECODER-NOTES row 11). Tests: `ChaosLoopTests.test_finding1_…`, `tests/test_chaos_calories.py`. |

| 2 | 2026-12-15 | Readings no body can give were saved whenever the ring sent them with a right checksum: a heart rate of 1 (which could become the night's resting heart rate and move Readiness), SpO2 of 255 %, skin temperature of 45.5 °C (which could set off the early-warning nudge), 65,535 steps in 15 minutes, and a 17-hour night inside a 1-hour window. | An app filtering rule: saving now leaves out readings outside wide fixed ranges (heart rate 25 to 230 bpm, HRV 1 to 300 ms, stress 0 to 100, SpO2 50 to 100 %, skin temperature 20 to 42 °C, per 15 minutes at most 6,000 steps and 10 km) and nights whose stages add up to more than 24 hours or more than twice the night's length plus an hour. The ranges are the app's choice: the tests show which values are left out, not that every one of them is a firmware fault. The raw reply is still kept, so a re-parse can bring a reading back if a range is ever widened (`RingIngestor.plausible`, `ingest.PLAUSIBLE`). Tests: `ChaosLoopTests.test_finding2_…`, `tests/test_chaos_plausible.py`. |

**Stale past dates are quarantined too.** A slot dated 2099 is left out (ingest drops anything more
than a day in the future, and `test_futureDateSlot_…` checks it reaches raw storage first). A slot
dated 2001 (or any reading or night ending more than 30 days before the reply arrived) is excluded
from `samples` and `sleep_sessions` and quarantined in `past_samples` and `past_sleep` (`why = 'stale'`),
while the raw reply is kept verbatim (`test_pastDateSlot_reachesRawStorage_andIsQuarantined`, and
`.pastDate` runs in `ChaosTrouble.activeFaults`). An earlier version of this page said neither date
was saved before the 30-day limit existed: the test had put both odd packets where the first one
ended the reply, so the 2001 packet never reached ingest (found in Codex's review).

After the fixes, runs of 40 rounds (seed 20261215), 400 rounds (seed 7) and 2,000 rounds (seed 99),
2,440 rounds in all, each with 2 to 6 troubled syncs, then 300 rounds (seed 11) and 2,000 rounds
(seed 2026) with round 2's nonsense added, found nothing else: no lost reading, no
damaged file, no hung sync, no clock set after an incomplete pull and no broken Today.
