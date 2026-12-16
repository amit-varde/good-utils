# Imported from env

State record for the first import. The files below were copied, without history, from the
`amit-varde/env` repository at commit `1ef931595fc247f703f892fe8497a6a844117a59`, using
`git archive`, so each file is byte-identical to that commit except where this page says otherwise.
After this import, good-utils is the only home of these files. env does not track them again.

## What came over

| Path | From env | Change |
|---|---|---|
| `claude/skills/gu-*` (27 skills) and `claude/skills/gu-common` | same path, then moved | none in the import. The layout pull request moved them to `plugins/gu/` (see `plugins/gu/README.md`) |
| `bin/` env-scan, env-scan-commits, fname, fu-dos2unix, fu-open, fu-split-file, run-cmd, run-make, run-py, pydev, pypi-setup-project, pypi-validate-project, env-check, env-check-path | same path | none |
| `lib/` term-colors, main-checkout, yaml-subset, gh-conf, scan-patterns, release-conf, release-tag | same path | none |
| `lib/common.bash` | `lib/common.bash` | **trimmed**: 24 of its 86 functions, the generic ones (logging, prompts, help, file helpers, `main_checkout`). `editor_open` has no Cursor default |
| `tools/gh_ruleset.sh`, `tools/gh_pr_template.sh`, `gh/` defaults and templates | same path | none |
| `create_release.sh`, `lib/release-tarball.bash`, `docs/release.md`, `tests/test-release-backends.sh`, `tests/test-create-release.sh` and the fixtures `fake-gh` and `release-harness.bash` | same path (step 2.0.3) | The repo and branch are read from `origin` (or `RELEASE_REPO`), not from env's `env.conf`; the version is also written into `release.version_file` and `release.version_json`; the gate guards are the `release.guards` list; each release is recorded in `release.log` (was env's `~/.setup-env.log`); state is `.git/gu-release`; the submodule-pin text is gone. `lib/release-tarball.bash` builds the file list of `release.tarball_manifest` (step 2.1.2; `packaging/manifest-cli.yaml`), or the whole tag without one |
| `CHANGELOG.md` | env's was the tool's own output | `create_release.sh` writes it: it holds `# Changelog` and one generated section per release. The import-time notes moved to `docs/migrating-from-env.md` |
| `scripts/shell-files.sh`, `blocklist.example` | same path | none |
| `identities.yaml` | same path | **narrowed**: only the GitHub noreply identity and GitHub's own web-UI committer are allowed. env also allows a personal-domain address |
| `tests/` 9 tests | same path | none |
| `.github/workflows/ci.yml` | `.github/workflows/ci.yml` | **rewritten** for what this repo holds |

## What stayed in env

Machine setup (`setup-env.sh`, `tools/install_*.sh`, dotfiles, ssh, Cursor and shortcut tools,
`env-doctor`, `env-prompt`, `env-toolcheck.sh`, `pin-env-repo.sh`, `default-browser`), the
`env-ssh` skill, env's release configuration, and the workflows that name employers or customers.
The `gu-push` and `gu-update` wrappers were dropped: `gu push` and `gu update` do the same work.

## Left for later pull requests

| Item | Why it is not here |
|---|---|
| Tests for `gu br`, `gu push`, `gu update --to`, `gu worktree`, update plan | **Imported** from env commit `3e255e2`, rewritten against `gu <verb>`. Dropped: the checks of the `gu-push` wrapper (`-h`, `-y`, `-f` without asking), of the `gu-update` wrapper (the `--all` sweep and its prompt), of env's `alias` file, and of the depth `gu-update` passed on. `gu push -n` and `--message-file`, and `gu update --to <branch> -f` falling back to a `master` default, are checked on `gu` itself |
| Test for the main checkout | It calls env's `env-doctor` and `ci.yml`. It needs rewriting |
| Tests for release config, release notes, release tags and the yaml subset | **Imported** (release plan step 2.0.1), against this repo's own `release.yaml`. The checks that the git backend and `create_release.sh` use the tag and notes modules arrived with the script (step 2.0.3) |
| Test for the shell-file list | Still env's. It reads env's file layout |
| `lib/release-{backend,git,gh,pr}.bash` | **Imported** (step 2.0.2). Two changes from env: the untracked paths set aside before the worktree gate come from an optional `release.aside` list in `release.yaml` (env hard-coded its own local tool install), and the state directory is `.git/gu-release` (was `.git/env-release`) |
| Drift test between this `lib/common.bash` and env's | The shared functions must stay identical in both repos. The test runs in env's CI, which can fetch this file |
| The `$BU` variable and `bu_print` | Named after the old bu repo. A rename touches every tool and test |
