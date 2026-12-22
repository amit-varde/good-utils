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

## Coming from `gu@gu`

In 0.3.0 the marketplace was renamed from `gu` to `good-utils`, so the plugin id is `gu@good-utils`. Claude
Code cannot rename a marketplace you have added, and adding the same source again keeps the old name, so an old
install has to be moved once. From a checkout:

```bash
git pull && ./setup.sh --upgrade
```

If you added the marketplace from GitHub rather than from this checkout, say so:

```bash
git pull && ./setup.sh --from github --upgrade
```

It removes the old marketplace and its plugins, adds `good-utils`, installs `gu` and keeps your own
`wtf.yaml`. Without a checkout, run these in Claude Code (a `wtf.yaml` of your own in
`~/.claude/plugins/data/gu-gu/` goes to `~/.claude/plugins/data/gu-good-utils/`, so copy it first):

```text
/plugin marketplace remove gu
/plugin marketplace add amit-varde/good-utils
/plugin install gu@good-utils
```

## Skill names in 0.3.0

Every skill is now named `gu-<category>-<function>`, so you type `/gu-<category>-<function>`; the full id
`gu:gu-<category>-<function>` works too. The categories are `git` (local repositories and worktrees), `gh` (a
GitHub object or account), `wtf` (a session, its worktree and branch) and `claude` (other Claude Code helpers).

- **The old names are removed.** There are no stubs or aliases, so an old command no longer answers. Update any
  note, script or prompt that types one.
- **`/gu:plan` is gone as a skill of its own.** `/gu-wtf-plan` replaces both it and `/gu:start`.
- **`gu` subcommands are unchanged.** `gu auth`, `gu worktree` and the rest keep their names; `/gu-gh-login` runs
  `gu auth`.

| Old | New |
|---|---|
| `/gu:status` | `/gu-git-status` |
| `/gu:status-all` | `/gu-git-status-all` |
| `/gu:update` | `/gu-git-update` |
| `/gu:update-all` | `/gu-git-update-all` |
| `/gu:push` | `/gu-git-push` |
| `/gu:push-all` | `/gu-git-push-all` |
| `/gu:br` | `/gu-git-br` |
| `/gu:br-all` | `/gu-git-br-all` |
| `/gu:worktree` | `/gu-git-worktree` |
| `/gu:worktree-all` | `/gu-git-worktree-all` |
| `/gu:lock` | `/gu-git-lock` |
| `/gu:lock-all` | `/gu-git-lock-all` |
| `/gu:unlock` | `/gu-git-unlock` |
| `/gu:unlock-all` | `/gu-git-unlock-all` |
| `/gu:dev` | `/gu-git-dev` |
| `/gu:pins` | `/gu-git-pins` |
| `/gu:pr-create` | `/gu-gh-pr-create` |
| `/gu:pr-feedback` | `/gu-gh-pr-feedback` |
| `/gu:pr-review` | `/gu-gh-pr-review` |
| `/gu:pr-status` | `/gu-gh-pr-status` |
| `/gu:pr-status-all` | `/gu-gh-pr-status-all` |
| `/gu:actions` | `/gu-gh-actions` |
| `/gu:auth` | `/gu-gh-login` |
| `/gu:issues` | `/gu-gh-issues` |
| `/gu:release` | `/gu-gh-release` |
| `/gu:repo` | `/gu-gh-repo` |
| `/gu:merge` | `/gu-gh-merge` |
| `/gu:fork-sync` | `/gu-gh-fork-sync` |
| `/gu:fork-sync-all` | `/gu-gh-fork-sync-all` |
| `/gu:plan` | `/gu-wtf-plan` |
| `/gu:start` | `/gu-wtf-plan` |
| `/gu:ask` | `/gu-wtf-ask` |
| `/gu:spawn` | `/gu-wtf-spawn` |
| `/gu:close` | `/gu-wtf-close` |
| (new) | `/gu-wtf-implement` |
| `/gu:statusline` | `/gu-claude-statusline` |
| `/gu:surface-for-decisions` | `/gu-claude-surface-for-decisions` |
| `/gu:wizard` | `/gu-claude-wizard` |

## Known gaps

- Some of env's tests were not imported because they depended on env-only files. Those of `gu br`,
  `gu push`, `gu update --to`, `gu worktree` and the update plan are back, rewritten against
  `gu <command>`; [imported-from-env.md](imported-from-env.md) lists what is still missing.
- No Homebrew formula and no release tarball yet.

The release history, one section per release, is [CHANGELOG.md](../CHANGELOG.md). It is written by
`create_release.sh` (see [release.md](release.md)) and is not edited by hand.
