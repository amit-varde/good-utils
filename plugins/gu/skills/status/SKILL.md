---
name: status
description: Read-only status of a repo and its submodules - branch, behind/ahead, uncommitted work, stashes, rebases in progress, locks, submodules needing attention - and what to do about each. Use for "/gu:status", "status of this repo", "what's uncommitted here", "am I behind", "check my submodules". Every repo under ~/work is /gu:status-all.
argument-hint: "[repo ...] [--no-fetch] [--all]"
---

# Repo status

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md` (scope: this repo, the named ones, or
`/gu:status-all` for every repo under `$WORK`). `gu` is this plugin's command (its `bin/` is on PATH).

1. Run `gu ws --fetch [repo...] | column -t -s'|'`. Use `allowed_domains: github.com`.
   Drop `--fetch` for `--no-fetch`, "quick" or "offline". Use `--all` to list every
   submodule (by default only those needing attention are shown); `--all-repos` is the scope
   flag `/gu:status-all` passes, and the two are different things.
2. Show the table, then **Needs attention**, most urgent first, each with its fix:

| Finding | Fix |
|---|---|
| `op` REBASE/MERGE, `MERGE_CONFLICT` | finish or abort (`git -C <repo> status`) |
| `FETCH_FAILED` | 401/403 -> /gu:auth; `CONNECT tunnel` -> re-run with github.com allowed |
| submodule `commits-on-no-remote` or dirty | push it from the submodule (/gu:push) before any `submodule update` |
| dirty/untracked, ahead, `no-upstream` | /gu:push (or leave it if intentional) |
| behind, default behind, `not-at-recorded-commit` | /gu:update |
| `UPSTREAM_GONE` | /gu:br branch cleanup |
| `LOCKED(level)` | informational; /gu:unlock to change |

3. End with one line, e.g. `4 clean and current; api 77 behind; infrastructure has 2 uncommitted files`.
   If the user clearly meant the whole tree ("all my repos", "everything"), say you are showing
   this repo and offer `/gu:status-all` in that same line.
