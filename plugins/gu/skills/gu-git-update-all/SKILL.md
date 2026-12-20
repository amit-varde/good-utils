---
name: gu-git-update-all
description: /gu-git-update across every repo under ~/work - fetch all, fast-forward the repos that are behind and not ahead in one confirmed batch, then walk through dirty, diverged, detached or conflicting ones one at a time. Never forces, resets or discards local edits. With --to <branch> it switches every repo to that branch first. Use for "/gu-git-update-all", "update all my repos", "pull everything", "sync all repos", "put every repo on main".
argument-hint: "[--to <branch>] [--recursive <depth>] [--dry-run]"
---

# Update every repo

Run the /gu-git-update skill over every repo under `$WORK`: read `${CLAUDE_PLUGIN_ROOT}/skills/gu-git-update/SKILL.md` and
follow it, adding `--all-repos` to the `gu ws --fetch --plan` call. Pass `--dry-run` and the
submodule depth (`--recursive <depth>` / `-r <depth>` / `--depth=<depth>`) through if given.
Everything else - the buckets, the one batch confirmation (submodule depth asked with it, once for
the whole sweep), the per-repo walk-through - is unchanged.

With `--to <branch>`, follow that skill's "Switching branches" section over every repo. Ask the
missing-branch question once for the whole sweep, listing the repos that lack the branch.
