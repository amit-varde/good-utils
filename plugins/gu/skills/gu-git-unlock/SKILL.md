---
name: gu-git-unlock
description: >-
  Undo /gu-git-lock on a repo (any repo, not only under ~/work; every repo under ~/work is /gu-git-unlock-all) - restores the previous hooks, write access (keeping files that were already read-only) and group/other access. Use for "/gu-git-unlock", "unlock a repo", "unfreeze this repo", or when git says "gu-lock: ... is locked".
argument-hint: "[repo ...] [--status] [--recursive]"
---

# Unlock repos

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).

1. Run `gu unlock --status [repo...]` (`--all-repos` for the whole tree). Scope is the shared rule
   (CONVENTIONS.md): this repo, or the ones named; `/gu-git-unlock-all` is every repo under `$WORK`.
   If the user asked more broadly than one repo, show the LOCKED ones with level and reason and ask
   which to unlock (multiSelect) - a reason like a release freeze is often still current. If the
   repo in scope isn't locked, say so and stop.
2. Locked submodules under it: ask `Unlock submodules too` (`--recursive`) · `Only the top repo`.
3. Run `gu unlock <repo> [--recursive]`. On `(sandbox? ...)`, give the user the printed `! gu unlock ...`.
4. Verify with `gu lock --status` and `git -C <repo> status --short`, which should show no mode noise.
   Unlock restores `core.hooksPath`, write access, and the group/other permissions each path had
   before the lock. A `PARTIAL` repo (an interrupted lock, or a broken one from an earlier gu) unlocks the same way.
   Relay any `note:` about a lost `core.hooksPath`: the user has to set it again.
5. A `note: original permissions unknown` line means an older `gu` locked the repo and recorded
   nothing, so group/other access stays removed. Relay it, then ask `Leave it private`
   (recommended) · `Grant group/other read` (`chmod -R go+rX <repo>`, which also exposes private
   files such as `.env`).

If the lock state is gone but files are still read-only, offer `chmod -R u+w <repo>`,
and warn that it also makes intentionally read-only files writable.
