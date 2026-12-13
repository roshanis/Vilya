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

`docs/PROMISES.md` lists the rules the scores and the early-warning
nudge must always keep (for example "every score is 0 to 100 or blank"
and "the nudge never shows before 3 nights in a row").
`tests/test_promises.py`, `tests/test_promises_fixed.py` and the phone's
`PromiseGoldenTests` check them.

- Never weaken, skip or delete a promise test to make a change pass.
- If a change really needs a promise to change, say so at the top of
  the pull request. It needs the repository owner's OK in a comment of
  their own, and `docs/PROMISES.md` and its tests change in the same
  pull request.
- After a deliberate change to `mac/scores.py` or `mac/body_drift.py`, run
  `tools/make_promise_golden.py` and check the phone's copy gives the
  same numbers.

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

## Content rules

- Never commit health data, databases, backups, exports or logs.
- Never commit device identifiers (ring MAC address, Bluetooth UUIDs,
  ring names), personal names, email addresses, home-folder paths,
  Apple team ids or API keys.
- Use only synthetic sample data in tests and screenshots.
- Do not change the order or bytes of commands sent to the ring without
  saying so plainly at the top of the pull request.
