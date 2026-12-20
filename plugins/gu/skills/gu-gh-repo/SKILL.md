---
name: gu-gh-repo
description: Repository housekeeping with git and gh - clone with submodules, fork and sync a fork, repo info, read a file on another branch, update or bump submodules. Use for "clone the X repo", "fork this", "sync my fork", "update submodules", "bump a submodule", "what's the default branch", "read a file on another branch". Branches themselves are /gu-git-br.
argument-hint: "[owner/name | repo] [--clone|--info|--fork|--submodules]"
---

# Repo housekeeping

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).
With a bare `/gu-gh-repo`, ask first: `Clone` · `Repo info` · `Fork` · `Update submodules` (also
`--clone`, `--info`, `--fork`, `--submodules`). One repo at a time: there is no `-all` twin,
because cloning, forking and bumping submodules each name one repo.

## Clone
Ask: location `~/work/<name>` · current dir; depth `Full with submodules` · `--depth 1` · `No submodules`.
Run `gh repo clone owner/name [dir] -- --recursive`. Relative submodule URLs (`../my-repo-1`) resolve
against the parent's org, so clone from the org, not a personal fork.

## Info
`gu ctx <repo>` for local state. Also: `gh repo view owner/name --json name,defaultBranchRef,visibility,url`,
`gh api repos/O/R/contents/<path>?ref=<branch> --jq .content | base64 -d` (read a file without cloning),
`gh api repos/O/R/branches/<b>/protection` (a 404 means none, or no access).

## Forks
`gh repo fork owner/name --clone --remote` (adds `upstream`), then `gu fork --wire <repo>` to disable pushing to
`upstream`. Syncing in either direction (pull the original in, send commits back, take from forks) is
`/gu-gh-fork-sync`: hand off to it.

## Branches
Not this skill: hand off to `/gu-git-br`, which lists them by what can safely go and does the
switching, creating and deleting (local and remote) with the safety checks. Branches that
belong to a worktree are `/gu-git-worktree`.

## Submodules
`gu ctx <repo>` shows moved and dirty submodules. Ask: `Update to the pinned commits` (`git submodule update --init --recursive`)
· `Bump to latest upstream` · `Bump to <sha>` (`git -C <sub> checkout <sha> && git add <sub>`, then commit).
Push a submodule change in its own repo before the parent's bump.

Admin actions (create, rename, archive, visibility, collaborators, protection) only on explicit request:
state the exact change and confirm.
