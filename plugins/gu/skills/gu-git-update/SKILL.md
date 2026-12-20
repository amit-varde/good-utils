---
name: gu-git-update
description: Safely update git repos - the current repo (any repo, not only under ~/work), named repos, or every repo under ~/work (--all, or /gu-git-update-all) - fetches, fast-forwards repos that are behind and not ahead (including a worktree whose local files already match the incoming commit) in one confirmed batch, then walks through real local edits, diverged, detached, gone-upstream or conflicting repos one at a time. Never forces, resets, discards real local edits, or pushes. With --to <branch> it also switches each repo to that branch before updating. Use for "/gu-git-update", "update this repo", "pull a repo", "update all my repos", "pull everything", "sync all repos", "switch to main and pull", "put every repo on main".
argument-hint: "[repo ...] [--to <branch>] [--recursive <depth>] [--dry-run]"
---

# Update repos

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).
This skill pulls and never pushes. Don't run builds or `setup.sh`.

**Which repos:** the shared scope rule (CONVENTIONS.md) - this repo, the ones named, or every repo
under `$WORK` via /gu-git-update-all, which adds `--all-repos` to the `gu ws` call. `--all` is still
accepted as its old spelling. The same logic without the walk-through is `gu update`.

**Submodule depth:** `--recursive <depth>` (or `-r <depth>`, `--depth=<depth>`) says how many
levels of submodules to update: `0` none, `1` each repo's own, `2` those plus theirs, `-1` every
level. The default is `0`, so a plain update is the superproject only. Pass the depth through to
every `gu update` call. A bare `--recursive` with no number is an error - ask, don't guess.
Submodules left over (below the depth, dirty, unpushed, conflicted, uninitialized) are never
touched and are always named.

**`--to <branch>`** (or "switch to X and update"): follow "Switching branches" below instead of
steps 1-3.

## Switching branches (`--to <branch>`)
1. **Plan (read-only):** `gu ws --fetch --plan [repo...]` (allowed_domains: github.com), then per repo
   `gu update --to <branch> <repo> --dry-run --no-fetch`. It prints
   `plan|<current>|<target>|exact|fallback|<dirty files>`, or a `REFUSED:` line (locked, operation in
   progress, branch held by a worktree or on several remotes). Skip refused repos, and any repo the
   plan marked `FETCH_FAILED`. Show `current -> target` per repo, with the count of uncommitted files
   that will come along.
2. **Missing branch** (`fallback` rows: the branch exists neither locally nor on a remote, and
   `<target>` is the default branch): ask before anything else - `Skip those repos (Recommended)` ·
   `Use their default branch` · `Cancel`. When every row is a fallback, say the name looks mistyped.
   Only a `-f`/`--force` from the user skips this question.
3. Ask once: `Switch and update` · `Let me pick` (multiSelect) · `Dry run - stop` (always stop here
   for `--dry-run`).
4. Per repo: `gu update --to <branch> <repo> --recursive <depth> --no-fetch`, with depth `-1` unless
   the user gave one, so clean submodules follow the new branch. Add `-f` only to fallback rows the
   user accepted. Read the result: `updated:` / `current:` done; `not updated:` the repo is on the new
   branch but diverged, has no upstream, or has an edit in the way (offer step 3 below); `REFUSED:`
   it did not move; `NEEDS_USER:` give the user the printed `!` command.
5. Report as in step 5, plus each printed `back:` command (how to return to the previous branch).

Uncommitted changes are carried across and never stashed. Running the same command again is safe:
repos already switched are only updated.

## 1. Plan (read-only)
`gu ws --fetch --plan [repo...] | column -t -s'|'` (allowed_domains: github.com). The last two columns are the bucket and the depth. The depth is how many submodule levels that row's update moves (`0` none, `-1` every level). Do not reclassify a bucket by running git; the plan already decided.

