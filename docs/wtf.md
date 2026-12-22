# The session skills (wtf): a user guide

[← README](../README.md) · [plugin README](../plugins/gu/README.md)

The session skills of the `gu` plugin ("WorkTree with Forks", wtf for short) give a Claude Code session, its
worktree and its branch one name, and start every session by asking for it. This guide says why, what the name is, and what happens step by step for each
place a session can start. The plugin README has the reference tables (skills, scripts, hooks, settings).

## Why

Three naming conventions meet in a repo that uses worktrees: `gu worktree --add` makes branch `<name>`,
`claude --worktree <name>` makes branch `worktree-<name>`, and the desktop app makes `<prefix>/<name>-<suffix>`.
A session, its folder and its branch then carry three spellings of one piece of work, and anyone who cleans up
has to know which is which.

The session skills fix the part they can: the session title, the worktree folder and the branch are the same name, made
by one script. They leave what the `gu` command already does well to it: `gu worktree --list`, `--cleanup`, `--reset`
and `--move` read the same folder layout (`<repo>/.claude/worktrees/<name>`), so a worktree made by either tool
is listed and cleaned up by `gu`.

| Concern | Owner |
|---|---|
| The name rule and slugging | the session skills (`scripts/naming.sh`) |
| Creating a worktree for a session (`claude --worktree`, `EnterWorktree`, subagent isolation) | the session skills (the `WorktreeCreate` hook) |
| Naming a session, plan-then-build, fan-out, close | the session skills |
| Listing, cleanup, reset, move, PR and merge status, all-repo sweeps | `gu`, unchanged |

## Install

```text
/plugin marketplace add amit-varde/good-utils
/plugin install gu@good-utils
```

