# good-utils

Reusable developer tools, packaged as a Claude Code plugin.

**gu** is a set of Claude Code skills for everyday git and GitHub work, and the `gu` command behind
them. A skill holds the judgement (which question to ask, what to recommend, when to stop). `gu` holds the
mechanics: it gathers facts, classifies them and runs the safety checks, so a skill makes one call
instead of ten.

Status: **pre-release (0.1.0, not yet tagged).** Coming from env? Read [docs/migrating-from-env.md](docs/migrating-from-env.md) first. The release history is [CHANGELOG.md](CHANGELOG.md).
A Homebrew formula for the `gu` command alone is planned and does not exist yet.

## Install

In Claude Code:

```text
/plugin marketplace add amit-varde/good-utils
/plugin install gu@gu
```

The plugin is named `gu` (shown as "good-utils"), so every skill runs as `/gu:<name>`, for example
`/gu:status`. While the plugin is enabled, the `gu` command is on the PATH of Claude's Bash tool.

From a checkout, to try a change before it is merged:

```bash
claude plugin marketplace add ./
claude plugin install gu@gu
```

Requirements: `git` and `gh` (`/gu:auth` signs `gh` in), and bash 3.2 or newer. `/gu:dev` and
`/gu:pins` also need Python 3.11 or newer, and `/gu:dev` needs pyyaml; they say how to install
whichever is missing. Claude Code only:
claude.ai and Cowork do not install a plugin that has a `bin/` directory.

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
| `.claude-plugin/marketplace.json` | The marketplace that lists the plugin |
| `bin/`, `lib/`, `tools/`, `gh/` | Standalone shell utilities, and the libraries and templates they use |
| `tests/`, `scripts/` | Tests (shell, and `tests/py` for the Python behind `gu dev`) and the scripts CI runs |
| `docs/` | Provenance notes, the release process, and the `gu dev` reference |

## Contributing

Every change goes through a pull request. CI scans the files, the commits and the pull request's
title and body for secrets, personal paths and email addresses, and private names, then runs the tests
and installs the plugin on a clean machine. Commits use the author's GitHub noreply address.

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). The `wizard` skill is adapted from
[mattpocock/skills](https://github.com/mattpocock/skills) under the MIT License; see
`plugins/gu/skills/wizard/UPSTREAM-LICENSE`.
