# good-utils

Reusable developer tools, packaged as Claude Code plugins.

**gu** is a set of Claude Code skills for everyday git and GitHub work, and the `gu` command behind
them. A skill holds the judgement (which question to ask, what to recommend, when to stop). `gu` holds the
mechanics: it gathers facts, classifies them and runs the safety checks, so a skill makes one call
instead of ten.

**gu-wtf** ("WorkTree with Forks") is a second plugin in the same marketplace. It gives a session, its
worktree and its branch one name, starts every session by asking for it, and fans independent steps out to
child sessions. See [plugins/gu-wtf/README.md](plugins/gu-wtf/README.md).

Status: **pre-release (0.1.0, not yet tagged).** Coming from env? Read [docs/migrating-from-env.md](docs/migrating-from-env.md) first. The release history is [CHANGELOG.md](CHANGELOG.md).
A tarball, an installer and a Homebrew formula for the command line (`gu` and the tools in `bin/`) are not
published yet; see [Command-line package](#command-line-package).

## Install

In Claude Code:

```text
/plugin marketplace add amit-varde/good-utils
/plugin install gu@gu
/plugin install gu-wtf@gu
```

The plugin is named `gu` (shown as "good-utils"), so every skill runs as `/gu:<name>`, for example
`/gu:status`. While the plugin is enabled, the `gu` command is on the PATH of Claude's Bash tool.
`gu-wtf` is optional; its skills run as `/gu-wtf:start`, `/gu-wtf:close` and so on.

From a checkout, to try a change before it is merged:

```bash
claude plugin marketplace add ./
claude plugin install gu@gu
claude plugin install gu-wtf@gu
```

Or let [setup.sh](setup.sh) do it: it installs the marketplace and every plugin in it at user scope, and
when they are already installed it offers to upgrade them (`--upgrade` takes the offer without asking,
`--dry-run` prints every command and runs none, `--uninstall` removes them). `--statusline` also installs the
gu-wtf status line, or refreshes a stale copy, and never replaces a status line you already have.

```bash
./setup.sh
```

Requirements: `git` and `gh` (`/gu:auth` signs `gh` in), and bash 3.2 or newer. `/gu:dev` and
`/gu:pins` also need Python 3.11 or newer, and `/gu:dev` needs pyyaml; they say how to install
whichever is missing. Claude Code only:
claude.ai and Cowork do not install a plugin that has a `bin/` directory.

## Command-line package

`gu` and the standalone tools also build into `gu-<version>.tar.gz`, which keeps this repository's
layout, so nothing needs configuring: `bin/<tool>` finds `lib/` beside it, and
`plugins/gu/bin/gu` finds its `libexec/`. The skills are not in it; they come with the plugin.

```bash
scripts/build-tarball.sh
```

This writes `dist/gu-<version>.tar.gz` and its `.sha256` from `HEAD`. The files are those listed in
[packaging/manifest-cli.yaml](packaging/manifest-cli.yaml).
[docs/release.md](docs/release.md) says how a release builds the same tarball.

On Linux, or a Mac without Homebrew, [install.sh](install.sh) installs that tarball into `~/.local` once
a release is published; it needs `git` and `gh` and edits no shell startup file.
[docs/install.md](docs/install.md) has the command, the options and how to uninstall.

## Skills

Run `/gu:<name>`. Where a sweep means something, a skill has an `-all` twin that covers every repo
under `$WORK`.

| Area | Skills |
|---|---|
| See where things stand | `status`, `status-all`, `pr-status`, `pr-status-all` |
| Keep repos current | `update`, `update-all`, `fork-sync`, `fork-sync-all` |
| Ship a change | `push`, `push-all`, `pr-create`, `pr-feedback`, `merge`, `release` |
| Product releases across submodules | `dev`, `pins` ([docs/dev.md](docs/dev.md)) |
| Review | `pr-review`, `issues`, `actions` |
| Branches and worktrees | `br`, `br-all`, `worktree`, `worktree-all`, `repo` |
| Protect a repo | `lock`, `lock-all`, `unlock`, `unlock-all` |
| Set up | `auth`, `wizard`, `surface-for-decisions` |

[plugins/gu/libexec/README.md](plugins/gu/libexec/README.md) says which `gu` command each skill uses.
[plugins/gu/libexec/CONVENTIONS.md](plugins/gu/libexec/CONVENTIONS.md) holds the rules every skill
shares: scope, options, questions, safety and the sandbox.

### gu-wtf skills

The [plugin README](plugins/gu-wtf/README.md) and the
[guide](docs/plugins/gu-wtf-plugin.md) say more.

| Skill | Does |
|---|---|
| `start`, `plan` | Names the session, its worktree and its branch once, plans in rounds of questions, then builds in the right place (`plan` is an alias of `start`) |
| `ask` | Starts a child session cut from this branch's tip; it commits and never pushes |
| `spawn` | Starts an independent session in its own worktree, from the default branch |
| `close` | Archives a finished session and, after one question, removes its worktree and branch |
| `statusline` | Adds a Claude Code status line (model, session cost, context bar, time, 5-hour limit), after a question; with a status line of your own it offers to compose, replace or keep (`/gu-wtf:statusline`) |

## Safety

Reads are free. Skills ask before anything outward-facing or hard to undo (push, pull request, merge,
delete, release, workflow run). `-f` answers the questions with the recommended defaults but never
passes a hard stop: a locked repo, an operation in progress, a protected branch, a secret found, a
conflict. Skills never use `--force`, `--no-verify`, `reset --hard` or `branch -D` unless you name it.
The full rules are in CONVENTIONS.md, linked above.

## Repository layout

| Path | Holds |
|---|---|
| `plugins/gu/` | The plugin: skills, the `gu` command and what it runs. See [plugins/gu/README.md](plugins/gu/README.md) |
| `plugins/gu-wtf/` | The second plugin: one name for a session, its worktree and its branch. See [plugins/gu-wtf/README.md](plugins/gu-wtf/README.md) |
| `.claude-plugin/marketplace.json` | The marketplace that lists both plugins |
| `bin/`, `lib/`, `tools/`, `gh/` | Standalone shell utilities, and the libraries and templates they use |
| `packaging/` | What goes into the command-line tarball, and the Homebrew formula template |
| `install.sh` | The installer for that tarball, attached to each release |
| `setup.sh` | Installs the marketplace and its plugins at user scope, and offers to upgrade them |
| `.github/workflows/release.yml` | Publishes a pushed `v*` tag: the GitHub release and the Homebrew tap's pull request |
| `tests/`, `scripts/` | Tests and the scripts CI runs |
| `docs/` | Installing, releasing and provenance notes; `docs/plugins/` has the gu-wtf guide |

## Contributing

Every change goes through a pull request. CI scans the files, the commits and the pull request's
title and body for secrets, personal paths and email addresses, and private names, then runs the tests
and installs the plugin on a clean machine. Commits use the author's GitHub noreply address.

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). The `wizard` skill is adapted from
[mattpocock/skills](https://github.com/mattpocock/skills) under the MIT License; see
`plugins/gu/skills/wizard/UPSTREAM-LICENSE`.
