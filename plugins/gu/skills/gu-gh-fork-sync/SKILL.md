---
name: gu-gh-fork-sync
description: Keep a GitHub fork and the repo it was forked from in step, always through pull requests - pull the original's new commits into your fork (merge or rebase, conflicts walked one file at a time), send chosen fork commits back to the original as a PR, and, for the original's owner, pick commits out of forks into a PR. If the fork lists follow-ups in .gu/fork.yaml, it reports the ones the incoming files trigger after a sync. Use for "/gu-gh-fork-sync", "sync my fork", "pull from upstream", "update my fork from the original", "send this change upstream", "contribute back to the original", "what's new in the original", "take changes from a fork", "what have forks changed".
argument-hint: "[repo] [--status|--pull|--send|--take]"
---

# Fork sync

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).
Scope is the shared rule (CONVENTIONS.md): this repo or the one named. `/gu-gh-fork-sync-all` surveys
every fork under `$WORK` and then sends you back here for one repo, because pull, send and take each
need one repo's full attention. Every change, in either direction, goes through a PR. Never push to the original's branches; the fork's default branch only
moves by a fast-forward of a reviewed PR branch (`gu fork --land`).

## Start

Run `gu fork --status <repo>`. Summarize in a few lines: role, behind/ahead, incoming and outgoing counts,
overlapping files, open sync/send PRs.
- `upstream: MISSING remote` -> say so and run `gu fork --wire <repo>` (adds `upstream`, disables pushing to it).
  A `NEEDS_USER:` line means the sandbox blocked `.git/config`: give the user that command with `!`.
- `push=ENABLED` -> recommend `gu fork --wire <repo>` so nobody pushes to the original by accident.
- `role: original` -> go to **Take from a fork**.
- A `LOCKED` repo is off limits: point at `/gu-git-unlock`.

With a bare `/gu-gh-fork-sync` on a fork, ask: `Pull from the original` (recommended when incoming > 0) ·
`Send changes to the original` (recommended when incoming is 0 and outgoing > 0) · `Status only`.
An open `sync/*` or `send/*` PR from an earlier run: offer to continue it instead of starting another.

## Pull from the original

1. **Method.** Ask every time, even when one is obviously right:
   - `Merge` (recommended): keeps the original's commits with their SHAs and the fork's history as is; lands as a fast-forward.
   - `Rebase`: replays the fork's commits on top of the original. The fork's default branch is published, so
     landing needs `git push --force-with-lease` to it: only with the user's explicit yes, naming that command.
   When the fork has no commits of its own (ahead 0), say both give the same fast-forward and recommend `Merge`.
2. Run `gu fork --pull <repo> --merge|--rebase`. It makes `sync/upstream-<date>` in `<repo>/.claude/worktrees/` from
   `origin/<default>`. Nothing is pushed yet.
