---
name: gu-git-status-all
description: /gu-git-status across every repo under ~/work - one table of branch, behind/ahead, uncommitted work, stashes, rebases in progress, locks and submodules needing attention, with what to do about each. Use for "/gu-git-status-all", "status of all repos", "what's uncommitted in work", "which repos are behind", "check all my submodules".
argument-hint: "[--no-fetch] [--all]"
---

# Status of every repo

Run the /gu-git-status skill over every repo under `$WORK`: read `${CLAUDE_PLUGIN_ROOT}/skills/gu-git-status/SKILL.md`
and follow it, adding `--all-repos` to the `gu ws` call. Everything else - the findings table, the
order, the one-line summary - is unchanged.
