---
name: gu-git-lock
description: Lock a repo against accidental changes (any repo, not only under ~/work; every repo under ~/work is /gu-git-lock-all) - blocks commits, branch switches, resets, pulls, stashes and pushes (even --no-verify) while fetch still works; optionally makes tracked files read-only; drops group/other access. Undo with /gu-git-unlock. Use for "/gu-git-lock", "lock a repo", "freeze this repo", "make a repo read-only", "which repos are locked".
argument-hint: "[repo ...] [--status] [--level git|files|full] [--recursive] [--reason TEXT]"
---

# Lock repos

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).

| Level | Blocks | Still allowed |
|---|---|---|
| `git` (default) | commit, branch create/switch/delete, reset, merge, pull, rebase, stash, tag, push | fetch, builds, editing files |
| `files` | editing, creating or deleting tracked files (so also `reset --hard`, `checkout --`, `clean`) and in-tree build outputs | git ref changes |
| `full` | both | fetch, reading |

Every level also runs `chmod -R go-rwx`. That is mode 700 without touching
the execute bits, because literal 700/755 would show every file as a mode change in git.
`git` alone does not protect uncommitted edits from `reset --hard`, `checkout -- f` or `clean`.
Repo hooks are off while a repo is locked.

1. `gu lock --status [repo...]` shows the current state (`--all-repos` for the whole tree; `gu locks`
   is the same report). If the user only asked which repos are locked, show it and stop.
   `PARTIAL` means a lock was interrupted, or a broken one from an earlier gu that blocks nothing (the reason column says which): ask `Finish locking` (`gu lock <repo>`) · `Undo it`
   (`gu unlock <repo>`).
   The repo to lock is the shared scope rule (CONVENTIONS.md): this repo, or the ones named.
   `/gu-git-lock-all` is every repo under `$WORK`.
2. `gu ctx <repo> --no-gh` shows dirty files, any operation in progress and submodules.
3. Ask only what the arguments leave open:
   - Level: recommend `full` if the repo is dirty or the user said "read-only". Warn
     that `files`/`full` break in-tree builds (EDA repos).
   - `Include submodules` (`--recursive`) when any are initialized.
   - The reason, in the user's words.
4. Freezing a repo is not something to do by accident, so confirm first even when the arguments
   leave nothing open: name the repo, the level, what it blocks and the reason, and get an explicit
   yes. Then run `gu lock [repo] --level L [--recursive] --reason "..."`. On `(sandbox? ...)`,
   nothing was changed; give the user the printed `! gu lock ...` command.
5. Verify with `gu lock --status`. Report the level, what's blocked, and "undo: /gu-git-unlock <repo>".
