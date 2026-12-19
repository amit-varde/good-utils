---
name: gu-gh-fork-sync-all
description: /gu-gh-fork-sync across every repo under ~/work - which of your forks are behind their original, which have commits to send back, and which have open sync or send PRs. Use for "/gu-gh-fork-sync-all", "status of all my forks", "which forks are behind", "what have I not sent upstream".
argument-hint: "[--fetch]"
---

# Fork status across every repo

Loop `gu fork --status <repo>` over every repo under `$WORK` (the first column of
`gu ws --all-repos`) and keep only the ones that are a fork or an original. One table: repo, role,
behind/ahead of the original, incoming and outgoing counts, open `sync/*` or `send/*` PRs, and
whether pushing to the original is still enabled (`push=ENABLED` needs `gu fork --wire <repo>`).

Then stop and ask which repo to act on. **Pull, send and take stay single-repo**: they branch, resolve
conflicts and open a PR, which needs one repo's full attention. Read
`${CLAUDE_PLUGIN_ROOT}/skills/gu-gh-fork-sync/SKILL.md` and follow it for the repo the user picks.
