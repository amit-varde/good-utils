---
name: gu-git-br
description: Manage branches in a repo - list them by what can safely go, switch to one (creating a local tracking branch for a remote-only branch), create one from the default branch, and delete merged, squash-merged or gone branches locally and on the remote. Use for "/gu-git-br", "switch branch", "checkout the X branch", "create a branch", "new branch", "delete this branch", "delete merged branches", "clean up old branches", "prune gone branches", "which branches can I delete", "what branches do I have".
argument-hint: "[repo] [--list|--switch|--create|--delete] [branch]"
---

# Branches

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).
With a bare `/gu-git-br`, ask first: `List` · `Switch` · `Create` · `Delete` (also `--list`,
`--switch`, `--create`, `--delete`). Branches inside a worktree are `/gu-git-worktree`; this skill works
in a repo's own checkout. One repo at a time: listing or deleting across every repo under `$WORK` is
`/gu-git-br-all`.

## List

`gu br --list [repo] --all` (`gu branches` is the same command under its older name).
Summarize by kind in a few lines; don't paste the rows. What the kinds mean:

| Kind | Meaning |
|---|---|
| `LOCAL_MERGED` | its work is in the default branch; `-d` deletes it |
| `LOCAL_SQUASHED` | a merged PR, but the tip is not an ancestor (squash merge) |
| `LOCAL_GONE` | its remote branch was deleted. Often a merge, but **not proof** of one |
| `LOCAL_UNPUSHED` | commits that are on no remote. Show them before suggesting anything |
| `REMOTE_UNMERGED` | on origin, ahead of the base |
| `LOCAL_CURRENT`, `LOCAL_SYNCED`, `DEFAULT` | `--all` only: checked out here, in step with its upstream, the base |

`--all` also adds `where`: the worktree holding each branch. Read it before asking anything,
since it decides what `switch` and `delete` can do.

## Switch

`gu br --switch <branch> [repo]`. Uncommitted changes come along, as `git switch` does, so
there is nothing to ask about — relay the `note:` line. A remote-only branch becomes a local
branch tracking it; say so.

| When | Options (recommended first) |
|---|---|
| `REFUSED: ... checked out at <path>` | `Work in that worktree` (`cd <path>`) · `Create a branch here instead` · `Cancel` |
| `REFUSED: git would not switch` (git cannot carry the changes) | `Commit them first` (`/gu-git-push`) · `Work on it in a worktree` (`/gu-git-worktree`) · `Cancel` |
| `REFUSED: locked` | stop, point at `/gu-git-unlock` |
| `REFUSED: <OP> in progress` | stop, say which; never run `--continue` or `--abort` yourself |

Never offer to stash: the command does not, and `CONVENTIONS.md` forbids `stash drop`.

## Create

Ask the name only when the user didn't give one: three candidates in the repo's style
(`gu ctx` shows recent branch names) with `Write in` last — the same exception to
"don't add Other" that `/gu-git-worktree` makes. Then: `Create it here` · `Create it in a new
worktree` (hand off to `/gu-git-worktree add`; recommend this when the tree is dirty or the
user is mid-task) · `Just the branch, stay here` (`--no-switch`).

`gu br --create <branch> [repo] [--from REF]` starts from `origin/<default>` and does not
push, so say the branch is local only. Pushing is a separate yes → `/gu-git-push`.
`claude/*` is refused: Claude Code desktop sessions own that namespace. Only pass
`--claude` if the user asks for that name after hearing why.

## Delete

`gu br --list [repo]` first, then ask the scope: `Local only` · `Local and the remote` ·
`Just list them`. Then which ones (multiSelect, `LOCAL_MERGED` and `LOCAL_GONE` first).
Never pre-select `LOCAL_UNPUSHED`, and show `git log <default>..<branch>` before it.

`gu br --delete <branch>... [repo]`, plus `--remote --yes` for the remote half. It deletes a
branch only when the work is provably in the default branch, and keeps the rest. With
`--remote` that goes for origin's branch as well as the local one:

- `kept|<b>|unmerged|N commit(s) not in <base>` — relay it with the commits. `--force` only
  after an explicit yes that names that branch, and name its PR if it has one.
- `kept|<b>|remote-unmerged|origin/<b> is at <sha>, ...` — origin has commits that are not
  in the default branch, often someone else's; neither half was deleted. Relay the commits
  and say they are on origin. A yes to deleting the local branch does not cover them:
  `--force` needs its own yes. `Delete local only` (drop `--remote`) is the other option.
- `REFUSED|<b>|protected`, `|open-pr(#n)`, `|worktree`, `|current`, `|default` — no flag
  changes these. Say what would have to happen instead.
- `REFUSED|<b>|remote|local deleted (was <sha>), remote NOT deleted; ...` — half done: the local
  branch is gone, origin still has it. Say both halves, give origin's reason, and relay the
  `recover:` line; run it only if the user wants the local branch back. Once origin allows the
  delete, the same command removes the remote half.
- `REFUSED|<b>|remote|no local branch, remote NOT deleted; ...` — nothing changed.
- `REFUSED|<b>|remote|cannot read origin, ...` or `cannot fetch origin's commit` — nothing
  was deleted, and `--force` does not skip this. Give the reason.
- `recover:` after a `deleted` row — the command that puts the branch back on origin. Always
  relay it; run it only if the user asks.
- `NEEDS_USER:` — give the user the `! gu ...` line and continue from what they paste.

Deleting on the remote is outward-facing: confirm the final list, then pass `--yes`.

## Report

What moved, in two or three lines: the branch you are on now, how many were deleted and
kept, and what is left to decide. Hand off: push or commit → `/gu-git-push` · a pull request →
`/gu-gh-pr-create` · merge then clean up → `/gu-gh-merge` · worktrees → `/gu-git-worktree` ·
clone, fork, info, submodules → `/gu-gh-repo` · a locked repo → `/gu-git-unlock` · gh errors → `/gu-gh-login`.
