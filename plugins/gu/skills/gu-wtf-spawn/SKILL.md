---
name: gu-wtf-spawn
description: "Start an independent session in its own worktree, cut from the default branch, in this repo or in another repo the user names. The name comes from naming.sh and is shared by the session, the worktree and the branch. Use for /gu-wtf-spawn, spawn a session, start a separate session for this task, hand this off to a new session."
argument-hint: "<title of the new session's task> [repo]"
---

# Spawn: an independent session

Follow the "Session skills" section of `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. Starting the session is what the user asked for, either by typing this skill or by saying yes to the question in `/gu-wtf-plan`.
Unlike `/gu-wtf-ask`, the new session does not see this branch: it starts from the default branch.

## 1. Where
`"${CLAUDE_PLUGIN_ROOT}/scripts/wtf-state.sh" cwd-kind`.
- `main`, `home`, `worktree`: this repo (a `worktree` new session is cut from the session's base branch, which
  normally is the default branch; say so when this session was itself started from another branch).
- `work` or `none`, or the user named another repo: AskUserQuestion which repo (up to 4 git repos under the work
  folder; `list_start_targets` lists the folders the desktop app can start in). Never guess. The repo is the `cwd` below.

## 2. Name
The task is the argument, or one plain line (`What should the new session do?`).
`"${CLAUDE_PLUGIN_ROOT}/scripts/naming.sh" slug "<title>"` gives the name (exit 1: ask for a title with letters or digits).
Then run `fork-check` inside the target repo: `cd <repo> && "${CLAUDE_PLUGIN_ROOT}/scripts/wtf-state.sh" fork-check <name>`.
Exit 1 prints the collision: show it and ask for another title.

## 3. Brief
The new session has not seen this conversation. Write the task, the repo and files, what done looks like, the check to
run and the decisions so far (the plan, when `/gu-wtf-plan` handed off to this skill). Ask it to commit on its own
branch and never push, unless the user said otherwise. Append the MODE GUARD paragraph verbatim as the last paragraph
of the brief.

## 4. Start
Desktop session tools available: `start_session` with
- `initiation: "user_asked"`, `context: "fresh"`, `use_worktree: true`, and NO `source_branch`
- `cwd: <the other repo>` only when it is not this project
- `branch_name: <name>`, `title: <name>`, `name: <name>` (that field takes 24 characters at most: omit it when the name is longer)
- `permission_mode: "default"`
- `prompt: <the brief>`, `background:` at least 80 characters

Otherwise run `"${CLAUDE_PLUGIN_ROOT}/scripts/spawn" "<title>" -n` from the repo (`-n` prints and runs nothing) and give the
user the line it prints, `claude --worktree <name> --name <name>`, to run in a new terminal; on a machine where the plugin is
enabled the same thing is `spawn "<title>"`. Add the brief to paste.

## 5. Report
`get_session` on the new session: its real branch and worktree path (the app adds a prefix and a suffix). It is independent:
nothing merges back automatically. `/gu-wtf-close <name>` archives it later.

MODE GUARD. This session never switches itself, or any session it starts, to acceptEdits, auto or bypassPermissions unless the user has just said yes to an explicit AskUserQuestion that names the target mode. The app's approval card is a second gate, not a replacement for that question.
