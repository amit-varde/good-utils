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
| Tests for `gu br`, `gu push`, `gu update --to`, `gu worktree`, update plan, main checkout | They call the dropped wrappers or env's `alias` file, `env-doctor` or `ci.yml`. Each needs rewriting against `gu <verb>` |
| Tests for release config, release notes, release tags and the yaml subset | **Imported** (release plan step 2.0.1), against this repo's own `release.yaml`. The checks that `create_release.sh` and the git backend use the tag and notes modules join them with those files in steps 2.0.2 and 2.0.3 |
| Test for the shell-file list | Still env's. It reads env's file layout |
| `create_release.sh`, `docs/release.md`, `tests/test-release-backends.sh`, `tests/test-create-release.sh` and the fixtures `fake-gh` and `release-harness.bash` | Step 2.0.3. The harness and both tests run `create_release.sh`, so they arrive with it |
| `lib/release-tarball.bash` | Step 2.1.2, with the tarball manifest |
| `lib/release-{backend,git,gh,pr}.bash` | **Imported** (step 2.0.2). Two changes from env: the untracked paths set aside before the worktree gate come from an optional `release.aside` list in `release.yaml` (env hard-coded its own local tool install), and the state directory is `.git/gu-release` (was `.git/env-release`) |
| Drift test between this `lib/common.bash` and env's | The shared functions must stay identical in both repos. The test runs in env's CI, which can fetch this file |
| The `$BU` variable and `bu_print` | Named after the old bu repo. A rename touches every tool and test |