3. **Conflicts** (`result: CONFLICT`). One file at a time: show what each side changed (`git -C <wt> diff`,
   `git log --oneline -3 -- <file>` on both sides) and ask `Keep both (merged by hand)` · `Take the original's` ·
   `Keep the fork's` · `Stop and abort`, recommending from what the changes do (a fork's local hosts or
   settings usually win, the original's fixes and refactors usually win). Then `git add`, and
   `git commit --no-edit` (merge) or `git rebase --continue`. `Stop` runs `merge --abort` / `rebase --abort` and
   offers to remove the worktree.
4. **Check.** Show `git -C <wt> log --oneline origin/<default>..HEAD | head` and the diff stat. Run the repo's
   own tests on the worktree when they are quick (the commands are in its README, AGENTS.md or CONTRIBUTING.md; `gu ctx` lists those files), and run the linter CI runs when it is installed.
5. **PR (always, even for a fast-forward).** Ask, then `git -C <wt> push -u origin <branch>` and
   `gh pr create --repo <fork> --base <default> --head <branch>`, titled `Sync with <upstream>`; the body lists the
   incoming commits and any conflicts and how they were resolved. Run `gu readme` on it (README rule).
6. **Land** once CI passes (`gu pr <n>`) and the user says so: `gu fork --land <wt> <branch>`. It fast-forwards the
   fork's default branch to the PR branch, so the original's commits keep their SHAs and GitHub marks the PR merged.
   - `REFUSED: ... protected` -> `gh pr merge <n> --merge`. Never `--squash` or `--rebase`: they rewrite the
     original's commits, and every later sync then conflicts with them.
   - `REFUSED: not a fast-forward` -> the default branch moved: pull again (step 2) on a fresh branch.
7. **After.** Fast-forward the main checkout (`/gu-git-update <repo>`), then remove the worktree and branch with
   `gu worktree --remove <wt> --delete-branch`.

## Send changes to the original

1. List the `outgoing` commits from the status. Ask which to send: AskUserQuestion with multiSelect for up to four,
   else a numbered list the user answers in text. Flag commits that look personal and should stay in the fork:
   `ssh/config.d/<host>.conf` for hosts only this user has, `.env.host`-style paths, names, emails, tokens.
   A commit mixing shared and personal changes: suggest splitting it first (a new commit on the fork) and stop.
2. Ask for the branch name (`send/<kebab-slug>` recommended). Run `gu fork --send <repo> --name <branch> <sha>...`
   (oldest first). It branches from `upstream/<default>` and cherry-picks with `-x`. Conflicts: as in Pull,
   ending with `git cherry-pick --continue`.
3. Read the original's guides (`gu ctx <wt> --no-gh` lists them) and run its README check:
   `gu readme upstream/<default>...HEAD <wt>`. Fix MISSING/STALE/BROKEN lines in the same branch.
4. Ask, then push the branch to the fork and open the PR on the original:
   `gh pr create --repo <upstream> --base <default> --head <fork-owner>:<branch>`, using the original's PR template.
   Report the URL. Review follow-ups go to `/gu-gh-pr-feedback`.
5. Once the PR is merged there, the next **Pull** brings it back; the original commit drops out of `outgoing`.

## Take from a fork (the original's owner)

1. `gu fork --forks <repo> --fetch`: every fork, behind/ahead, and the commits the original does not have.
   A fork that cannot be fetched is private to someone else: say so and skip it.
2. Ask which fork, then which commits (as in Send). Ask for the branch name (`take/<owner>-<slug>`).
3. `gu fork --take <repo> --name <branch> <sha>...`: a branch from `origin/<default>`, cherry-picked with `-x`.
   Authors are kept, so the fork owner is credited; name them in the PR body (no `@mention` unless asked).
4. README check (`gu readme`), then ask, push and `gh pr create --base <default> --head <branch>` on the original.
   Merging goes through `/gu-gh-merge`.

## Repo follow-ups (`.gu/fork.yaml`)

A fork can need work after the original's files arrive: re-run a setup script, regenerate a lock file,
restart a service. `gu fork --status` prints a `watch.<label>:` line per entry the fork listed in
`.gu/fork.yaml`, with the incoming files that match, and a `hint.<label>:` line when any matched. After
**Land** and the checkout update:
- For each `hint.<label>` that printed, offer it to the user as a step. A hint is a sentence, never a
  command to run on its own: say it, and run what it names only if the user agrees and it fits CONVENTIONS.md.
- A `watch:` line saying the file is invalid names the problem. Say so and offer to fix `.gu/fork.yaml`;
  no follow-up was checked in that case, so do not report "nothing to do".
- With no `.gu/fork.yaml` there is nothing to add. Do not guess follow-ups from file names.

The file is committed in the fork and read from its checkout, never from the original's branch, so it changes
only through a reviewed sync PR. Format:

```yaml
watch:
  setup: '^(setup\.sh|lib/)'          # extended regex over repo-relative paths
hint:
  setup: 'Re-run ./setup.sh, then open a new terminal'
```
