# gu (good-utils)

Git and GitHub workflow skills for Claude Code, the `gu` command behind them, and session skills that give a
session, its worktree and its branch one name.

The plugin is `gu`, and it is the only plugin this repository ships: anything new is a skill, a command or a script
in it. Its skills are named `gu-<category>-<function>` and run as `/gu-<category>-<function>`. A skill holds the
judgement; `gu` holds the mechanics. The session skills
(`/gu-wtf-plan`, `/gu-wtf-ask`, `/gu-wtf-spawn`, `/gu-wtf-close`, `/gu-wtf-implement` and `/gu-claude-statusline`) are
described from [Session skills](#session-skills) on, with the hooks, the configuration and the status line that go
with them. They are also called wtf, "WorkTree with Forks".

A session started with them is named once. That name is the session title, the folder
`.claude/worktrees/<name>` and the branch `<name>`. A script, `naming.sh`, makes the name from whatever you type;
nothing in the plugin ever slugs by hand. Independent plan steps fan out to child sessions that commit on their own
branch and never push; the parent merges them and closes them.

The longer guide, with a walk-through for each place a session can start, is [docs/wtf.md](../../docs/wtf.md).
The rules every skill follows are in [libexec/CONVENTIONS.md](libexec/CONVENTIONS.md): the shared rules first, then
"Session skills" for the five above.

## Install

In Claude Code:

```text
/plugin marketplace add amit-varde/good-utils
/plugin install gu@good-utils
```

From a checkout, add the marketplace by its full path, not `./`:

```bash
claude plugin marketplace add /full/path/to/good-utils
claude plugin install gu@good-utils
```

Or let the checkout do it. `./bootstrap.sh` runs `setup.sh` and links the `gu` command and the tools in `bin/`
onto your PATH; `./setup.sh` alone installs the marketplace and `gu@good-utils` at user scope and offers to upgrade what is
already installed. `./setup.sh --statusline` also installs the [status line](#status-line), or refreshes a stale
copy of it. The root README has the options.

While the plugin is enabled, `gu`, `spawn` and `wt-new` are on the PATH of Claude's Bash tool.

To remove it, run `claude plugin uninstall gu@good-utils` or `./setup.sh --uninstall` (`./bootstrap.sh --uninstall` also
removes the links). Claude Code then goes back to its own worktree behaviour. The status line is not part of that
removal; see [Uninstall and rollback](#uninstall-and-rollback).

## Layout

| Path | Holds |
|---|---|
| `.claude-plugin/plugin.json` | Plugin id `gu`, display name `good-utils`, version |
| `skills/gu-<category>-<function>/SKILL.md` | One skill per folder, run as `/gu-<category>-<function>` (for example `/gu-git-status`, `/gu-git-push`, `/gu-gh-merge`, `/gu-wtf-plan`) |
| `bin/gu` | The command. On Claude's PATH while the plugin is enabled; skills call plain `gu` |
| `bin/spawn`, `bin/wt-new` | Links to `scripts/spawn`; on the same PATH |
| `libexec/` | What `gu` runs: `cmd/` (one file per command), `lib.sh`, `lib/`, `hooks/` (git hooks for `gu lock`), `CONVENTIONS.md`, and `py/` (the Python behind `gu dev`, `gu pins` and `gu spend`, with `workspace.example.yaml`) |
| `hooks/` | `hooks.json`, the SessionStart, WorktreeCreate and WorktreeRemove hook scripts, and `register.ts` ([session cost](#session-cost)) |
| `scripts/` | The session skills' scripts: naming, config, state, JSON, the status line |
| `config/` | `wtf.yaml` (the settings), `spend.yaml` ([session cost](#session-cost)) and `mode-guard.txt` |
| `VERSION` | The version `gu --version` prints. Must equal the version in `plugin.json` |

`gu --prefix` prints the plugin directory (or the install prefix, for a Homebrew install).
`libexec/lib/` is a copy of the repo's `lib/` files that `gu` needs, because a plugin is installed as a copy of
this directory alone. `scripts/sync-libexec-libs.sh` keeps them identical, and CI checks it.

Start with [libexec/README.md](libexec/README.md) for the commands and
[libexec/CONVENTIONS.md](libexec/CONVENTIONS.md) for the rules every skill shares.

## Requirements

`git` and `gh`. `/gu-gh-login` signs `gh` in; `/gu-wtf-close` uses `gh` to see whether a branch's pull request was merged.
bash 3.2 or newer. `python3` for the hooks and the status line (no `jq`). `gu dev`, `gu pins` and `gu spend` also need Python
3.11 or newer, and `gu dev` and `gu spend` need pyyaml; all check first and print the install command. Claude Code only:
claude.ai and Cowork do not install a plugin that has a `bin/` directory.

## How a session runs

Where the session starts decides where the build happens.

```mermaid
flowchart TD
  A["Session starts"] --> B["SessionStart hook reports the kind of folder and says: run /gu-wtf-plan first"]
  B --> C["/gu-wtf-plan"]
  C --> D["Ask: What would you like to name this claude session?"]
  D --> E["naming.sh makes the name from the answer, then set the session title"]
  E --> F{"Kind of folder"}
  F -->|"worktree"| G["Rename the branch to the name, locally; ask before any remote change"]
  F -->|"main, home or work"| H["Nothing to rename yet"]
  F -->|"none"| X["Say so, ask where to work, stop until answered"]
  G --> I["Stay in plan mode: rounds of open questions"]
  H --> I
  I --> J{"Did the user say a start phrase?"}
  J -->|"not yet"| I
  J -->|"yes"| K{"Kind of folder"}
  K -->|"main"| L["EnterWorktree: the hook creates .claude/worktrees/NAME on branch NAME"]
  K -->|"home"| M["Ask: worktree, or short-lived branch NAME in place"]
  K -->|"work"| N["Ask which repo, hand off with /gu-wtf-spawn"]
  K -->|"worktree"| O["Build here"]
  L --> P{"Two or more independent steps?"}
  O --> P
  P -->|"no"| Q["Build every step here"]
  P -->|"yes"| R["Fan out to child sessions, then merge and close them"]
```

The kinds of folder:

| Kind | The session starts in | Build happens in |
|---|---|---|
| `main` | the main checkout of a repo | a new worktree `.claude/worktrees/<name>` on branch `<name>` |
| `home` | the main checkout of a home repo (it holds a file named in `home_markers`) | you choose: a worktree `.claude/worktrees/<name>`, or the same checkout on a short-lived branch `<name>` (only when the tree is clean and on the default branch) |
| `work` | the work folder itself (`work_root`, `~/work` as shipped), not a repo | a hand-off: you pick the repo and `/gu-wtf-spawn` starts a session there |
| `worktree` | a linked worktree | that worktree; its branch is renamed to the name, locally |
| `none` | a folder that is neither the work folder nor a repo | nowhere until you say where; the skill never guesses |

The start phrases that end planning are `start building`, `build it`, `go build`, `exit plan mode`,
`go ahead` and `start`. The skill never asks whether to leave plan mode.

## Session skills

The six session skills are slash commands like the rest of the plugin, such as `/gu-wtf-ask`.

| Skill | Use it when | What it does |
|---|---|---|
| `gu-wtf-plan` | At the start of every session, and whenever a SessionStart message says to | Asks "What would you like to name this claude session?" with names suggested by `naming.sh`, sets the session title, plans in rounds of questions, then builds where the table above says. Fans out independent steps to children. |
| `gu-wtf-ask` | A side task needs the work this session has already committed | Starts a child session cut from this session's branch tip, in its own worktree and branch, with a brief. The child commits on its own branch and never pushes. |
| `gu-wtf-spawn` | A separate task that does not need this session's work, here or in another repo | Starts an independent session in its own worktree, cut from the default branch. Nothing merges back by itself. |
| `gu-wtf-close` | A child or spawned session is finished | Refuses while it is working or waiting for input; stops and lists what would be lost when it has uncommitted or unpushed unmerged work; otherwise archives it and, after one question, removes its worktree and deletes its branch. |
| `gu-wtf-implement` | A plan document is ready to build | Only you start it (`/gu-wtf-implement [plan.md]`). Runs a coordination session `implementation - <name>` that builds the plan in waves of child sessions and subagents, asks only before acting outside the repo, deleting or breaking compatibility, shows a tree of steps, time and estimated cost, and lists its assumptions at the end. State: `<git common dir>/gu-implement/<name>.json`; run it again to resume. |
| `gu-claude-statusline` | You want the model, session cost, context use and time in Claude Code's status line | Only you start it (`/gu-claude-statusline`); Claude never runs it on its own. Shows what it would change, asks, then installs the [status line](#status-line). When you already have a status line it offers to compose with it, replace it or keep it. It starts no session. |

`gu-wtf-ask` and `gu-wtf-spawn` start sessions with the desktop app's session tools. Without them (a plain `claude` in a
terminal) the skill prints the command to run instead: `claude --worktree <name> --name <name>`, with
`--permission-mode manual` for `gu-wtf-ask`.

## Scripts

Skills call the scripts by full path, `"${CLAUDE_PLUGIN_ROOT}/scripts/<script>"`. Only `spawn` and `wt-new` are on
the PATH.

| Script | Does |
|---|---|
| `scripts/naming.sh` | The one definition of a name. `slug "<title>"` prints the slug of a title (exit 1 when nothing is left), `check <name>` says why a name is invalid and prints `suggested: <slug>` on stderr. Sourceable: it defines `wtf_slug` and `wtf_check_name`. |
| `scripts/spawn`, `scripts/wt-new` | `spawn <title> [-- claude options]` slugs the title and runs `claude --worktree <slug> --name <slug>`. `-n` or `--dry-run` prints the command and runs nothing. `wt-new` is a link to `spawn` and `bin/` holds links to both. |
| `scripts/wtf-state.sh` | Read-only git answers: `fork-check <name>` (is the name free), `close-check <branch\|path> [--into <ref>]` (is it safe to close), `cwd-kind [dir]` (which kind of folder). It never writes and never fetches. |
| `scripts/implement-progress.py` | The record and tree behind `/gu-wtf-implement`: `init`, `step`, `session`, `assume`, `pause`, `resume`, `show`, `assumptions`. Exit 0 done, 1 refused, 2 unreadable record. |
| `scripts/wtf-conf.sh` | The one reader of `wtf.yaml`: `get KEY`, `list KEY`, `files`, `work-root`, `check`. |
| `scripts/hook-json.sh` | Finds a working `python3` and reads and builds the JSON the hooks and the status line receive and print. `fields PATH...` prints the value at each dotted path of a JSON object, one line each, with one python3 start. |
| `scripts/statusline.sh` | The status line itself: reads the session JSON Claude Code sends on stdin and prints one line. Always exits 0. |
| `scripts/statusline-install.sh` | The one implementation that installs, refreshes and removes the status line in your user settings: `--status`, `--preview`, `--compose`, `--replace`, `--uninstall`, `-n`/`--dry-run`. `/gu-claude-statusline` and `setup.sh --statusline` both call it. |

`close-check` exits 0 when the branch is clean and either merged or pushed with nothing ahead, 1 when it is not
safe to close, and 2 for an unknown branch. With `--into <ref>`, "merged" also counts a branch whose tip is
reachable from `<ref>`, which is how a child's work counts as merged into its parent.

## Session cost

`/my-claude-spend` shows what your Claude Code sessions have cost, as a tree. In a terminal, run `gu spend`.

```text
Session                              Own  With children  Claude Code
Plan the release                   $4.10          $6.35        $4.62
 ├─ fork: Try the other layout     $1.05          $1.05            -
 └─ started: Fix the failing test  $1.20          $1.20        $1.31

Total: $6.35 in 3 session(s).
```

Run `gu spend setup` once. It installs the pinned version of [ccusage](https://ccusage.com) under
`~/.claude/spend` with `npm ci --ignore-scripts`. `ccusage` then runs with `--offline` and its telemetry off.

| Command | Shows |
|---|---|
| `/my-claude-spend` | The tree that holds this session |
| `/my-claude-spend all` | Every tree |
| `/my-claude-spend since YYYY-MM-DD` | Trees active since that date, at their whole cost, earlier days included |
| `gu spend [--session ID] [--all] [--since DATE] [--json]` | The same from a terminal |

**The figures are estimates at API list price, not a bill.**

| Column | Meaning |
|---|---|
| `Own` | This session's messages alone, priced by `ccusage`. A message a fork inherited is charged to the parent only. |
| `With children` | `Own` plus every fork and started session under it |
| `Claude Code` | The figure Claude Code saved for the session. `-` when it saved none, saved it before the latest messages, or the session spans several logs. |

**The cost line.** Where no terminal is attached, as in the desktop app, the plugin also shows
`Session $X.XX (estimate)` under the prompt. In a terminal, use the [status line](#status-line). Turn the line off
with the plugin's `cost_line` option. The line does not appear in cloud sessions or Cowork, because claude.ai and
Cowork do not install a plugin that has a `bin/` directory. The report still counts Cowork sessions on your Mac.

**What it reads and writes.** It reads Claude Code's session logs, and the desktop app's session records (macOS
paths) for fork links, started sessions and Cowork. It writes only under `~/.claude/spend`: `ledger.jsonl` (totals,
titles and message IDs, with no conversation text, readable by you alone) and the `ccusage` install. While it
prices, it keeps a temporary copy of the usage numbers, with no conversation text, and deletes it afterwards.

The ledger keeps a session's total after Claude Code deletes its log. It is refreshed at each session start and each
report. A log deleted before either of them ran is not counted.

| What goes wrong | State left behind | Recovery |
|---|---|---|
| `ccusage` is not installed, or is not the pinned version (exit 1) | Nothing changed | `gu spend setup` |
| A log, record or setting cannot be read, or `ccusage` fails (exit 2) | No total is shown; the ledger is unchanged | Fix what the message names and run again |
| The ledger is damaged (exit 2) | Left as it is | Restore `ledger.jsonl.bak`, the copy before the last save |
| The run is killed | The old ledger stays whole; a temporary copy may remain | Run again, which removes old copies |
| `setup` is interrupted | The previous install stays | Run `gu spend setup` again |

To remove it all, delete `~/.claude/spend`. Totals for sessions whose logs are already gone are lost with it.

Settings are in [config/spend.yaml](config/spend.yaml). To change one, put only that key in
`~/.claude/spend/spend.yaml`, or in a file named by `$GU_SPEND_CONFIG`. An unknown key is an error.

## Status line

A status line is the bar at the bottom of Claude Code. The plugin ships one that shows the model, the session cost,
how full the context window is, how long the session has run and, where Claude Code reports it, how much of the
5-hour usage limit is used:

```text
[Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s | 5h limit 18%
```

| Part | Source field (Claude Code sends it as JSON on stdin) | Notes |
|---|---|---|
| `[Opus]` | `model.display_name` | `[?]` when missing |
| `$1.23` | `cost.total_cost_usd` | Two decimals. Claude Code computes it on the client, so it is an estimate, not your bill. |
| `ctx ▓▓▓▓░░░░░░ 42%` | `context_window.used_percentage` | Truncated to a whole number, clamped to 0 to 100. The bar is `statusline_bar_width` blocks wide (10 as shipped). |
| `6m 25s` | `cost.total_duration_ms` | Whole minutes and seconds. |
| `5h limit 18%` | `rate_limits.five_hour.used_percentage` | Shown only when Claude Code sends it. Claude Code's documentation says it does so for claude.ai Pro, Max and Ultra subscribers, after the first response of a session; with an API key the part is left out. |

A missing, null or non-numeric field shows its default (`?`, `0.00`, `0m 0s`, `0%`) and never an error. Input
that is not a JSON object, or a machine without `python3`, prints `[?]`. The script always exits 0, so Claude Code
never shows an error for it.

### Install

Two ways, both calling `scripts/statusline-install.sh`:

- **The skill.** `/gu-claude-statusline` runs `statusline-install.sh --status`, shows `--preview` (the change as a
  diff, nothing written), asks, and installs. It is the way to go when you already have a status line.
- **The setup script.** `./setup.sh --statusline` installs the status line, or refreshes a stale copy, in the
  same single question as the plugin upgrades. It never replaces an existing `statusLine`: it shows it and says to
  run `/gu-claude-statusline`. `./setup.sh --uninstall --statusline` removes it; `-n` prints the plan and writes
  nothing.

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

The config folder `<config dir>` is `$CLAUDE_CONFIG_DIR` when it is set (it must be an absolute path) and
`$HOME/.claude` otherwise. Run with `-n` first to see every write.

### What it writes

The folder is named `gu-wtf`, after the name these skills were first published under, so a status line installed
earlier keeps working. A plugin's install folder changes with each version, so the status line command cannot point into it. The
installer therefore copies two scripts out of the plugin:

| Written | Where | Why |
|---|---|---|
| `statusline.sh`, `hook-json.sh`, `VERSION` | `<config dir>/gu-wtf/` | The command runs these copies. `VERSION` is the plugin version they came from. |
| `statusline-compose.sh` | `<config dir>/gu-wtf/` | Only with `--compose`. |
| `previous-statusline.json` | `<config dir>/gu-wtf/` | Only with `--compose` or `--replace`: the `statusLine` you had, saved as it was. |
| the `statusLine` key | `<config dir>/settings.json` | `{"type": "command", "command": "<config dir>/gu-wtf/statusline.sh"}`. No other key of that file is changed. |
| `settings.json.bak.<timestamp>` | `<config dir>/` | A copy of `settings.json` made before each change. The installer never deletes one. |

The files are copied first and `settings.json` is changed last, each through a temporary file and a rename, so a
file is either old or new. A plugin update leaves the copies in `<config dir>/gu-wtf/` as they were: `--status`
then reports `files: stale`, and `./setup.sh --statusline` or `/gu-claude-statusline` refreshes them.

### Compose, replace or keep

Only the skill changes a status line that is not ours, and only after one question.

| Choice | Result |
|---|---|
| Compose (recommended) | Your line, then ours: `<your first line> \| <our line>`. The command becomes `statusline-compose.sh`, which runs your saved command with the same input. |
| Replace | Ours only. Yours is saved in `previous-statusline.json` and comes back on uninstall. |
| Keep | Nothing changes. |

Compose keeps only the first line of your line's output, cut at 500 characters. If your command fails, prints
nothing or runs longer than 2 seconds, it is killed and only ours is shown. The wrapper always exits 0. The
installer stores your command and never runs it; Claude Code runs it through the wrapper.

### Uninstall and rollback

`/gu-claude-statusline uninstall`, `statusline-install.sh --uninstall` or `./setup.sh --uninstall --statusline` puts the saved `statusLine` back,
or removes the key when none was saved, and removes `<config dir>/gu-wtf/`. It leaves a `statusLine` that is not
ours alone. The backups stay. To roll back by hand, copy the newest `settings.json.bak.<timestamp>` over
`settings.json` and delete `<config dir>/gu-wtf/`. `claude plugin uninstall gu@good-utils` does not remove the status
line, because the copies live outside the plugin.

### Things to know about Claude Code's status line

These come from Claude Code's status line documentation, not from this plugin's code:

- The status line stays blank until you have accepted the workspace trust dialog for the folder.
- With `disableAllHooks` set, or `allowManagedHooksOnly` limiting hooks to managed ones, a status line you set
  yourself may not run. Check the documentation for your version.
- A change to the `statusLine` setting takes effect without a restart.
- Updates are debounced at 300 ms.

Cost of a refresh: one `python3` start per update, the one inside `hook-json.sh fields`. Composing adds your own
command, up to the 2 second limit.

### How it fails

| What goes wrong | State left behind | Recovery |
|---|---|---|
| `settings.json` is not a valid JSON object | Nothing: the installer prints `file:line: reason` and stops | Fix the file, run again |
| A status line that is not ours exists, and you ran `setup.sh --statusline` | Nothing (exit status 3) | Run `/gu-claude-statusline` and choose |
| The installer is stopped after copying the files | Unused files in `<config dir>/gu-wtf/`, the old `settings.json` | Run the same command again |
| The installer is stopped during `--uninstall` after the settings change | The folder `<config dir>/gu-wtf/` | Run `--uninstall` again |
| A different saved status line is already in `previous-statusline.json` | Nothing | The installer stops with a message; look at the file, then remove or keep it |
| `python3` is missing | The line shows `[?]` | Install `python3` |
| The plugin was updated | Old copies in `<config dir>/gu-wtf/` | Refresh as above |
| Your composed command is slow or broken | Only our line is shown | Fix it, or choose Replace |

## Hooks

Declared in `hooks/hooks.json`. They need `python3` and no `jq`.

| Hook | Does | When it fails |
|---|---|---|
| `SessionStart` (startup only) | Adds a message to the session: "run /gu-wtf-plan first", the kind of folder. Read-only. | Always exits 0. Unreadable input gives kind `none`. Without `python3` it prints a plain-text message instead. |
| `WorktreeCreate` | Checks the name with `naming.sh`, then creates `.claude/worktrees/<name>` on branch `<name>` from `origin/HEAD`, reusing an existing worktree or branch where there is one, and tells git to ignore `.claude/worktrees/`. Prints only the path on stdout. | Exits 1 and Claude Code aborts creation. A bad name is refused with the reason and the slug. A half-made entry is pruned on the next run, so a rerun finishes the job. |
| `WorktreeRemove` | Removes a worktree under `.claude/worktrees/` with `git worktree remove`, never `--force`, and never touches the branch. | A dirty worktree makes git refuse, so the directory stays and nothing is lost. |

Because `WorktreeCreate` replaces Claude Code's own creation while the plugin is enabled, files listed in a
repo's `.worktreeinclude` are not copied into a worktree the hook makes.

## Configuration

Settings live in [config/wtf.yaml](config/wtf.yaml), a strict YAML subset: `key: value`, `key:` followed by
`- item` lines, blank lines and comments. A line it cannot read stops the run with `file:line`.

| Key | Shipped value | Meaning |
|---|---|---|
| `work_root` | `~/work` | The folder that holds your repos. The `WORK` environment variable overrides it. |
| `worktrees_dir` | `.claude/worktrees` | Where linked worktrees live, relative to a repo's main checkout. |
| `home_markers` | `repos.yaml` (a list) | File names that mark a repo as a home repo. |
| `default_remote` | `origin` | The remote whose default branch is the base. |
| `fetch_timeout_seconds` | `10` | How long the hook's fetch may take before it is dropped. |
| `app_branch_suffix_regex` | `'[0-9a-f]{6}'` | The suffix the desktop app adds to a branch, as in `<prefix>/<name>-ab12cd`. |
| `max_fan_out` | `4` | The most child sessions one fan-out starts. |
| `implement_title_prefix` | `"implementation - "` | The start of the title of the session `/gu-wtf-implement` coordinates from. |
| `session_start_hint` | `on` | `on`: the SessionStart hook tells Claude to run `/gu-wtf-plan` first. `off`: the hook prints nothing. |
| `statusline_bar_width` | `10` | The width, in blocks, of the context bar in the status line (1 to 40). |

The lookup chain, per key, first file that defines the key wins:

1. the file named by `$GU_WTF_CONFIG`
2. `${CLAUDE_PLUGIN_DATA}/wtf.yaml`, which survives a plugin update
3. the shipped `config/wtf.yaml`

To change one setting, put only that key in file 1 or 2. Edit the shipped file only in a checkout, because a
plugin update replaces it. The name rule (a to z, 0 to 9 and `-`, at most 50 characters) is not a setting: it
lives in `naming.sh` alone.

## The mode guard

`gu-wtf-plan`, `gu-wtf-ask` and `gu-wtf-spawn` end with one fixed paragraph, and every brief they write ends with it
too. It says that a session never switches itself, or any session it starts, to acceptEdits, auto or
bypassPermissions unless you have just said yes to an explicit question that names that mode. The sessions
the plugin starts use the `default` permission mode. The text lives in `config/mode-guard.txt`, and the tests
fail when a skill does not end with it.

## The desktop app

- The desktop app names worktrees itself: the branch is `<prefix>/<name>-<suffix>`, for example
  `claude/<name>-ab12cd`, and the folder name is the app's too. Only the session title is exactly the name.
- Claude Code's documentation does not say that the desktop app runs a `WorktreeCreate` hook. It does say so
  for `claude --worktree`, `EnterWorktree`, subagent worktree isolation and remote-control worktrees.
  The session skills are built to work either way.
- So: `fork-check` also rejects the app's `<prefix>/<name>-<suffix>` form; `gu-wtf-close` reads the real branch and
  worktree path from the session, never from the name; and `gu-wtf-plan` asks before renaming a desktop worktree's
  branch, because the app tracks the branch it made. It recommends keeping the branch and renaming only the
  title.

## Examples

| You | Result |
|---|---|
| Start a session in a repo's main checkout, answer the name question with `Fix login redirect`, say `start building` | Session title and branch `fix-login-redirect`; worktree `.claude/worktrees/fix-login-redirect` |
| Start a session in a home repo | Your choice: a worktree as for any repo, or a branch `<name>` in the same checkout (offered only when the tree is clean and on the default branch) |
| Start a session in the work folder | The skill asks which repo and hands off to `/gu-wtf-spawn` |
| `/gu-wtf-ask add the retry tests` | A child session `add-the-retry-tests`, cut from this branch's tip; it commits and never pushes |
| `/gu-wtf-spawn update the docs` | An independent session `update-the-docs`, cut from the default branch |
| `/gu-wtf-close building-1-parser` | Refused while the child works; otherwise checked, archived and, after one question, removed |
| `spawn Fix login redirect -n` | Prints `claude --worktree fix-login-redirect --name fix-login-redirect` and runs nothing |
| `claude --worktree "Bad Name"` | Refused with the reason, and `suggested: bad-name` |
| `scripts/naming.sh slug "Fix #12: add spaces"` | `fix-12-add-spaces` |

## Development

```text
plugins/gu/
├── .claude-plugin/plugin.json   name, version
├── README.md                    this file
├── VERSION                      the version gu --version prints
├── bin/                         gu, and spawn and wt-new (links to ../scripts/spawn)
├── config/                      wtf.yaml, mode-guard.txt
├── hooks/                       hooks.json and the three hook scripts
├── libexec/                     what gu runs; README.md and CONVENTIONS.md
├── scripts/                     naming.sh, wtf-conf.sh, wtf-state.sh, hook-json.sh, statusline.sh,
│                                statusline-install.sh, spawn, wt-new
└── skills/                      one SKILL.md per skill; the session skills are gu-wtf-plan, gu-wtf-ask, gu-wtf-spawn, gu-wtf-close, gu-wtf-implement, gu-claude-statusline
```

The hook scripts are in `hooks/`, next to `hooks.json`; `libexec/hooks/` holds the git hooks that `gu lock` installs.
They are different things with the same word in their name.

Everything a skill or a hook needs stays inside this folder, because a marketplace install copies the plugin
folder alone. That is why the plugin carries its own config reader instead of using a library from the
repository.

Run the tests from the repository root. They need no network, and every repository they create is a
throwaway under one temp directory:

```bash
/bin/bash tests/test-gu-wtf.sh
tests/test-gu-docs.sh
tests/test-bootstrap.sh
```

Rules for a change:

- Bash 3.2 only (the shell macOS ships): no `${var,,}`, no `mapfile`, no `readlink -f`, no associative arrays.
- `shellcheck` is clean; `scripts/shell-files.sh --lint` finds every shell file by itself.
- No `jq`. JSON goes through `scripts/hook-json.sh`.
- Every option is a `--long-flag`; the only short flags are `-f`, `-r` and `-n` (the same as `--dry-run`).
- The name rule changes in `scripts/naming.sh` and nowhere else.
- No personal path, address or private name in any file, test or commit; `bin/env-scan` checks it.
- A new feature is a skill, a command or a script in this plugin. This repository has one plugin, `gu@good-utils`.

Compatibility: the `WorktreeCreate` hook relies on Claude Code accepting a linked worktree that a hook creates
under the repo's own `.claude/worktrees/`. That is not confirmed for every Claude Code version. If
`claude --worktree <name>` aborts after you install the plugin, run `claude plugin disable gu@good-utils`, which
restores Claude Code's own behaviour (and switches off every `gu` skill with it), and report the version.

## Release

There is one plugin and one version. A release makes the tag, `plugins/gu/VERSION` and the `version` in
`plugins/gu/.claude-plugin/plugin.json` the same string, and a test fails when they differ. Never edit them by hand
to release. See [docs/release.md](../../docs/release.md) for how a release is cut.
