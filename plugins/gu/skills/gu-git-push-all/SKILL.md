---
name: gu-git-push-all
description: /gu-git-push across every repo under ~/work - find the repos with uncommitted or unpushed work and take them one at a time, committing and pushing each to the right branch. Use for "/gu-git-push-all", "commit and push everything", "push all my repos", "what have I not pushed anywhere".
argument-hint: "[commit message]"
---

# Commit and push across every repo

Start read-only: `gu ws --all-repos`. The repos that need anything are the ones with `dirty`,
`untracked`, an `ahead` count, `no-upstream` or submodule `commits-on-no-remote`. Show that short
list first, with what each needs, and say which repos are already current.

Then run the /gu-git-push skill **per repo, one at a time**: read `${CLAUDE_PLUGIN_ROOT}/skills/gu-git-push/SKILL.md` and
follow it with `gu push --dry-run <repo>`. Pushing is outward-facing, so there is no batch yes:
each repo gets its own change list, message and confirmation. Submodules go before their parent.

The one batch form is `-f`, and only when the user asks for it: then run
`gu push -f --message "<that repo's message>" <repo>` per repo without asking, and report each
result. `-f` writes no message, so each repo still needs its own; and it passes no refusal, so
a locked repo, a protected branch, a secret or an unpushed submodule still stops that repo.

Ask up front which repos to walk (multiSelect, most-changed first) rather than starting the loop.
Skip `LOCKED` repos and say so. If a repo stops the walk (conflict, protected branch, auth), report
it and carry on with the rest; list what was left at the end.
