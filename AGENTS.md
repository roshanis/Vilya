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

## Content rules

- Never commit health data, databases, backups, exports or logs.
- Never commit device identifiers (ring MAC address, Bluetooth UUIDs,
  ring names), personal names, email addresses, home-folder paths,
  Apple team ids or API keys.
- Use only synthetic sample data in tests and screenshots.
- Do not change the order or bytes of commands sent to the ring without
  saying so plainly at the top of the pull request.
