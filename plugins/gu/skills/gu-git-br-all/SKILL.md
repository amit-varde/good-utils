---
name: gu-git-br-all
description: /gu-git-br across every repo under ~/work - one branch inventory for all of them, and deleting merged, squash-merged or gone branches repo by repo. Use for "/gu-git-br-all", "branches in all my repos", "clean up merged branches everywhere", "which branches can I delete anywhere".
argument-hint: "[--list|--delete] [--all]"
---

# Branches across every repo

Run the /gu-git-br skill over every repo under `$WORK`: read `${CLAUDE_PLUGIN_ROOT}/skills/gu-git-br/SKILL.md` and follow
its **List** and **Delete** sections.

`gu br` works on one repo, so loop it: `gu br --list <repo>` for each repo from
`gu ws --all-repos` (its first column), and label every row with its repo. Summarize by kind across
the whole tree (how many `LOCAL_MERGED`, `LOCAL_GONE`, `LOCAL_UNPUSHED` and where), not repo by repo.

`--switch` and `--create` are not part of this skill: they act on one checkout. For those use
`/gu-git-br <repo>`. Deleting stays one repo at a time with its own confirmation - never one yes for the
whole tree - and `LOCAL_UNPUSHED` is never pre-selected. Skip `LOCKED` repos and say so.
