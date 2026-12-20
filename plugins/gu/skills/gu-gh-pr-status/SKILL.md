---
name: gu-gh-pr-status
description: Where pull requests stand - my open PRs, PRs waiting on my review, CI checks, review decision, mergeability, conflicts, unresolved threads, and diagnosis of failing GitHub Actions jobs from their logs. Use for "status of my PR", "why is CI red", "is my PR approved / mergeable", "what PRs need my review", "show failing checks".
argument-hint: "[pr-number | url | branch] [--repo owner/name]"
---

# PR status and CI triage

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH). Everything here is read-only.

1. **Which PR:** with an argument, use it. Otherwise this repo's: `This branch's PR` (if `gu ctx`
   shows one) · `This repo's open PRs` (`gu prs --here`) · `A specific PR`. Your PRs and reviews
   across every repo are `/gu-gh-pr-status-all` (`gu prs --mine`, `gu prs --review`) - offer it in one
   line when the user asked more broadly than this repo.
   For a list, offer up to 4, failing or changes-requested first.
2. **Detail:** `gu pr <n> [--repo o/r]` gives CI with failing and pending names, review, mergeability, behind, unresolved
   thread count and merge options. Summarize it in a short table. `gu threads <n>` lists the unresolved threads.
3. **Failing check:** ask `Diagnose from the logs` · `Re-run the failed jobs` (recommend this when the
   flaky line shows the job also fails on main; rerunning is /gu-gh-actions) · `Just report`.
   For a diagnosis, run `gu ci <n>`: it prints the first errors per failing Actions job, a link for non-Actions CI
   (Jenkins: gh can't read it), and the recent results of the same workflow on the default branch.
   Open the workflow YAML to find the exact command. Report the job, the first real error, the
   likely cause and a proposed fix. Then ask: `Fix it here` · `Open an issue` (/gu-gh-issues) · `Leave it`.
4. **Pending:** `Watch in the background and report back` (`gh pr checks <n> --watch --fail-fast`, run in the background)
   · `Check again later`. Don't poll in a loop.
