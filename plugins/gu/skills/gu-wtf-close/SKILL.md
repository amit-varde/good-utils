---
name: gu-wtf-close
description: "Close a child or spawned session safely - refuse while it is working or waiting for input, stop and list what would be lost when it has uncommitted or unpushed unmerged work, otherwise archive the session and, after one question, remove its worktree and delete its branch. Use for /gu-wtf-close, close that session, archive the child, clean up a finished session."
argument-hint: "[session name]"
---

# Close a session

Follow the "Session skills" section of `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. Closing is what the user asked for, either by typing this skill or by saying yes in `/gu-wtf-plan` to closing its children; each
destructive step below still has its own question. Nothing is removed that git or GitHub cannot show is safe.

## 1. Find the session
Desktop session tools available: `list_sessions` with `linked: true` (this session's family), match the argument against
`name` and title; none given: AskUserQuestion with up to 4 of them, most recently active first. `get_session` on the
match gives its `state`, its real **branch** and its **worktree path** (the app adds a prefix and a suffix to the
requested name, so never use the name for either).

Without the desktop tools there is no session to archive: take the argument as a branch name (or a worktree path), skip
step 3 and say so.

- `working` or `needs_input`: refuse, say what it is doing or waiting for, and stop. Never stop a session to make it close.
- This session's own folder is inside that worktree: refuse, and say to run it from another folder.

## 2. Is it safe
The parent branch is `git branch --show-current` when this session runs in a linked worktree; otherwise there is no parent.
Run both:
- `"${CLAUDE_PLUGIN_ROOT}/scripts/wtf-state.sh" close-check <branch|path> --into <parent branch>` (drop `--into` with no parent).
  It prints `branch`, `worktree`, `dirty`, `upstream`, `ahead`, `default`, `merged`, `merged-into`. Exit 0: safe. Exit 1:
  dirty, or work neither merged nor pushed. Exit 2: unknown branch, so ask the user for the right one.
- `gh pr list --head <branch> --state all --json number,state,mergedAt,headRefOid`. `gh` needs `github.com` and
  `api.github.com` in `allowed_domains`. When it is unreachable, say so and treat the branch as not merged unless
  `close-check` says `merged`.

**Not safe**: stop. List exactly what would be lost: the dirty files (`git -C <path> status --short`), the commits
neither merged nor pushed (`git log <default>..<branch> --oneline`), and say how to keep them (commit, merge the branch
into the parent, or push after the user's yes). Close nothing.

## 3. Archive
Safe: `archive_session` for the session (the app asks the user itself). It stops the session, and the app may remove the
worktree as well: check afterwards whether the worktree path still exists (`git worktree list`). Without desktop tools,
skip this step.

## 4. Remove (only when merged)
The branch counts as merged when `close-check` says `merged` or gives a `merged-into`, or when a PR for it is `MERGED`
and its `headRefOid` equals the branch tip (`git rev-parse <branch>`). Anything else (including an open PR, or work that
is only pushed): keep the worktree and the branch, say so, and stop.

When merged, ONE AskUserQuestion: `Remove the worktree and delete the branch (Recommended)` · `Keep them`. The description
names every step it will run, in order:
1. `git worktree remove <path>`, never `--force` (it refuses a dirty worktree, and that is the answer). Skip it when step 3
   already removed the folder.
2. Delete the local branch from the main checkout or the parent's worktree:
   - merged by a squash merge (a `MERGED` PR, not an ancestor of the default branch): `git branch -D <branch>`, only when
     the PR's `headRefOid` equals the local tip, and the question says `-D` and why it is safe;
   - otherwise `git branch -d <branch>`. If git refuses, keep the branch and report why. Never any other force.
3. Delete the branch on the remote, `git push <remote> --delete <branch>`, only when `close-check` shows an `upstream`
   and the remote branch still exists; the question names the remote deletion. A branch with no upstream (every child
   session's branch, since children never push) has no remote part: say it was skipped.

The sandbox blocks `git worktree remove` (it writes under `.git/worktrees`) and cannot push over SSH: when a command
fails for that reason, give the user the exact command to run outside the sandbox with their approval, and continue from
what they report.

## 5. Report
One table: session, branch, worktree path, what was archived, removed, deleted locally and on the remote, and what was
kept and why.