From a checkout, `./bootstrap.sh` does the same and also links the `gu` command (see the
[root README](../README.md#bootstrapsh)); `./setup.sh` alone installs the marketplace and the plugin at user scope,
and when the plugin is already installed it offers to upgrade it. It also offers to remove a leftover `gu-wtf` plugin,
the plugin these skills were first published as, and asks once before replacing a marketplace that was added from
another source (`--replace-source` answers yes). `./setup.sh --dry-run` (or `-n`) prints every command and runs none;
`--upgrade` takes the offered upgrades without asking; `--no-upgrade` never offers one. Restart your Claude Code sessions afterwards: a running session does not pick up an install or an update.
`./setup.sh --statusline` also installs the status line (see [The status line](#the-status-line)); it is not part of
a plain `./setup.sh`.

## The name

A name matches `^[a-z0-9]+(-[a-z0-9]+)*$` and is at most 50 characters. One script, `scripts/naming.sh`, defines
that rule; the hooks, `spawn` and every skill call it, and no skill is allowed to compose a slug by hand.

`naming.sh slug "<title>"` lowercases the title, turns every run of characters outside `a-z0-9` into one `-`,
trims `-` at both ends, cuts at 50 characters and drops a `-` the cut leaves at the end. It exits 1 when nothing
is left. It is ASCII only and does not transliterate, so a non-ASCII letter counts as "another character".

| Title | Slug |
|---|---|
| `Hello World` | `hello-world` |
| `  --Foo__Bar!! ` | `foo-bar` |
| `Fix #12: add spaces` | `fix-12-add-spaces` |
| `already-valid-1` | `already-valid-1` |
| `!!!` | nothing (exit 1) |

`naming.sh check <name>` is silent for a valid name. Otherwise it prints every reason (empty, uppercase, a bad
character, a leading or trailing `-`, a double `-`, longer than 50) and `suggested: <slug>` on stderr, and exits 1.

## How a session runs

When a session starts, the SessionStart hook adds a message: run `/gu-wtf-plan` first, and which kind of folder
the session is in. `/gu-wtf-plan` then:

1. Asks "What would you like to name this claude session?" with up to a few names from `naming.sh`, the
   recommended one first. If you type your own text it is slugged again, and the skill says when the result differs.
2. Checks the name is free (`wtf-state.sh fork-check`). A branch, remote branch or worktree that already has the
   name is shown, and you are asked for another one: creating over it would silently reuse someone's work.
3. Sets the session title to the name (desktop app), or tells you to type `/rename <name>`.
4. Stays in plan mode and plans in rounds: each round is one batch of open questions with the recommended option
   first. It looks facts up itself and brings you only decisions. It writes the plan as `<name>.md` in the
   directory your project's `plansDirectory` setting names.
5. When you say `start building`, `build it`, `go build`, `exit plan mode`, `go ahead` or `start`, it builds in the
   place the kind of folder calls for. It never asks whether to leave plan mode.

### Starting in a repo's main checkout (kind `main`)

The skill calls `EnterWorktree` with the name. The `WorktreeCreate` hook creates
`<repo>/.claude/worktrees/<name>` on branch `<name>`, from `origin/HEAD` after a best-effort fetch (and from `HEAD`
when there is no remote). If the folder already is a worktree it is reused; if branch `<name>` exists locally it is
attached; if only `origin/<name>` exists it is tracked. The hook adds `.claude/worktrees/` to the repo's
`.git/info/exclude`. Afterwards the skill checks `git branch --show-current`: if it is not the name, it treats the
session as a worktree and renames the branch.

### Starting in a home repo (kind `home`)

A home repo is one whose main checkout holds a file named in `home_markers` (`repos.yaml` as shipped). It may build
in a worktree, like any repo, or on a short-lived branch in the main checkout; the skill asks which (`Where should
this session build?`). A branch in place is offered only when `git status` is clean and the branch is the default
branch; otherwise the skill says which is wrong and makes a worktree. It recommends the branch in place, and the
worktree when the desktop tools show another session running in that checkout. For a branch in place it fetches and
fast-forwards from the remote (and says so when it cannot), then creates `<name>` with `git switch -c`. Nothing is
pushed: the branch goes out through your usual pull-request flow. A worktree of a home repo is an ordinary
`worktree` kind and gets no warning.

### Starting in the work folder (kind `work`)

The work folder is `work_root` (`~/work` as shipped; the `WORK` environment variable overrides it), and it is not
itself a repo. The skill never builds there. It asks which repo (the git repos under it, up to four) and hands off
to `/gu-wtf-spawn` with the name and the plan as the brief: a new session in that repo, in its own worktree.

### Starting in a worktree (kind `worktree`)

The skill builds where it is. If the branch is not already the name it renames it with `git branch -m`: local only,
and the folder keeps its old name. It never renames or pushes a remote branch without a question that names the
remote change. When the branch has an upstream or an open pull request, the question says that a local rename splits
the branch from the pull request and that deleting a pull request's head branch on the remote closes the pull
request. A branch with an app prefix (it contains `/`) belongs to a desktop worktree; the skill then recommends
keeping the branch and renaming only the title.

### Starting anywhere else (kind `none`)

The skill says so, asks in plain words where to work, and stops until you answer. It never guesses.

## Fan-out

When the plan has two or more independent steps (they share no files and no results) and you are in a worktree,
the skill can start child sessions for them, at most `max_fan_out` (4 as shipped; the rest stay with the parent).

```mermaid
flowchart TD
  A["Parent in a worktree: independent steps found"] --> B["Commit the parent's work, no push"]
  B --> C["One question naming every child, its step and its files"]
  C -->|"no"| Z["Build every step here"]
  C -->|"yes"| D["Per step: naming.sh slug, wtf-state fork-check, start_session"]
  D --> E["Child: own worktree, cut from the parent branch tip, default permission mode, commits on its own branch, never pushes"]
  D --> F["Parent does the dependent steps"]
  E --> G["Child reports its branch, commits and check result"]
  F --> H["Wait for every report"]
  G --> H
  H --> I["Check each child's diff stays in the files it owned"]
  I --> J["Ask, then git merge each child branch into the parent branch"]
  J --> K["Run the final check"]
  K --> L["/gu-wtf-close each child"]
```

Children are named `building-<n>-<step>` (for example `building-1-parser`). Your yes to the one question is the
request for the children. They are cut from the parent's branch tip, not from the default branch, so the parent's
work must be committed first. The merge is a real merge, not a squash, so `gu-wtf-close` can see the child as merged.

`/gu-wtf-ask` does the same for one child at any time, and `/gu-wtf-spawn` starts an independent session that does
not see this branch at all.

## Implement a plan

`/gu-wtf-implement [plan.md]` builds a plan document. It forks a coordination session named `implementation - <name>`,
runs independent steps in parallel as child sessions and subagents, and keeps a tree of steps, time and estimated cost.
It asks only before acting outside the repo, deleting something or breaking backward compatibility; other choices are
recorded as assumptions and listed at the end. Running it again resumes from
`<git common dir>/gu-implement/<name>.json`. The title prefix is `implement_title_prefix` in `wtf.yaml`.

## Close

```mermaid
flowchart TD
  A["/gu-wtf-close NAME"] --> B["Find the session and read its real branch and worktree path"]
  B --> C{"Working or waiting for input?"}
  C -->|"yes"| X["Refuse and say what it is doing"]
  C -->|"no"| D["wtf-state close-check, and gh pr list for the branch"]
  D --> E{"Dirty, or unpushed and not merged?"}
  E -->|"yes"| Y["Stop and list what would be lost"]
  E -->|"no"| F["Archive the session"]
  F --> G{"Merged into the default branch or the parent?"}
  G -->|"no"| H["Keep the worktree and branch, say so"]
  G -->|"yes"| I["One question: remove the worktree and delete the branch?"]
  I -->|"yes"| J["git worktree remove without force, then branch delete"]
```

The branch is deleted with `git branch -d`. The one exception is a branch merged by a squash merge: git cannot see
it as merged, so `git branch -D` is used, and only when the pull request is `MERGED` and its head commit equals the
local tip; the question says so. The remote branch is deleted only when the branch has an upstream, and the
question names it. A child's branch has no upstream, because children never push.

## The status line

The plugin also ships a status line for Claude Code: the one line at the bottom of the window.

```text
[Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s | 5h limit 18%
```

It shows the model, the session cost, how full the context window is (a bar and a percentage), the session's
running time and, when Claude Code reports it, how much of the 5-hour usage limit is used. The cost is
Claude Code's client-side estimate. The last part appears only when Claude Code sends the limit, which its
documentation says it does for claude.ai Pro, Max and Ultra subscribers after the first response of a session.
The plugin README has the field-by-field table.

### Getting it

You choose; nothing installs it for you.

- `/gu-claude-statusline` is the guided way. It only runs when you type it. It looks at your settings, shows the
  change it would make, asks, and installs.
- `./setup.sh --statusline` is the scripted way, in the same single question as the plugin upgrades.

Both call one script, `scripts/statusline-install.sh`, so they cannot disagree. The skill sorts your situation into
one of three states:

| State | Meaning | What the skill does |
|---|---|---|
| none | `settings.json` has no `statusLine` | Asks once, then installs |
| ours | The `statusLine` is the one this plugin wrote | Says it is current, or, when the plugin was updated since, offers to refresh the copies |
| other | You already have a `statusLine` | One question: compose, replace or keep |

`setup.sh --statusline` handles none and ours the same way. For other it refuses, shows your status line and tells
you to run `/gu-claude-statusline`: a script that asks one yes-or-no question is the wrong place to decide how two
status lines should live together.

```mermaid
flowchart TD
  A["/gu-claude-statusline or setup.sh --statusline"] --> B["statusline-install.sh --status"]
  B --> C{"statusLine in settings.json"}
  C -->|"none"| D["install: copy files, set statusLine"]
  C -->|"ours, files equal"| E["current: say so, change nothing"]
  C -->|"ours, files differ"| F["stale: refresh the copied files"]
  C -->|"other"| G{"which entry point"}
  G -->|"setup.sh"| H["refuse: show it, point at /gu-claude-statusline"]
  G -->|"skill"| I["AskUserQuestion: compose, replace or keep"]
  I -->|"compose"| J["install with --compose"]
  I -->|"replace"| K["install with --replace"]
  I -->|"keep"| L["change nothing"]
```

### Compose, replace or keep

- **Compose** (the recommended answer) keeps your status line and appends ours: `<your first line> | <our line>`.
  Your saved command runs through a small wrapper with the same input Claude Code gives ours. Only the first
  line of its output is kept (cut at 500 characters), so a multi-line status line loses every line after the
  first. If your command fails, prints nothing or takes longer than 2 seconds, only our line is shown.
- **Replace** swaps yours for ours. Your `statusLine` is saved and comes back on uninstall.
- **Keep** changes nothing.

### What it changes, and how to undo it

| State | Lives in | Changed by | Rolled back by |
|---|---|---|---|
| The status line scripts | `<config dir>/gu-wtf/` | `statusline-install.sh` only | `statusline-install.sh --uninstall` |
| The `statusLine` key | `<config dir>/settings.json` | `statusline-install.sh` only | `--uninstall` restores the saved key, or removes ours; or copy the newest backup back |
| Your previous status line | `<config dir>/gu-wtf/previous-statusline.json` | `--compose` and `--replace` | `--uninstall` puts it back |
| Backups | `<config dir>/settings.json.bak.<timestamp>` | made before every change | kept; delete them yourself |

`<config dir>` is `$CLAUDE_CONFIG_DIR` when set and `$HOME/.claude` otherwise. The installer changes one key of one
file and nothing else in it; a `settings.json` that is not a JSON object is refused and left alone. It stores
your existing command but never runs it, and it uses no network. `./setup.sh --uninstall --statusline` and
`claude plugin uninstall gu@good-utils` are different things: the first removes the status line, the second removes the
plugin and leaves the status line's copies in place (they are outside the plugin, and they keep working).

### Facts about Claude Code's status line

From its documentation: the status line stays blank until the workspace is trusted; `disableAllHooks` or
`allowManagedHooksOnly` can stop a status line you set yourself from running; a changed setting takes effect without
a restart; and updates are debounced at 300 ms. Each update starts `python3` once.

## Failure modes and recovery

| What goes wrong | State left behind | Recovery |
|---|---|---|
| The name is invalid or taken | Nothing | Pick another name; the message gives the reason and a suggested slug |
| `WorktreeCreate` fails (git error, bad name, no `python3`) | Claude Code aborts creating the worktree; at most a half-made entry that the next run prunes | Fix the cause and rerun; the hook finishes the job. A repo locked with `/gu-git-lock` makes `git worktree add` fail: the hook relays git's message and `/gu-git-unlock` clears it |
| The fetch hangs | Nothing | A watchdog drops it after `fetch_timeout_seconds`; the worktree is cut from the local `origin/HEAD`, which may be stale, and the hook says so |
| `python3` is missing or broken | SessionStart prints a plain-text message and exits 0; the worktree hooks fail closed | Install it (on a Mac, the Xcode command line tools) |
| `WorktreeRemove` meets a dirty worktree | The folder stays | Commit or discard the changes yourself, then remove it |
| A child is still working | Nothing | Wait; `gu-wtf-close` never stops a session to close it |
| `gu-wtf-close` finds unmerged or unpushed work | Nothing | Merge the branch into its parent, or push it after your yes, then close again |
| The sandbox blocks a git command that writes under `.git/worktrees` | Possibly nothing, possibly the step before it | The skill prints the exact command; run it outside the sandbox with your approval, and continue |
| A session is stopped part way | Whatever was already printed or done: a title, a renamed local branch, a worktree | Run the skill again: it starts from the facts (`wtf-state.sh`, `git status`) |
| `statusline-install.sh` is stopped after copying files | Unused files in `<config dir>/gu-wtf/`, the old `settings.json` | Run the same command again; every step is idempotent |
| `settings.json` is not valid JSON | Nothing; the installer prints `file:line: reason` | Fix the file, run again |
| The status line stays blank | Nothing | Trust the workspace; check `disableAllHooks` and `allowManagedHooksOnly`; run `statusline-install.sh --status` |
| The status line runs old code after a plugin update | Old copies in `<config dir>/gu-wtf/` | `--status` says `stale`; run `/gu-claude-statusline` or `./setup.sh --statusline` |

Hooks and skills never use `--force`, `--no-verify`, `reset --hard` or `git clean`.

## Security

- Least privilege: the plugin reads git state, creates and removes worktrees under `.claude/worktrees/`, and
  starts sessions you asked for. Its only network use is the fetch of the configured remote in `WorktreeCreate`.
- The name is validated before it touches a path, so `/`, `..` and `.` cannot appear in a path. The hooks use no
  `eval`, quote every expansion and set `GIT_TERMINAL_PROMPT=0`.
- `WorktreeRemove` refuses any path that is not under `*/.claude/worktrees/*`, never passes `--force` and never
  deletes a branch.
- Every session the plugin starts uses the `default` permission mode, and the mode guard forbids raising it
  without a question that names the target mode (see the plugin README).
- The status line installer changes one key of one settings file after making a timestamped backup, uses no
  network, and runs only when you ask: through `/gu-claude-statusline`, which asks first, or `./setup.sh --statusline`.
- A child session commits on its own branch and never pushes. The session skills write no pull request and no remote ref
  without a question that names it.
- Revocation: `claude plugin uninstall gu@good-utils`, or `./setup.sh --uninstall` from a checkout. Claude Code then
  returns to its default worktree behaviour. Worktrees and branches the plugin made stay; `gu worktree --list`
  and `--cleanup` manage them like any other.

State, and who changes it:

| State | Lives in | Changed by | Rolled back by |
|---|---|---|---|
| Worktree and branch | the repo's `.git` | the hooks, and `git branch -m` in `gu-wtf-plan` | `git worktree remove`, `git branch -m` back |
| Session title | the Claude app | `set_session_title` or `/rename` | rename again |
| The name rule | `scripts/naming.sh` | the plugin's developers | the plugin version |
| Settings | `wtf.yaml`, three levels | developers and you | edit the file |
| The install | `~/.claude` (user scope) | `setup.sh` or `/plugin` | `setup.sh --uninstall` |
| The status line | `<config dir>/gu-wtf/` and the `statusLine` key of `<config dir>/settings.json` | `statusline-install.sh` only | `statusline-install.sh --uninstall` |
| Plans | the plans directory | `gu-wtf-plan` | git |

## FAQ

**What is the difference between `claude --worktree` and the desktop app?** With the plugin on, `claude --worktree <name>`
runs the `WorktreeCreate` hook: the folder is `.claude/worktrees/<name>` and the branch is `<name>`, not
`worktree-<name>`. The desktop app names worktrees itself: its branch is `<prefix>/<name>-<suffix>` (for example
`claude/<name>-ab12cd`), and only the session title is exactly your name. Claude Code's documentation does not say
the app runs the `WorktreeCreate` hook. They cope either way: `fork-check` rejects the app's branch form, `gu-wtf-close`
reads the real branch and path from the session, and `gu-wtf-plan` asks before renaming a desktop worktree's branch.

**Can I use `gu worktree` too?** Yes. Both tools use the same folder layout, so each lists and cleans up the
other's worktrees. `gu worktree --add` still names a worktree by whatever text you give it; `/gu-wtf-plan` is the
flow that names it by the rule.

**Why did my `.worktreeinclude` stop working?** While the plugin is on, the `WorktreeCreate` hook replaces Claude
Code's own creation, and files a repo lists in `.worktreeinclude` are not copied into a worktree the hook makes.
The hook warns on stderr when the file exists.

**Why a different branch name than the app gave me?** `gu-wtf-plan` renames a worktree's branch to the name with
`git branch -m` only locally, and only after a question when the branch has an app prefix. Renaming a pushed
branch splits it from its pull request; deleting a pull request's head branch closes the pull request.

**Where do I change a setting?** Put only that key in `${CLAUDE_PLUGIN_DATA}/wtf.yaml` (it survives a plugin
update) or in the file `$GU_WTF_CONFIG` names. The plugin README lists the ten keys and the lookup order.

**Why is `spawn` on my PATH?** The plugin's `bin/` is on the PATH of Claude's Bash tool while the plugin is
enabled. It comes after your own PATH, so it never shadows a tool you have, but a `spawn` of yours shadows
ours: use `/gu-wtf-spawn` or the script's full path. `wt-new` is the same program under another name.

**Does it work without the desktop app?** The naming, the hooks, `spawn` and `wtf-state.sh` do. The skills that
start or close sessions print the `claude` command for you to run instead of running it.

**Why not `jq`, like most status line recipes?** The plugin has no `jq` dependency: every JSON read in it goes
through `scripts/hook-json.sh`, which uses `python3`, a tool the hooks already need. The status line reads all its
fields in one call, so a refresh costs one `python3` start.

**Why does `claude plugin install` not turn the status line on?** Claude Code's documentation lists no way for a
plugin to set the `statusLine` setting for you, and a status line a plugin set silently could compete with your own.
So you opt in, with `/gu-claude-statusline` or `./setup.sh --statusline`.

**Why is there a copy of the scripts under the config folder?** A plugin's install folder changes with each version,
so a `statusLine` command that pointed into it would break at the next update. The installer copies the two scripts to
`<config dir>/gu-wtf/` and points the command there. The cost is that the copy goes stale after an update:
`statusline-install.sh --status` reports it and the skill or `setup.sh --statusline` refreshes it.

**What does compose do to a status line that prints several lines?** It keeps only the first line of the old one, cut
at 500 characters, and puts ours after it on the same line. If you want every line of the old one, choose Keep.

**Is the cost on the status line my bill?** No. It is Claude Code's client-side estimate for the session. The
script only formats the number Claude Code sends and makes no network call.

**How do I turn it off?** To silence only the "run /gu-wtf-plan first" reminder, set `session_start_hint: off` (see the
plugin README). `claude plugin disable gu@good-utils` for a while, `claude plugin uninstall gu@good-utils` for good, switch off every
`gu` skill as well as these. Neither touches the status line; remove that with
`./setup.sh --uninstall --statusline` or `statusline-install.sh --uninstall`.

Compatibility: whether a given Claude Code version accepts a worktree that a `WorktreeCreate` hook creates is
covered under Development in the [plugin README](../plugins/gu/README.md#development).

## Development and release

The files that make the session skills work, all under `plugins/gu/`:

| File | What it does |
|---|---|
| `hooks/session-start.sh` | The SessionStart hook: tells Claude to run `/gu-wtf-plan` first, unless `session_start_hint` is `off` |
| `hooks/worktree-create.sh` | The WorktreeCreate hook: creates `.claude/worktrees/<name>` on branch `<name>` |
| `hooks/worktree-remove.sh` | The WorktreeRemove hook: removes what `worktree-create` made |
| `scripts/wtf-conf.sh` | Reads `config/wtf.yaml` (or `GU_WTF_CONFIG`) and checks every key |

The plugin README has the layout, how to run `tests/test-gu-wtf.sh`, and the rules for a change (bash 3.2, shellcheck,
no `jq`). There is one plugin and one version, so a release has nothing extra to bump; see [docs/release.md](release.md).
