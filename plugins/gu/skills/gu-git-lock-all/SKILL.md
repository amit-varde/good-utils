---
name: gu-git-lock-all
description: /gu-git-lock across every repo under ~/work - freeze all of them at once against commits, branch switches, resets, pulls and pushes. Use for "/gu-git-lock-all", "lock everything", "freeze all my repos", "read-only across work".
argument-hint: "[--level git|files|full] [--recursive] [--reason TEXT]"
---

# Lock every repo

Run the /gu-git-lock skill over every repo under `$WORK`: read `${CLAUDE_PLUGIN_ROOT}/skills/gu-git-lock/SKILL.md` and
follow it, adding `--all-repos` to the `gu lock` call.

This freezes the whole tree, so the confirmation is stricter than the single-repo one: **list every
repo by name** (from `gu lock --status --all-repos`), with the level and what it blocks, and get an
explicit yes on that list before running anything. Say which repos are already locked and will be
left as they are. Report the undo (`/gu-git-unlock-all`) at the end.
