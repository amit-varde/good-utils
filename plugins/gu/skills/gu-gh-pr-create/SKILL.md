---
name: gu-gh-pr-create
description: Turn local changes into a GitHub pull request - branch, stage, commit, push and open a (draft) PR with a title and body following the repo's template. Use for "open a PR", "create a pull request", "push this up for review", "make a draft PR", "commit and PR this".
argument-hint: "[repo] [--base BRANCH] [--ready]"
---

# Create a PR

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).

`--base BRANCH` sets the base and `--ready` opens it ready for review instead of as a draft; a bare
argument that names a branch is still taken as the base. One repo at a time: there is no
`-all` twin, since a PR belongs to one repo.

1. **Facts:** `gu ctx`. If `pr:` already shows an open PR, this is an update: push to it (/gu-git-push or /gu-gh-pr-feedback).
   A submodule change is its own PR in the submodule's repo, followed by a bump PR in the parent.
2. **Plan the commit:** `gu push --dry-run` shows the target branch, the files it would stage and skip,
   and the secret scan. Draft the message as /gu-git-push does. Leave the changes uncommitted: step 5
   commits and pushes them through `gu push`.
3. **Decisions:**

| When | Options (recommended first) |
|---|---|
| `ON DEFAULT` | `Create <type>/<topic>` (suggest a name) · `Different name` · `Cancel` |
| ctx shows `worktree: <name>` (any linked worktree) | Title: `<name>` (exactly the worktree name, so the PR, branch and folder match) · `<drafted title>` · `Edit` |
| Base unclear (stacked or release work) | `<default>` · `<parent branch>` · `<release branch>` |
| Ready to publish | `Push and open a draft PR` · `Push and open ready for review` (what `--ready` picks) · `Not yet` |
| `templates:` has CODEOWNERS, or the user named people | `No reviewers yet` (drafts) · `Request CODEOWNERS` · `Name reviewers` |

4. **Body:** fill the repo template (`templates:` in ctx) without dropping its required checklists.
   Otherwise use `## Summary` (what and why) and `## Testing` (what ran, and plainly what didn't).
   Write `Closes #N` only when the PR really resolves it. Show the title and body as part of the publish question.
5. **Publish.** Commit and push with `gu push`, never plain `git commit` and `git push`: it runs the
   secret scan and refuses a protected branch, a locked repo and an unpushed submodule.
   ```bash
   gu push --message "<subject>" [--branch <type>/<topic>] [--path <file>]...
   ```
   Pass `--branch` whenever `ON DEFAULT`. A `REFUSED:` line (exit 2) is a stop: relay it and its
   `next:` line, and don't get around it with raw git. Exit 4: give the user the printed `! gu push ...`.
   With the work already committed, drop `--message`; `gu push` scans only what it commits, so read
   `git diff origin/<base>...HEAD` for secrets first. If it says there is nothing unpushed, the branch
   is already on origin: go straight to the PR.
   ```bash
   gh pr create --draft --base <base> --title "<title>" --body-file - <<'EOF'
   ...
   EOF
   ```
   Add `--reviewer`, `--label` or `--assignee` only if chosen. For a fork, use
   `--repo upstream/repo --head <you>:<branch>`. For stacked work, set `--base` to the parent branch.
6. **Report** the PR URL, then `gu pr` once for the initial CI state; CI follow-up goes to /gu-gh-pr-status.
