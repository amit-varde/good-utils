# good-utils: the gu skills and command

Claude Code skills for GitHub and multi-repo work under `$WORK`, built as one kit:

- **Skills** (`../skills/*/SKILL.md`, run as `/gu-<category>-<function>`) hold the judgement: which question to ask, what to recommend, when to stop.
- **`gu`** (`../bin/gu` + `cmd/*.sh` + `lib.sh`) holds the mechanics: gathering facts, classifying them, safety checks.
  It prints compact `|`-separated rows or `key: value` lines, so a skill makes one call instead of ten.
- **`CONVENTIONS.md`** holds the rules every skill shares (scope, options, questions, safety, sandbox,
  handoffs), written once.

**One convention, everywhere.** A skill's name says what it covers: `/gu-<category>-<fn>` is the repo you are
in, `/gu-<category>-<fn> <repo>...` the ones you name, `/gu-<category>-<fn>-all` every repo under `$WORK` (it passes
`--all-repos`). Every option is a `--long-flag`, verbs included: `gu br --switch`, `gu fork --pull`,
`gu worktree --cleanup`, `gu lock --status`, `gu prs --mine`. The positional verbs still work, so
nothing anyone has typed before breaks. `lib.sh` owns both halves of this - `repos_from_args` for the
scope and `gu_subcmd` for the verbs - so no command parses them for itself.

While the plugin is enabled, `gu` is on Claude's `PATH` (the plugin's `bin/`). For your own terminal, install
the same command with Homebrew, so you can run what the sandbox blocks: `! gu lock my-repo-1`.
`gu --version` prints "good-utils <version>", and `gu --prefix` prints where it is installed.
On a terminal, `gu` aligns its `|` tables and colors states (`pretty.awk`); piped or captured, as skills
run it, the output stays plain `|` rows. `GU_COLOR=always|never` or `NO_COLOR=1` overrides that.
`GU_STATUS=1` makes it end with `git status` for the repos it touched (off by default).

## Skills and the gu commands they use

| Skill | For | gu |
|---|---|---|
| /gu-git-status, /gu-git-status-all | status of a repo, or of every repo and submodule | `ws` |
| /gu-git-update, /gu-git-update-all | safely update this repo, named repos, or all, optionally switching branch | `ws --plan`, `update` |
| /gu-git-lock, /gu-git-lock-all, /gu-git-unlock, /gu-git-unlock-all | freeze or unfreeze repos | `lock`, `unlock` (`lock --status`) |
| /gu-git-push, /gu-git-push-all | commit and push to the right branch | `push`, `ctx`, `readme`, `ws` |
| /gu-gh-pr-create | open a PR (titled after its worktree) | `ctx`, `push`, `pr` |
| /gu-gh-pr-status, /gu-gh-pr-status-all | PR and CI state, failure diagnosis | `prs`, `pr`, `threads`, `ci` |
| /gu-gh-pr-feedback | update, address review comments, push | `pr`, `ctx`, `threads`, `push` |
| /gu-gh-pr-review | review someone's PR | `prs --review`, `pr` |
| /gu-gh-merge | merge a PR or branch, then clean up its worktree | `prs --here`, `br`, `pr`, `readme`, `ci`, `worktree` |
| /gu-gh-actions | runs, logs, reruns, dispatch, YAML | `ctx`, `ci` |
| /gu-gh-release | versions, notes, releases | `release`, `ci` |
| /gu-git-br, /gu-git-br-all | branches: list, switch, create, delete (local and remote) | `br` |
| /gu-gh-repo | clone, fork, repo info, submodules | `ctx` |
| /gu-git-worktree, /gu-git-worktree-all | add, list, rename, and clean up linked worktrees | `worktree`, `ctx` |
| /gu-gh-fork-sync, /gu-gh-fork-sync-all | pull the original into a fork, send commits back, take from forks (PRs) | `fork`, `worktree`, `readme`, `pr` |
| /gu-gh-issues | find, file and triage issues | `ctx` |
| /gu-gh-login | fix gh/git authentication | `auth` |
| /gu-git-dev | branch, version and release workflow for a product repo and the submodules its `workspace.yaml` lists | `dev` |
| /gu-git-pins | audit a repo's submodule pointers: pinned or tracking, and pushed | `pins` |
| /my-claude-spend (a command, not a skill) | estimated cost per session, as a tree | `spend` |
| /gu-wtf-plan, /gu-wtf-ask, /gu-wtf-spawn, /gu-wtf-close, /gu-wtf-implement, /gu-claude-statusline | one name for a session, its worktree and its branch; child sessions; close; implement a plan; a status line | none: they run `scripts/` and `bin/spawn` |
| /gu-claude-wizard | write an interactive bash script for the steps only a person can do (credentials, CI secrets, dashboards) | none |
| /gu-claude-surface-for-decisions | turn every open question in the work into a clickable choice with a recommendation | none |

The session skills call the scripts in `scripts/`, not `gu`. The last two rows are general helpers and do not call `gu` either. A `-all` skill is ten lines: it reads its parent's SKILL.md and sets the scope. It exists only where
a tree-wide sweep means something; `gu-gh-merge`, `gu-gh-pr-create`, `gu-gh-pr-feedback`, `gu-gh-pr-review`,
`gu-gh-actions`, `gu-gh-release`, `gu-gh-issues`, `gu-gh-repo`, `gu-gh-login`, `gu-git-dev` and `gu-git-pins` act on
one PR, run, release, checkout or workspace, so they have none.

`gu help` lists every command with its usage.

`spend` is also written in Python (`py/spend`, run through `py/run-spend.py`); see
[Session cost](../README.md#session-cost).

`dev` and `pins` are the two commands written in Python (`py/release_mgt`, run through
`py/run-release-mgt.py`); `py/python.bash` checks for Python 3.11+ (and pyyaml, for `dev`) first and
names the install command when one is missing. See `docs/dev.md` in the good-utils repo.

## Adding a command

1. Create `cmd/<name>.sh`. Its first line is `#: <usage> - <summary>` (shown by `gu help`); it defines `main()` and uses
   `lib.sh` helpers: `resolve_repo`, `repos_from_args`, `gu_subcmd`, `ws_repos`, `submodules`, `branch`, `upstream`,
   `behind_ahead`, `default_branch`, `n_dirty`, `op_in_progress`, `lock_level`, `slug`, `fetch_all`,
   `ghq` (a gh call with classified errors), `protected`, `JQ_CI`, `kv`, `gu_force`.
   If it can cover more than one repo, take its repos from `repos_from_args` (which handles `--all-repos`)
   and accept `--all-repos` in the flag loop; if it has verbs, route them through `gu_subcmd` so each has
   a `--flag` spelling. Never add a short flag: `-f`, `-r` and `-n` are the only three, and a further one needs
   CONVENTIONS.md changed first. Never parse `-f` yourself either - `bin/gu` strips it before your flag
   loop runs; if your command asks something or has a git-level force, read `gu_force` and honour the hard
   stops CONVENTIONS.md lists.
2. Print `|` rows and `key: value` lines; `pretty.awk` makes them readable on a terminal, so don't add color in
   the command. Keep it bash 3.2-safe: no here-docs or here-strings, and no `set -u` with arrays. It must be read-only unless it's an action command.
3. Reference it from the skill that needs it, and add it to the table above.
