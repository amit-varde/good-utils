---
name: gu-wtf-ask
description: "Start a child session cut from this session's branch tip, for a side task that needs the work this session has already committed. The child gets its own worktree and branch named by naming.sh, commits on its own branch and never pushes. Use for /gu-wtf-ask, ask a child session, fork this session, branch off a helper session."
argument-hint: "<title of the child's task>"
disable-model-invocation: true
---

# Ask: a child session from this branch

Follow the "Session skills" section of `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. The user typed this skill, so starting the session is what they asked for;
no further yes is needed for the start itself.

## 1. Facts
- `git branch --show-current` is the parent branch. Empty (a detached HEAD): stop and say so; a child needs a branch to be cut from.
- `git status --porcelain` must be empty, because the child sees only what is committed. If it is not, AskUserQuestion:
  `Commit locally (Recommended)` (read the repo's guide for the commit style, commit, never push) · `Stop`.
- The task: the argument, or ask one plain line (`What should the child do?`).

## 2. Name
`"${CLAUDE_PLUGIN_ROOT}/scripts/naming.sh" slug "<title>"` gives the name (exit 1: ask for a title with letters or digits).
Then `"${CLAUDE_PLUGIN_ROOT}/scripts/wtf-state.sh" fork-check <name>`. Exit 1 prints the collision (a branch, a ref or
a worktree already has that name): show it and ask for another title. Nothing is overwritten.

## 3. Brief
Write it for someone who has not seen this conversation: the task, the files or area, what done looks like, the check
to run, and the facts they need from this session (decisions so far, files the parent is still changing and the child
must not touch). Report format: its branch, its commit SHAs, the check result. End the brief with
`commit on your own branch, never push`, then append the MODE GUARD paragraph verbatim as the last paragraph of the brief.

## 4. Start
Desktop session tools available: `start_session` with
- `initiation: "user_asked"`, `context: "fresh"`, `use_worktree: true`
- `source_branch: <the parent branch>`: the default base is the session's base branch, not its tip, so name the tip
- `branch_name: <name>`, `title: <name>`, `name: <name>` (that field takes 24 characters at most: omit it when the name is longer)
- `permission_mode: "default"`
- `prompt: <the brief>`, `background:` at least 80 characters (the overall goal and how this piece fits)

Otherwise print, for the user to run in a new terminal from this repo:
`claude --worktree <name> --name <name> --permission-mode manual`, and the brief to paste. Without the desktop app that
command cuts the worktree from the default branch, not from this branch: the first thing the child does is
`git merge <parent branch>` (a local merge in the same repository), and the brief says so.

## 5. Report
Call `get_session` on the child and give its real branch and worktree path (the app adds a prefix and a suffix to the
requested name). Say how it ends: it commits and reports, the parent merges its branch (`git merge <branch>`) after
asking, then `/gu-wtf-close <name>` archives it.

MODE GUARD. This session never switches itself, or any session it starts, to acceptEdits, auto or bypassPermissions unless the user has just said yes to an explicit AskUserQuestion that names the target mode. The app's approval card is a second gate, not a replacement for that question.
