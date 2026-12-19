---
name: gu-git-pins
description: Audit a repo's submodule pointers with `gu pins` - the SHA, tag and tracking mode of each submodule, whether origin has the recorded commit, and whether .gitmodules pins or tracks the expected branch. Read-only. Use for "/gu-git-pins", "are my submodules pinned", "check the submodule pointers", "is this gitlink pushed", "which submodules track a branch".
argument-hint: "[--require-reachable] [--require-pinned | --require-branch NAME]"
---

# Submodule pins (gu pins)

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).
The reference is the `gu pins` section of `docs/dev.md` in the good-utils repo.

1. Run `gu pins --report` from the repo (the nearest directory with a `.gitmodules`). Add the checks
   the user asked for: `--require-reachable` (is each gitlink on the submodule's origin; use
   `allowed_domains: github.com`), `--require-pinned` (no `branch` in `.gitmodules`, for a release),
   or `--require-branch NAME` (every submodule tracks `NAME`, for a work branch). The last two
   exclude each other.
2. Summarise the report as a table: path, short SHA, tag, `pinned` or `branch:<name>`.
3. Each `error:` line is a finding. Fixes:

| Finding | Fix |
|---|---|
| gitlink is not on the origin remote | push the submodule commit first (/gu-git-push in the submodule), then commit the pointer |
| `.gitmodules tracks branch` (with `--require-pinned`) | check out a tag in the submodule, drop the `branch` key, `git add <path>` |
| declares another branch (with `--require-branch`) | `gu dev finish` in a `gu dev` workspace (/gu-git-dev), or set the branch and `git submodule update --remote` |
| `could not reach origin` (warning) | network or sandbox; re-run with github.com allowed |

Exit 2 means the repo could not be inspected (no `.gitmodules`, a submodule not checked out:
`git submodule update --init`) or Python 3.11+ is missing; `gu pins` prints the install command, as
/gu-git-dev describes. It writes nothing, so there is nothing to undo.
