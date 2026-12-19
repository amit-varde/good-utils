---
name: gu-git-push
description: Commit current changes and push them to the right branch safely - avoids protected/default branches, syncs a behind or diverged branch, handles submodules and forks, checks the README when pushing to main. Use for "/gu-git-push", "commit and push", "push this", "push my changes", "sync my branch".
argument-hint: "[repo] [--message TEXT] [--branch NAME] [-f]"
---

# Commit and push

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).

`gu push` does the mechanics and refuses what is risky; this skill decides what to ask.

## 1. Facts
`gu push --dry-run [repo]` is the first call: the branch, upstream, behind/ahead, protection,
the target branch it would use, the files it would stage and skip, the secret scan and the
README check, in one read-only pass. `gu ctx [repo]` adds what it does not print - the repo's
guides (AGENTS.md, CLAUDE.md, CONTRIBUTING.md) and recent commit subjects, which is what a
message in the repo's style is drafted from. Several repos changed? That is /gu-git-push-all,
which walks them one at a time (submodules before their parent).

`--message TEXT` is the commit message and `--branch NAME` the target branch. A bare
argument that looks like a branch name (no spaces, `type/topic`) is still taken as the
branch and anything else as the message, so an older habit keeps working.

## 2. Decisions (ask only those that apply; each option is the flag it becomes)
| When | Options (recommended first) |
|---|---|
| `ON DEFAULT`, or `protected: <b>=yes` | `--branch <type>/<topic>` · `--to-default` (only when protection is not `yes`; recommend for a personal repo with no PR flow) · `Cancel` |
| Unrelated, generated, binary or secret-looking files in the plan | `--path A --path B` (only these) · nothing (the default: every tracked change, never an untracked file) · `Let me pick` (multiSelect) |
| Message drafted (show it) | `--message "<subject>"` · `Edit` · `Split into several commits` (commit by hand, then `gu push` with no `--message`) |
| `diverged` (behind and ahead), because the remote moved | `--sync rebase` · `--sync merge` · `Stop` |
| `diverged` because **you** rewrote this branch (amend, rebase) | `--sync none -f` (keeps yours, `--force-with-lease`, and names every commit it drops) · `--sync rebase` (takes theirs first) · `--branch <new>` |
| Pushed, `pr: none`, not the default branch | `Open draft PR via /gu-gh-pr-create` · `No PR now` |

## 3. Actions
1. Submodule changes: `gu push <submodule>` first, then `git add <path>` in the parent.
2. `gu push [repo] --message "..." [--branch N] [--path P]... [--sync rebase]`.
3. Read the exit code, not just the text: `0` done · `1` bad arguments · `2` refused,
   nothing was pushed · `4` needs the user, hand them the `! gu push ...` line and continue
   from what they paste · `5` conflict, resolve it with them, then `gu push` again (the
   commit is already made, so it only pushes).
4. A `REFUSED:` line is a decision, not a failure: quote it, take the `next:` line it prints,
   and hand off where that points - /gu-gh-login, /gu-git-br, /gu-git-unlock, /gu-gh-pr-create.
5. `gu readme --staged` runs inside `gu push` for a change landing on the default branch, but
   it is only the mechanical half: still check yourself that changed behaviour is described
   correctly, and fix it in the same commit.

## 4. `-f`
`gu push -f --message "..."` does the whole thing with no questions: tracked files only,
rebase a diverged branch, and `--force-with-lease` when the push is rejected as a
non-fast-forward (never on a branch's first push). It cannot tell an amended branch from a remote that moved - both are
"diverged" - so it does not guess: ask which, and pass `--sync none -f` for the first and
`-f` (or `--sync rebase`) for the second. It still refuses a locked repo, an operation in progress, a protected
branch, committing to the default branch, a secret, a README gap, an unpushed submodule and
`upstream: GONE`. It never writes a message or picks a branch name, so pass both. Use it when
the user says "-f", "--force" or "just do it", and say in one line which defaults you took.

## 5. Report
The commit SHA and subject, `origin/<branch>`, and the PR link if there is one.
