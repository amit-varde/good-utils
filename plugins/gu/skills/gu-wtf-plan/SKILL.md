---
name: gu-wtf-plan
description: "Start a Claude Code session by naming it first - ask for one name for the session, its worktree and its branch, plan in rounds of questions, then build in the right place for where the session started (a worktree for a repo, a worktree or a short-lived branch for a home repo, a hand-off for a work folder), fanning independent steps out to child sessions. Use at the start of every session, when a SessionStart message says to run it, for /gu-wtf-plan, new session, name this session, plan this, plan then build, and whenever the user prefers to say plan instead of start."
argument-hint: "[task words]"
---

# Start a session

Follow the "Session skills" section of `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. Stay in plan mode until the user says a start
phrase (step 5). Never compose a slug by hand: `naming.sh` does it every time.

## 1. Where am I
`"${CLAUDE_PLUGIN_ROOT}/scripts/wtf-state.sh" cwd-kind` prints one word; the SessionStart message gave the same
word, but re-check, because the folder may have changed.

| Kind | Meaning | Build step |
|---|---|---|
| `work` | the work folder itself, not a repo | 6c: hand off |
| `home` | the main checkout of a home repo (it has a home marker file) | 6b: ask, a worktree or a short-lived branch in place |
| `main` | the main checkout of any other repo | 6a: `EnterWorktree` |
| `worktree` | a linked worktree | 6d: build here |
| `none` | neither a work folder nor a repo | say so, ask in plain words where to work, and stop until answered. Never guess. |

## 2. Name (always, before anything else)
Take the task words from the user's message or this skill's argument. With none, ask one plain line first
(`What are you working on?`).

1. Write two or three titles from those words: the 2 to 4 most telling words, and a fuller phrase. Run
   `"${CLAUDE_PLUGIN_ROOT}/scripts/naming.sh" slug "<title>"` for each. Drop a failure (exit 1) and a duplicate.
2. In a worktree whose branch already passes `"${CLAUDE_PLUGIN_ROOT}/scripts/naming.sh" check <branch>`, offer that
   branch first as `Keep <branch>`.
3. AskUserQuestion, header `Name`: **What would you like to name this claude session?** One option per slug,
   recommended first. Each description says: the session title, the worktree and the branch all become this name.
   If the user types their own text, run `naming.sh slug` on it again, and say in one line when the result differs.
4. Free? In `main` and `home` always, and in a `worktree` when the branch is not already the name, run
   `"${CLAUDE_PLUGIN_ROOT}/scripts/wtf-state.sh" fork-check <name>`. Exit 1 prints the colliding branch, ref or
   worktree: show it and go back to question 3. Creating over an existing branch would silently reuse someone's work.

## 3. Title
Desktop session tools available: `set_session_title` with `session_id: "self"` and `title: <name>`.
Otherwise tell the user to type `/rename <name>` (a built-in command; a skill cannot run it).

## 4. Rename the branch (worktree only)
Skip when the branch already equals the name. Run it from the worktree with
`git branch -m <name>`: local only, and the folder keeps its old name.
- A branch with an app prefix (it contains `/`, for example `claude/...`) belongs to a desktop worktree the app
  tracks. Ask first: `Keep the branch, rename only the title (Recommended)` · `Rename the branch too`.
- Never rename a remote branch and never push. Ask before ANY remote change. If the branch already has an
  upstream (`git rev-parse --abbrev-ref @{u}`) or an open PR (`gh pr list --head <branch>`), say in the question
  that a local rename splits the branch from its PR and that deleting a PR's head branch on the remote closes the PR.
- The sandbox can block this rename; if git says it cannot write under `.git/worktrees`, give the user the exact
  command to run outside it.

## 5. Plan in rounds
Stay in plan mode. Grill the user in rounds: each round is one AskUserQuestion batch (up to 4 questions) of open
questions, options with the recommended one first, each description saying what it changes. Look facts up yourself
with the filesystem, git and gh; bring the user only decisions. Write the plan to `<name>.md` in the plans
directory the project's `plansDirectory` setting names (follow the project's own plan format when it has one).
Keep going until the user says a start phrase: `start building`, `build it`, `go build`, `exit plan mode`,
`go ahead` or `start`, or the one legacy phrase from the old flow, which is the single line of
`${CLAUDE_PLUGIN_ROOT}/config/legacy-start-phrase.txt` (read it once; when the file is missing, ignore this).
Accept the legacy phrase silently and never write it to the user. Never ask whether to leave plan mode.

On a start phrase, call ExitPlanMode only to present the finished plan. If the session is not in plan mode, skip it.

## 6. Build, by kind
a. **main**: `EnterWorktree` with `name: <name>`. The plugin's hook creates `.claude/worktrees/<name>` on branch
   `<name>`. Then `git branch --show-current`: when it is not `<name>` (the hook did not run), treat it as a
   `worktree` and do step 4.
b. **home**: a home repo may use a worktree or a short-lived branch in place; the user chooses. A branch in place
   needs `git status --porcelain` to be empty and `git branch --show-current` to be the default branch
   (`git symbolic-ref --short refs/remotes/origin/HEAD` gives `origin/<default>`). When either is wrong, say which,
   offer no choice, and do step 6a (a worktree leaves the checkout as it is). Otherwise AskUserQuestion, header
   `Where`: **Where should this session build?** Options: `Branch in place` (creates `<name>` in this checkout; no
   other session may write here meanwhile) and `Worktree` (creates `.claude/worktrees/<name>` on branch `<name>`;
   the checkout stays free for other sessions). Recommend `Branch in place`, unless the desktop `list_sessions`
   tool shows another session running in this checkout: then recommend `Worktree`. Say in each description what
   it changes.
   - `Worktree`: do step 6a.
   - `Branch in place`: `git fetch` the remote, `git merge --ff-only origin/<default>` (skip it when it is not a
     fast-forward, and say so), and `git switch -c <name>`. Local only; push later through the user's PR flow.
c. **work**: AskUserQuestion which repo (the git repos under the work folder, up to 4, recommended first), then
   run the `gu:gu-wtf-spawn` skill with `<name>` and that repo. That skill writes the child's brief from this plan.
   Do not build in the work folder.
d. **worktree**: build here.

Before any commit, read the repo's own guide (`AGENTS.md`, `CLAUDE.md`, `CONTRIBUTING.md`) and follow its commit
style; add the attribution trailer your instructions require.

## 7. Fan out (a worktree only, after step 6)
When two or more plan steps are independent (they share no files and no results), at most `max_fan_out`
(`${CLAUDE_PLUGIN_ROOT}/config/wtf.yaml`, 4 as shipped; group the rest into the parent), and the desktop session
tools are available (otherwise build every step here, and say `/gu-wtf-ask` can start one child by command):

1. Commit the parent's work (`git status --porcelain` must be empty afterwards). Do not push.
2. For each child `n` (from 1) and its step label, `"${CLAUDE_PLUGIN_ROOT}/scripts/naming.sh" slug "building <n> <step>"`,
   then `wtf-state.sh fork-check <name>`. On a collision stop and ask for another step label; nothing is overwritten.
3. ONE AskUserQuestion naming every child: its name, its step, the files it owns. `Start N children (Recommended)` ·
   `Build every step here`. The yes is the user asking for them.
4. On yes, for each child `start_session` with `initiation: "user_asked"`, `context: "fresh"`, `use_worktree: true`,
   `source_branch: <the parent's branch>` (the default base is the session's base branch, not its tip),
   `branch_name: <name>`, `permission_mode: "default"`, `title: <name>`, `name: <name>` (the field takes 24 characters
   at most: omit it when the name is longer), `wake_when_done: true`, and the brief in `prompt` plus an overall
   `background` of at least 80 characters. The brief says: the step, the files it owns and the files it must not
   touch, what done looks like and the check to run, then reports its branch, its commit SHAs and the check result.
   It ends with `commit on your own branch, never push`, and then the MODE GUARD paragraph, appended verbatim as the
   last paragraph of the brief.
5. Do the dependent steps in the parent. Wait for every child's report (`list_sessions` with `linked: true` shows
   `state`; do not read a child that is `working`).
6. For each child, `get_session` for its real branch, then check its diff: `git diff <parent>...<child-branch>` stays
   inside the files it owned. Then ask once: `Merge every child (Recommended)` · `Merge some` · `Stop`. Merge each with
   `git merge <child-branch>` from the parent (a real merge, not a squash, so `close` can see it as merged). A conflict
   stops the merge: show it and ask.
7. Run the plan's final check. Then run the `gu:gu-wtf-close` skill for each child; it asks its own questions before it removes anything.

MODE GUARD. This session never switches itself, or any session it starts, to acceptEdits, auto or bypassPermissions unless the user has just said yes to an explicit AskUserQuestion that names the target mode. The app's approval card is a second gate, not a replacement for that question.
