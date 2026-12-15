# Rules for coding agents

These rules apply to every coding agent that works on this repository
(for example a coding assistant in an editor), except the one merger named below.
Agents working for outside contributors also follow CONTRIBUTING.md:
they work in the contributor's fork, and every commit is signed off.

## Never merge, never touch `main`

- Do **not** merge any pull request, yours or anyone else's. Not with the
  GitHub website, `gh pr merge`, the API, auto-merge, or a local
  `git merge` followed by a push.
- Do **not** push to `main`, force-push any branch, delete branches or
  tags, or create releases.
- Do **not** change repository settings, branch rules, secrets, deploy
  keys, collaborators, or anything under `.github/`.

Only Claude (Anthropic's coding agent, commits as
`Claude <noreply@anthropic.com>`) tests and merges pull requests here.

## What to do instead

1. Start a new branch from the latest `main`. Use a clear branch name.
2. Commit your change there and push only that branch.
3. Open a pull request against `main` and stop. Say in the description
   what you changed and how you tested it. Describe only what the code
   really does.
4. Leave the pull request open. Claude will review, test and merge it,
   or explain what needs to change.

## Every pull request: README and tests

This applies to every coding agent (Google Antigravity, Codex, Claude)
and to every pull request, however small:

- **Tests.** Add or update tests for everything the change adds or
  alters, so each new function is run by a test and the tests show it
  works. Test behaviour (what goes in, what comes out), not the source
  text. Run the whole suite before you open the pull request and say in
  the description what you ran.
- **README.** Update `README.md` when the change adds, removes or
  changes something a person can see or use. Add a `CHANGELOG.md` entry
  under "Unreleased", and update the page in `docs/` that describes the
  feature.

A pull request without these is sent back or reworked before it merges.

## Promises

`docs/PROMISES.md` lists the rules Vilya must always keep (for example
"every score is 0 to 100 or blank" and "the nudge never shows before 3
nights in a row"): scores, the nudge, ring safety, your data, privacy,
display and wording. `tests/test_promises.py`,
`tests/test_promises_fixed.py`, `tests/test_promises_safety.py` and the phone's
`Promise*Tests` (plus any phone test whose name starts with a promise, such as `test_D3_…`) check
them. A promise without a test yet is on the page's "Waiting for their
tests" line; a new feature adds its promise and its test.

- Never weaken, skip or delete a promise test to make a change pass.
- If a change really needs a promise to change, say so at the top of
  the pull request. It needs the repository owner's OK in a comment of
  their own, and `docs/PROMISES.md` and its tests change in the same
  pull request.
- After a deliberate change to `RingScores` (`Scores.swift` or `BodyDrift.swift`), run
  `swift test --package-path ios/RingKit` and confirm every `Promise*Tests` and
  `PromisePropertyTests` check passes.

## Cross-review before merge

No coding agent reviews its own pull request alone. Before Claude merges
any pull request into `main`, it must be reviewed by the other two
agents who did not author it:

| Authored by | Reviewed by |
|---|---|
| Google Antigravity | Codex and Claude |
| Codex | Google Antigravity and Claude |
| Claude | Google Antigravity and Codex |

- Each reviewer posts its findings as a comment on the pull request
  prefixed with `[Antigravity review]`, `[Codex review]`, or
  `[Claude review]`, covering correctness, privacy, tests, and any
  Bluetooth or design-rule impact.
- Only Claude merges into `main`, after both peer reviews are on the
  pull request (and any blocking findings are resolved or explicitly
  waived by the repository owner).
- When a reviewer agent does not answer, the pull request waits; only
  the repository owner may waive a missing review, in a comment of
  their own.

## Single Apple-platform Swift core (iPhone is the single BLE collector)

The iPhone app (`ios/RingDiary`) is the single Bluetooth collector for the ring.
`ios/RingKit` and `ios/RingDiaryCore` form the shared Swift core across Apple platforms
(and build and test natively on both Linux and macOS):

- **iPhone app (`ios/RingDiary` + `RingWidget`):** the only Bluetooth collector. Syncs the
  ring via `RingSync` (`RingGuard`-protected), stores raw replies first in SQLite, computes
  scores/trends/notes/reports on device, and writes opt-in encrypted backups.
- **macOS companion app (`macos/VilyaMac`):** lightweight native SwiftUI menu-bar and
  dashboard app built directly on `RingKit` + `RingDiaryCore` + `RingReport`. Strictly
  read-only against a user-chosen iPhone backups folder (with live folder watching) or
  local SQLite copy — never touches Bluetooth, never mutates the ring database, and has
  zero network code.
- **Local Swift CLI (`vilya-cli` in `ios/RingKit`):** offline command-line toolkit for
  inspecting summaries/nights, reparsing raw packets, add-only importing, verified backup
  snapshots, doctor report export, and synthetic demo database generation — no Bluetooth,
  no Python runtime dependencies.

The legacy Python stack (`reference/`, `./vilya`, golden generators `tools/make_*_golden.py`,
JSON goldens, and `PyMath.swift`) and the iPhone's dead `"Your Mac"` / `today.json` bridge
have been retired. `scripts/autosync_uninstall.sh` stays temporarily so Macs that installed
the legacy morning sync can uninstall it. Do not add a second Bluetooth collector on macOS
or re-introduce Python parity layers.

## Content rules

- Never commit health data, databases, backups, exports or logs.
- Never commit device identifiers (ring MAC address, Bluetooth UUIDs,
  ring names), personal names, email addresses, home-folder paths,
  Apple team ids or API keys.
- Use only synthetic sample data in tests and screenshots.
- Do not change the order or bytes of commands sent to the ring without
  saying so plainly at the top of the pull request.
