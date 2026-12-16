# gu (good-utils)

Git and GitHub workflow skills for Claude Code, and the `gu` command behind them.

## Layout

| Path | Holds |
|---|---|
| `.claude-plugin/plugin.json` | Plugin id `gu`, display name `good-utils`, version |
| `skills/<name>/SKILL.md` | One skill per folder, run as `/gu:<name>` (for example `/gu:status`, `/gu:push`, `/gu:merge`) |
| `bin/gu` | The command. On Claude's PATH while the plugin is enabled; skills call plain `gu` |
| `libexec/` | What `gu` runs: `cmd/` (one file per command), `lib.sh`, `lib/`, `hooks/`, `CONVENTIONS.md`, and `py/` (the Python behind `gu dev` and `gu pins`, with `workspace.example.yaml`) |
| `VERSION` | The version `gu --version` prints. Must equal the version in `plugin.json` |

`gu --prefix` prints the plugin directory (or the install prefix, for a Homebrew install).
`libexec/lib/` is a copy of four files from the repo's `lib/`, because a plugin is installed as a copy of
this directory alone. `scripts/sync-libexec-libs.sh` keeps them identical, and CI checks it.

Start with [libexec/README.md](libexec/README.md) for the commands and
[libexec/CONVENTIONS.md](libexec/CONVENTIONS.md) for the rules every skill shares.

## Requirements

`git` and `gh`. `/gu:auth` signs `gh` in. `gu dev` and `gu pins` also need Python 3.11 or newer, and
`gu dev` needs pyyaml; both check first and print the install command. Claude Code only: claude.ai and Cowork do not install a plugin that has a `bin/` directory.
