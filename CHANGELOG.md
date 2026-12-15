# Changelog

All notable changes to good-utils are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project follows
[Semantic Versioning](https://semver.org/). The plugin's version is the one in
`plugins/gu/VERSION`, which must equal `version` in `plugins/gu/.claude-plugin/plugin.json`.

## [Unreleased]

## [0.1.0] - not yet released

First release. The `gu` skills and command were imported, without history, from the author's env
repository (see [docs/imported-from-env.md](docs/imported-from-env.md)) and repackaged as a Claude Code
plugin.

### Breaking

These changes are relative to the `gu-*` skills as they ran from env. Anyone who used them needs to
act once. Nothing in 0.1.0 is breaking for a first-time user.

- **Skills are renamed from `/gu-<name>` to `/gu:<name>`.** The plugin is named `gu`, and Claude
  Code puts the plugin's name before the colon. Only the separator changes, so `/gu-pr-status-all` is
  now `/gu:pr-status-all`. `/gu-common` is not a skill any more; its rules are
  `plugins/gu/libexec/CONVENTIONS.md`.
- **The `gu-push` and `gu-update` command wrappers are removed.** Use `gu push` and `gu update`, which do
  the same work.
- **`gu` is found on the PATH, not at `~/.claude/skills/gu-common/bin/gu`.** While the plugin is enabled
  its `bin/` is on the PATH of Claude's Bash tool. Anything that called the old path must call `gu`.
  `gu --prefix` prints where the plugin is installed.
- **env's shell aliases for gu (`gu-ws` and the like) are not shipped.** They are part of env's
  machine setup and stay there.
- **To migrate:** install the plugin (see the README), then delete the old skill folders
  `~/.claude/skills/gu-*`, or both sets will answer. Repos locked with the old `/gu-lock` stay locked
  and `/gu:unlock` releases them: the on-disk lock folder (`<gitdir>/gu-lock/`) is unchanged.

### Added

- The `gu` plugin: 29 skills and the `gu` command, installable from the marketplace in this repository
  (`/plugin marketplace add amit-varde/good-utils`, then `/plugin install gu@gu`).
- `gu --version` prints `good-utils <version>`, and `gu --prefix` prints the install directory.
- Two general skills: `/gu:wizard` (adapted from mattpocock/skills, MIT) writes an interactive bash
  script for the steps only a person can do, and `/gu:surface-for-decisions` turns open questions into
  choices with a recommendation.
- Shell utilities: `env-scan` and `env-scan-commits` (secret, path, email and blocklist scans of files and
  commit identities), `fname`, `fu-dos2unix`, `fu-open`, `fu-split-file`, `run-cmd`, `run-make`, `run-py`,
  `pydev`, `pypi-setup-project`, `pypi-validate-project`, `env-check` and `env-check-path`.
- `gu fork --status` reads follow-ups from an optional `.gu/fork.yaml` in the fork (`watch` entries are
  regular expressions over incoming files, `hint` entries say what to do). It replaces the setup wiring
  for env's own repository that was written into the command. A hint is text and is never run.
- `release.yaml`: the release settings `gu release` reads (tag prefix `v`, major version 0, the CI workflow
  that gates a tag), with tests for its reader, the YAML subset it uses, tag filtering and the version rule.
- The release libraries `lib/release-{backend,git,gh,pr}.bash` (which tool performs a release, and the
  release pull request), with an optional `release.aside` list in `release.yaml` for untracked local paths
  to move out of the worktree during a release. The release script that uses them follows.
- CI that fails closed: file, commit and pull request text scans plus gitleaks, shellcheck, the
  tests on Linux and macOS, `claude plugin validate --strict`, and an install of the plugin on a clean
  machine.

### Known gaps

- Twelve of env's tests were not imported because they depended on env-only files. They return rewritten
  against `gu <command>`.
- No Homebrew formula and no release tarball yet.
