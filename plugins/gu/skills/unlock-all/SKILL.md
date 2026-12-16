---
name: unlock-all
description: /gu:unlock across every repo under ~/work - undo /gu:lock on all of them, restoring hooks, write access and group/other access. Use for "/gu:unlock-all", "unlock everything", "unfreeze all my repos".
argument-hint: "[--recursive]"
---

# Unlock every repo

Run the /gu:unlock skill over every repo under `$WORK`: read `${CLAUDE_PLUGIN_ROOT}/skills/unlock/SKILL.md`
and follow it, adding `--all-repos` to the `gu unlock` call.

List the `LOCKED` and `PARTIAL` repos with their level and reason first (`gu unlock --status --all-repos`) and get a
yes on that list: a reason like "tapeout freeze" is often still current for some of them, so offer
`Let me pick` (multiSelect) as well as all of them.
