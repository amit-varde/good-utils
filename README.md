# good-utils

Reusable developer tools, packaged as one Claude Code plugin.

**gu** is a set of Claude Code skills for everyday git and GitHub work, and the `gu` command behind
them. A skill holds the judgement (which question to ask, what to recommend, when to stop). `gu` holds the
mechanics: it gathers facts, classifies them and runs the safety checks, so a skill makes one call
instead of ten.

It also holds the **session skills** ("WorkTree with Forks"): they give a session, its worktree and its branch
one name, start every session by asking for it, and fan independent steps out to child sessions. See
[plugins/gu/README.md](plugins/gu/README.md#session-skills).

`gu@good-utils` is the only plugin in this repository. Every feature built from now on is a skill, a command or a script
in it.

The current version is on the [latest release](https://github.com/amit-varde/good-utils/releases/latest) page, and the
release history is [CHANGELOG.md](CHANGELOG.md). Coming from env? Read
[docs/migrating-from-env.md](docs/migrating-from-env.md) first.
The command line (`gu` and the tools in `bin/`) also builds into a tarball; see
[Command-line package](#command-line-package).

## Install

The `gu` command (with [Homebrew](https://brew.sh)) and the Claude Code plugin are two installs. One line does
both, from a shell:

```bash
brew install amit-varde/tap/gu && claude plugin marketplace add amit-varde/good-utils && claude plugin install gu@good-utils
```

To upgrade both later:

```bash
brew update && brew upgrade amit-varde/tap/gu && claude plugin marketplace update good-utils && claude plugin update gu@good-utils
```

Then start a new Claude Code session, so that it loads the plugin. `gu --version` prints the version of the
command and `claude plugin list` that of the plugin. The upgrade line is for this GitHub install; if you installed
from a checkout, pull it and run `./setup.sh --upgrade`. Without Homebrew, see
[Command-line package](#command-line-package).

To install the plugin alone, in Claude Code:

```text
/plugin marketplace add amit-varde/good-utils
/plugin install gu@good-utils
```

The marketplace was called `gu` before 0.3.0. An install made then stays under that name until it is moved:
from a checkout run `./setup.sh --upgrade`, adding `--from github` if you added the marketplace from GitHub, or see
[Coming from `gu@gu`](docs/migrating-from-env.md#coming-from-gugu).

The plugin is named `gu` (shown as "good-utils"). Every skill is named `gu-<category>-<function>` and you type
it as it is, for example `/gu-git-status` (the full id `gu:gu-git-status` works too). While the plugin is enabled,
the `gu` command is on the PATH of Claude's Bash tool.
The session skills (`/gu-wtf-plan`, `/gu-wtf-ask`, `/gu-wtf-spawn`, `/gu-wtf-close`,
`/gu-wtf-implement` and `/gu-claude-statusline`) are part of the same plugin.

From a checkout, to try a change before it is merged, add the marketplace by its **full path** (a relative
`./` depends on where you happen to be):

```bash
claude plugin marketplace add /full/path/to/good-utils
claude plugin install gu@good-utils
```

Or let the checkout do it, with one of two scripts:

- [bootstrap.sh](#bootstrapsh) installs everything: the plugin, and the `gu` command and the tools on your PATH.
- [setup.sh](setup.sh) installs the marketplace and `gu@good-utils` at user scope, and when they are already installed it
  offers to upgrade them (`--upgrade` takes the offer without asking, `--dry-run` prints every command and runs
  none, `--uninstall` removes them). `--statusline` also installs the status line, or refreshes a stale copy, and
  never replaces a status line you already have. If the `good-utils` marketplace is already added from another source (the
  GitHub URL, say), it shows both sources and asks once before swapping it; `--replace-source` answers yes. It also
  offers to remove a leftover `gu-wtf` plugin, the name the session skills were first published under, because beside
  `gu@good-utils` it would run the same hooks twice. What it removes is listed in [setup.yaml](setup.yaml).

```bash
./setup.sh
```

Requirements: `git` and `gh` (`/gu-gh-login` signs `gh` in), and bash 3.2 or newer. `/gu-git-dev` and
`/gu-git-pins` also need Python 3.11 or newer, and `/gu-git-dev` needs pyyaml; they say how to install
whichever is missing. `gu spend` needs the same Python and pyyaml, and `npm` for `gu spend setup`. The session skills' hooks and status line need `python3`. Claude Code only:
claude.ai and Cowork do not install a plugin that has a `bin/` directory.

## bootstrap.sh

[bootstrap.sh](bootstrap.sh) installs everything this repository offers, from a checkout. Run it from the main
checkout, not from a worktree: the marketplace and the links point into that folder.

```bash
./bootstrap.sh
```

| Step | What it does | Skipped by |
|---|---|---|
| Prerequisites | Checks `git`, `gh`, `python3` (3.11 or newer), `pyyaml` and `claude`, and prints the install command for each one that is missing. It installs none of them. | never |
| The plugin | Runs `setup.sh`: the marketplace by full path, `gu@good-utils`, upgrades, the swap of another source (one question), a leftover `gu-wtf` plugin, and the status line as one more item of that question | `--no-plugin`, `--no-statusline` |
| The commands | Links `gu` and every tool in `bin/` into `~/.local/bin`, **only when no `gu` is on your PATH** (so a Homebrew `gu` is never shadowed), after writing the list of links to `~/.local/share/gu/bootstrap-links.txt` | `--no-link` (`--link` forces it) |

Options: `-f` takes the recommended answers (it does not answer the marketplace swap; pass `--replace-source`),
`-n` prints every change and makes none, `--from checkout|github` picks the marketplace source, `--prefix DIR`
links into `DIR/bin`, `-h` prints the usage. `./bootstrap.sh --uninstall` removes the links it made, then runs
`setup.sh --uninstall`. It edits no shell startup file: if `~/.local/bin` is not on your PATH it says what to
add. Exit status: 0 done, 1 not done (the reason is printed; a missing prerequisite counts), 2 bad usage.
Its settings (`link_prefix`, `min_python`) are in [setup.yaml](setup.yaml).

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

Run `/gu-<category>-<function>`. The category says what a skill works on: `git` is local repositories and
worktrees, `gh` a GitHub object or account, `wtf` a session, its worktree and branch, and `claude` other Claude
Code helpers. Where a sweep means something, a skill has an `-all` twin that covers every repo under `$WORK`.

| Area | Skills |
|---|---|
| See where things stand | `gu-git-status`, `gu-git-status-all`, `gu-gh-pr-status`, `gu-gh-pr-status-all` |
| Keep repos current | `gu-git-update`, `gu-git-update-all`, `gu-gh-fork-sync`, `gu-gh-fork-sync-all` |
| Ship a change | `gu-git-push`, `gu-git-push-all`, `gu-gh-pr-create`, `gu-gh-pr-feedback`, `gu-gh-merge`, `gu-gh-release` |
| Product releases across submodules | `gu-git-dev`, `gu-git-pins` ([docs/dev.md](docs/dev.md)) |
| Review | `gu-gh-pr-review`, `gu-gh-issues`, `gu-gh-actions` |
| Branches and worktrees | `gu-git-br`, `gu-git-br-all`, `gu-git-worktree`, `gu-git-worktree-all`, `gu-gh-repo` |
| Protect a repo | `gu-git-lock`, `gu-git-lock-all`, `gu-git-unlock`, `gu-git-unlock-all` |
| Set up | `gu-gh-login`, `gu-claude-wizard`, `gu-claude-surface-for-decisions` |

[plugins/gu/libexec/README.md](plugins/gu/libexec/README.md) says which `gu` command each skill uses.
[plugins/gu/libexec/CONVENTIONS.md](plugins/gu/libexec/CONVENTIONS.md) holds the rules every skill
shares: scope, options, questions, safety and the sandbox, then the rules of the session skills.

### Session skills

The [plugin README](plugins/gu/README.md#session-skills) and the [guide](docs/wtf.md) say more.

| Skill | Does |
|---|---|
| `gu-wtf-plan` | Names the session, its worktree and its branch once, plans in rounds of questions, then builds in the right place |
| `gu-wtf-ask` | Starts a child session cut from this branch's tip; it commits and never pushes |
| `gu-wtf-spawn` | Starts an independent session in its own worktree, from the default branch |
| `gu-wtf-close` | Archives a finished session and, after one question, removes its worktree and branch |
| `gu-wtf-implement` | Implements a plan document with parallel sessions and subagents, showing steps, time and estimated cost |
| `gu-claude-statusline` | Adds a Claude Code status line (model, session cost, context bar, time, 5-hour limit), after a question; with a status line of your own it offers to compose, replace or keep (`/gu-claude-statusline`) |

### Session cost

`/my-claude-spend` (or `gu spend` in a terminal) shows the estimated cost of each session, with forks and started
sessions nested under their parent. Run `gu spend setup` once first. The
[plugin README](plugins/gu/README.md#session-cost) says what is counted and where it is kept.

## Safety

Reads are free. Skills ask before anything outward-facing or hard to undo (push, pull request, merge,
delete, release, workflow run). `-f` answers the questions with the recommended defaults but never
passes a hard stop: a locked repo, an operation in progress, a protected branch, a secret found, a
conflict. Skills never use `--force`, `--no-verify`, `reset --hard` or `branch -D` unless you name it.
The full rules are in CONVENTIONS.md, linked above.

## Repository layout

| Path | Holds |
|---|---|
| `plugins/gu/` | The plugin: skills (including the session skills), the `gu` command, the hooks and what they run. See [plugins/gu/README.md](plugins/gu/README.md) |
| `.claude-plugin/marketplace.json` | The marketplace, which lists the one plugin |
| `bin/`, `lib/`, `tools/`, `gh/` | Standalone shell utilities, and the libraries and templates they use |
| `packaging/` | What goes into the command-line tarball, and the Homebrew formula template |
| `install.sh` | The installer for that tarball, attached to each release |
| `bootstrap.sh` | Installs everything from a checkout: `setup.sh`, then the `gu` command and the tools on your PATH |
| `setup.sh`, `setup.yaml` | Installs the marketplace and the plugin at user scope, and offers to upgrade it; `setup.yaml` holds the leftover plugins to remove and bootstrap's settings |
| `.github/workflows/release.yml` | Publishes a pushed `v*` tag: the GitHub release and the Homebrew tap's pull request |
| `tests/`, `scripts/` | Tests and the scripts CI runs; [docs/tests.md](docs/tests.md) lists the shell tests |
| `docs/` | Installing, releasing and provenance notes; [docs/wtf.md](docs/wtf.md) is the guide to the session skills |

## Contributing

Every change goes through a pull request. CI scans the files, the commits and the pull request's
title and body for secrets, personal paths and email addresses, and private names, then runs the tests
and installs the plugin on a clean machine. Commits use the author's GitHub noreply address.

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). The `gu-claude-wizard` skill is adapted from
[mattpocock/skills](https://github.com/mattpocock/skills) under the MIT License; see
`plugins/gu/skills/gu-claude-wizard/UPSTREAM-LICENSE`.
