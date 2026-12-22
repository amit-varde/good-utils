---
name: gu-wtf-implement
description: "Implement a plan document with parallel child sessions and subagents, run by a coordination session, with a live tree of steps, time and estimated cost, and the assumptions listed at the end. Only you start it: /gu-wtf-implement [plan.md]."
argument-hint: "[plan.md]"
disable-model-invocation: true
---

# Implement a plan

Follow the "Session skills" section of `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. Keep messages short: the tree and
one line per event. The progress script, written `progress` below, is
`python3 "${CLAUDE_PLUGIN_ROOT}/scripts/implement-progress.py"`. `<name>` is
`"${CLAUDE_PLUGIN_ROOT}/scripts/naming.sh" slug "<plan file name without .md>"`.

## When to ask
Typing this skill is the request to build the plan and to start the child sessions and subagents it needs. Work without
stopping. Ask only before:
- anything outside the repo: a push, a pull request or other GitHub write, an install, a deploy, a message, a write
  outside the repo and its worktrees;
- deleting any file, branch or worktree, including a deletion the plan calls for;
- a change that breaks backward compatibility;
- the hard stops of CONVENTIONS.md (a secret, a locked repo, a conflict you cannot resolve from the plan).

For every other open choice, take the option you would recommend and record it at once:
`progress assume <name> "<what you assumed and why>"`. Keep working on the other steps while a question is open.

## 1. Find the plan
Use the argument. Without one, recommend the plan written or discussed in this session; failing that, the newest `.md`
in the project's `plansDirectory` (else `plans/`). Confirm with one AskUserQuestion, header `Plan`. No plan found: say so
and stop.

## 2. Workspace
`"${CLAUDE_PLUGIN_ROOT}/scripts/wtf-state.sh" cwd-kind`. In a `worktree`, build there. In `main` or `home`, `EnterWorktree`
with `name: <name>`. In `work` or `none`, ask which repo. Commit the plan if it is uncommitted and inside the repo, so
children can read it.

## 3. Coordination session
Skip when this session's title already starts with the prefix from
`"${CLAUDE_PLUGIN_ROOT}/scripts/wtf-conf.sh" get implement_title_prefix`. Otherwise the coordinator is a fork of this
conversation titled `<prefix><name>` (`implementation - <name>` as shipped):
- Desktop session tools: `start_session` with `initiation: "user_asked"`, `context: "fork"`, `title` as above,
  `use_worktree: false` (it takes over this worktree; this session stops writing), `permission_mode: "default"`, and a
  brief that says: you are the coordinator for `<plan path>`; read
  `${CLAUDE_PLUGIN_ROOT}/skills/gu-wtf-implement/SKILL.md` and follow it from step 4 (this skill is user-only, so it
  cannot be invoked by name there). End the brief with the MODE GUARD paragraph. Link the session and stop.
- Otherwise ask the user to type `/fork /gu-wtf-implement <plan path>`, then `/rename <prefix><name>` in the fork.
  A skill cannot type them. If the user declines, this session coordinates.

## 4. Break down
Read the plan. List its steps, what each needs from another, and the files each owns. Then:
`progress init <name> --plan <path> "<step 1>" "<step 2>" ...`
When it prints `resume:`, this is a restart: run `progress resume <name>` and `progress show <name>`, check each
`running` step against git and its session, and continue. Never redo a `done` step.

## 5. Build in waves
A wave is every pending step whose needs are done. Steps that share a file are never in one wave.
- A large step: a child session, at most `max_fan_out` at once (`wtf-conf.sh`), started as in step 7 of
  `gu-wtf-plan` (named, `fork-check`ed, cut from this branch, commits and never pushes). No question first: print one
  table of name, step and files.
- A small or read-only step: a subagent with an explicit `model`; give a writing subagent `isolation: "worktree"`.
- A child may use subagents of its own. It does not start further sessions.
- Without desktop session tools, use subagents only.
Record every change as it happens, then print the tree:
`progress step <name> <n> running|done|failed|blocked --detail "<one line>"`
`progress session <name> <key> running|done --step <n> --title <title> --kind session|agent --id <session id>`
`progress show <name> --cost-id "$CLAUDE_CODE_SESSION_ID"`
Show it after each start and finish, and whenever the user asks. Paste it in a code block. Cost is an estimate at API
list price and needs `gu spend setup` once; `$?` means unknown, never guess a figure.

A step that fails twice is `blocked`: record why, carry on with the steps that do not need it, report it at the end.

**Usage limit ("Current session").** Run `progress pause <name> "usage limit, resets <time>"`. With `CronCreate`,
schedule one run a few minutes after the reset whose prompt says to read this skill file and resume; without it, say when to type `continue`. After
the reset, `progress resume <name>` and message each stopped child `continue`. Do not retry before the reset. A limit
that stops this session first loses nothing recorded: run the skill again and step 4 resumes.

## 6. Merge
When a child reports, check `git diff <this branch>...<child branch>` stays inside its files, then `git merge` it (a
real merge, not a squash). A conflict the plan cannot settle is a question.

## 7. Review
One review subagent (`model: "opus"`) over the whole diff against the plan. Fix what it finds.

## 8. Verify
Run the plan's final check and the repo's tests and linters, and read the output. Report failures as they are.

## 9. Report
In this order: the final tree; `progress assumptions <name>` as a list; blocked or skipped steps; test results. Then
ask about what was held back: push and pull request (`/gu-gh-pr-create`), and closing the children
(`/gu-wtf-close`, which removes worktrees).

**State left behind.** Commits on this branch and the children's branches, nothing pushed; the record
`<git common dir>/gu-implement/<name>.json`, which only this session writes. Permission modes stay `default`, so the
app may still prompt for a command; that is not this skill's question.

MODE GUARD. This session never switches itself, or any session it starts, to acceptEdits, auto or bypassPermissions unless the user has just said yes to an explicit AskUserQuestion that names the target mode. The app's approval card is a second gate, not a replacement for that question.