| Bucket | Meaning | Action |
|---|---|---|
| CURRENT | nothing incoming | none (mention dirty files and `no-upstream` branches) |
| FF | behind, not ahead; clean, or every local change already matches the incoming commit | `gu update --ff <repo> --recursive <depth>` |
| DEFAULT | feature branch is current, local default is behind | `gu update --default <repo> --recursive <depth>` |
| DECIDE | local edits that are not already the incoming commit, diverged, detached, `UPSTREAM_GONE`, default ahead, submodule work | step 3 |
| BLOCKED | `FETCH_FAILED`, or an operation in progress | step 3 |
| LOCKED | locked by /gu-git-lock | skip; mention /gu-git-unlock |

Show the buckets in a few lines. Ask once: `Run the FF and DEFAULT updates now` ·
`Let me pick` (multiSelect) · `Dry run - stop` (always stop here for `--dry-run`).

Pass each row's depth column on every `gu update` in steps 2 and 3. A `--recursive <depth>` the user
already gave overrides that column for every row. Do not ask for a depth the plan already chose, and
do not drop the column: a fast-forward with drift and no depth leaves the submodules where they are.

## 2. Batch
Run `gu update ...` per repo (with the depth flag from step 1) and read its result line:
- `updated:` done (plus any `submodules updated:` line).
- `REFUSED:` the repo moves to DECIDE.
- `NEEDS_USER:` the sandbox can't write some incoming files (often `.claude/`). Nothing
  was changed; give the user the printed `!` command.
- `CONFLICT:` go to step 4.
- `SUBMODULE_NEEDS_DECISION:` ask: `Leave it` · `Stash in the submodule, then update` · `Show the difference`.
- `submodules skipped:` / `submodules uninitialized:` nothing was changed there. Name them in
  step 5; offer a deeper `--recursive <depth>` (or `/gu-gh-repo --submodules` for the uninitialized
  ones) rather than rerunning on your own.
- `SUBMODULE_FAILED:` the superproject did update, that submodule did not. Say which, show
  `git -C <submodule> status`, and ask before retrying; never force it.

## 3. Per-repo decisions (one repo at a time; state the facts in each question)
- **Dirty and behind:** check overlap with `comm -12 <(git -C R diff --name-only | sort) <(git -C R diff --name-only HEAD @{u} | sort)`.
  No overlap: `Stash, pull, restore` (`gu update --stash-pull R`) · `Commit first (/gu-git-push)` · `Skip`.
  Overlap: recommend `Skip`.
- **Diverged:** show `git log --oneline @{u}..HEAD` and `HEAD..@{u}`. Options: `Rebase` (`gu update --stash-pull R --rebase`,
  or `git -C R pull --rebase` if clean) · `Merge` (`git -C R pull --no-rebase`) · `Skip`. Print `git rev-parse HEAD` first as the undo point.
- **Ahead only:** `Leave it` · `Push with /gu-git-push`.
- **Default ahead of origin:** show the commits. `Leave it` · `Move them to a new branch` · `/gu-git-push`.
- **Detached:** `Leave it` · `Switch to <default> and fast-forward` (only if clean and contained in a branch) · `Create a branch here`.
- **Upstream gone:** if `gh pr list --head <b> --state merged` shows it was merged: `Switch to <default> and update; keep the branch` · `Leave it` · `/gu-git-br cleanup`.
- **Blocked:** `FETCH_FAILED` -> `Skip` · `Fix (/gu-gh-login), then retry`. Operation in progress -> `Skip, I'll finish it` · `Help me finish` · `Abort it`.

## 4. Conflicts
Show `git -C R status --short` and the hunks. Propose a resolution per file (for generated files,
regenerate them instead of merging by hand). Options: `Apply proposed` · `Keep mine` · `Take theirs` · `Abort`
(`git rebase --abort` / `merge --abort`). Then `git add`, and `--continue` or commit. Drop a
`gu-update` stash only after the user confirms the result. Never leave a repo mid-rebase without saying so.

## 5. Report
Re-run `gu ws --plan` with the same scope. Show a before/after table, then any stashes left, skipped repos and why, unpushed commits (/gu-git-push),
and the undo SHAs for rebased or merged repos. Name every submodule left behind with the reason
(below the depth, dirty, unpushed, uninitialized, failed) and the one depth or skill that moves it.
