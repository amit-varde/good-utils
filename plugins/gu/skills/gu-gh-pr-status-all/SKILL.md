---
name: gu-gh-pr-status-all
description: /gu-gh-pr-status across every repo - all your open pull requests and all PRs waiting on your review, with CI, review decision, mergeability, conflicts and unresolved threads. Use for "/gu-gh-pr-status-all", "all my PRs", "every PR waiting on me", "which of my PRs are red".
argument-hint: "[--mine|--review]"
---

# PR status across every repo

Run the /gu-gh-pr-status skill with no single repo in mind: read `${CLAUDE_PLUGIN_ROOT}/skills/gu-gh-pr-status/SKILL.md`
and follow it, starting from `gu prs --mine` (and `gu prs --review` for what is waiting on you) instead of
this repo's PR. Those two searches are already account-wide, so there is no `--all-repos` flag here.

Order by what needs attention: failing CI first, then changes-requested, then unresolved threads, then
clean and mergeable. Group by repository and keep it to one line per PR. Diagnosing a failure
(`gu ci <n>`) is per PR, so ask which one rather than diagnosing them all.
