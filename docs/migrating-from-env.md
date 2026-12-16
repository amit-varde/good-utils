# Migrating from env's gu skills

Until 0.1.0, the `gu-*` skills and the `gu` command lived in the author's env repository and ran from
`~/.claude/skills`. good-utils is that code, imported without history and repackaged as the Claude Code
plugin `gu` (see [imported-from-env.md](imported-from-env.md) for what came across and what changed on
the way). This page is for anyone who used the skills from env.

## What changed

These changes are relative to the `gu-*` skills as they ran from env. Anyone who used them needs to
act once. Nothing here affects a first-time user.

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
- **The `bin/` tools find their own libraries.** Each loads them from its own location, whatever
  `$BU` holds in your shell, so they run from an install and not only from a checkout.
- **`env-scan` and `env-scan-commits` take the repository to scan.** `--repo DIR`, else `$BU` when it
  is set, else the repository you are in. `env-scan-commits` reads `identities.yaml` from that
  repository and stops with exit 2 without one (or take `--conf FILE`).
- **`env-check` hides secrets.** A variable whose name contains TOKEN, SECRET, PASSWORD, PASSWD, KEY or
  CREDENTIAL shows as `(hidden)`; `--show` prints it. A name that is not a plain identifier is refused.
- **`fu-open` has no built-in editor.** A mapped app that is not installed falls back to the system
  opener.

## Known gaps

- Some of env's tests were not imported because they depended on env-only files. Those of `gu br`,
  `gu push`, `gu update --to`, `gu worktree` and the update plan are back, rewritten against
  `gu <command>`; [imported-from-env.md](imported-from-env.md) lists what is still missing.
- No Homebrew formula and no release tarball yet.

The release history, one section per release, is [CHANGELOG.md](../CHANGELOG.md). It is written by
`create_release.sh` (see [release.md](release.md)) and is not edited by hand.
