---
name: gu-git-worktree-all
description: /gu-git-worktree across every repo under ~/work - list every linked worktree with its PR and status, clean up the ones whose PR was merged, and gather stray worktrees into place. Use for "/gu-git-worktree-all", "list all worktrees", "clean up merged worktrees everywhere", "prune worktrees in all repos".
argument-hint: "[--list|--cleanup|--reset] [--fetch] [--gh] [--apply]"
---

# Worktrees across every repo

Run the /gu-git-worktree skill over every repo under `$WORK`: read
`${CLAUDE_PLUGIN_ROOT}/skills/gu-git-worktree/SKILL.md` and follow its **List**, **Clean up** and **Gather** sections,
adding `--all-repos` to the `gu worktree` calls (`gu worktree --list --all-repos --fetch --gh`).

Group the summary by repo, one line per worktree. `--add` and `--move` (rename) are not part of this skill:
they name one repo and one branch, so use `/gu-git-worktree <repo>`. Removal keeps its per-worktree
confirmation, and the rule about never removing the worktree this session runs in still holds.
