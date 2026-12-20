---
name: gu-gh-pr-feedback
description: Move your own open PR toward merge - address review comments, reply to and resolve threads, update the branch from base (rebase or merge), resolve conflicts, push, mark ready, re-request review. Use for "address the review comments", "fix what the reviewer asked", "rebase my PR", "my PR has conflicts", "update the branch", "mark ready".
argument-hint: "[pr-number] [--repo owner/name]"
---

# Address PR feedback

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).

1. **Facts:** `gu pr [n]` and `gu ctx`. The local branch must be the PR head (`gh pr checkout <n>`) and the tree clean.
   A FORK PR you can't push to: stop and say so.
2. **Feedback:** `gu threads <n>` for inline threads, and `gh pr view <n> --comments` for review summaries. Batch up to 4 per question,
   quoting each briefly: `Fix as suggested` · `Push back` (recommend this when the suggestion is wrong, and say why) ·
   `Ask the reviewer to clarify` · `Skip`. Never skip one silently.
3. **Update from base** first, while the tree is clean, if `mergeable` shows BEHIND or DIRTY:
   `Rebase on origin/<base>` (recommend when the base history is linear) ·
   `Merge origin/<base>` (recommend when the base has merge commits) · `Don't update`. Before a rebase, print
   `git rev-parse HEAD` as the undo point. Explain any non-obvious conflict resolution. In a submodule conflict, choose
   the intended SHA (`git -C <sub> checkout <sha> && git add <sub>`).
4. **Changes:** edit and run the repo's tests. Leave the edits uncommitted for step 5, which makes them
   a new commit (easier to re-review).
5. **Push** (`Push now` · `Show the diff first`) with `gu push`, never plain `git push`: it runs the secret
   scan and refuses a protected branch, a locked repo and an unpushed submodule.
   - No rebase: `gu push --message "<subject>"`.
   - After a rebase: `gu push --sync none -f --message "<subject>"`. It force-pushes with
     `--force-with-lease` and names every commit that drops, so say that in the question.
   - Nothing new to commit (only the rebase or merge): the same command without `--message`.

   `gu push` scans only what it commits. If the repo wants fixup commits you make by hand, read
   `git diff @{u}...HEAD` for secrets before pushing. A `REFUSED:` line is a stop: relay it, don't
   get around it with raw git.
6. **Replies** (show the wording): `Reply and resolve` · `Reply only, reviewer resolves` · `No replies`. Use the
   reply and resolve commands that `gu threads` prints. Then re-request review with `gh pr edit <n> --add-reviewer <login>`.
7. **Next:** draft -> `gh pr ready <n>` if wanted. When it's green and approved, hand off to /gu-gh-merge.
