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
| C2 | Nothing is made up: every saved reading and night is one the ring really holds. |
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

After the fix, runs of 40 rounds (seed 20261215), 400 rounds (seed 7) and 2,000 rounds (seed 99),
2,440 rounds in all, each with 2 to 6 troubled syncs, found nothing else: no lost reading, no
damaged file, no hung sync, no clock set after an incomplete pull and no broken Today.
