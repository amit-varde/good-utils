---
name: gu-git-dev
description: Branch, version and release workflow for a product repo and the submodules its workspace.yaml lists, through `gu dev` - start a minor, bugfix or feature branch in every repo at once, bump and tag versions, push, open and merge one pull request per repo, point the submodules back at main. Use for "/gu-git-dev", "start a minor branch", "start a bugfix for ABC-123", "start a feature branch", "bump the versions", "tag the release", "open the release PRs", "merge the release PRs", "finish the feature", "which versions are on this branch".
argument-hint: "[command] [--name NAME] [--release MM.NN.pp] [--dry-run]"
---

# Product release workflow (gu dev)

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).
The reference is `docs/dev.md` in the good-utils repo; `gu dev <command> --help` describes one command.

`gu dev` works only inside a product repo whose root (or a parent of the working directory) has a
`workspace.yaml`. It acts on every repo that file lists, together. If there is none, say so and stop:
offer to write one from `$(gu --prefix)/libexec/py/workspace.example.yaml`, filled in from the repo's
real submodules (`git submodule status`) and version files, as a change the user reviews.

## Requirements first
`gu dev` needs Python 3.11+ and pyyaml. When either is missing it exits 2, says nothing was changed,
and prints `Install it with: <command>`. Show that command and ask (`Install it (Recommended)` ·
`I'll install it myself`); run it only on a yes, and in the user's terminal (`! <command>`) when it
needs `sudo` or the sandbox blocks it. `-f` does not answer this. Then re-run the original command.

## Facts
`gu dev status` (branch, SHA, clean or dirty per repo) and `gu dev repo-versions` (each repo's
version on the branch against `origin/<default>`; exit 1 when the majors differ). Read-only: run them
freely and summarise in a short table.

## Every write: dry run, ask, run
1. Run the command with `--dry-run` and show the steps it prints, in a few lines.
2. Ask before the real run (CONVENTIONS Safety). The writes per command:

| Command | Writes | Outward-facing |
|---|---|---|
| `start-minor --name N [--release V]`, `start-bugfix ...`, `start-feature --name N` | a branch in every repo, `.gitmodules`, (feature) version commits | pushes the branch |
| `bump-version ...`, `bump-versions` | version commits, one tag | no |
| `ci` | nothing local | pushes the branch and the tag |
| `pr` | nothing local | opens pull requests |
| `pr-merge` | nothing local | merges every pull request, or none |
| `finish [--force]`, `sync` | `.gitmodules`, gitlinks (left for the user to commit) | no |
| `repo-versions-update` | detached checkouts | no |

3. Run it without `--dry-run`. Use `allowed_domains: github.com, api.github.com` for anything that
   pushes or calls `gh`.

`NAME` is a slug, a ticket ID or a title; never invent one - ask. `finish --force` overrides a refusal
(work branch not merged): never pass it unless the user names it. `-f` passes neither.

## When it stops
- Exit 1 with `dirty worktree in ...`: show the files; /gu-git-push or a stash is the user's call.
- `repos are not on the same branch`: show which; the user picks the branch to be on.
- `an unfinished <command> ... is recorded in <file>`: a previous run was interrupted. Recommend
  re-running exactly the command it names: it finishes the recorded plan and never bumps twice.
  Deleting the file abandons the run; only on the user's word, after showing what was already written.
- `not every pull request is mergeable; merged none`: show each blocked line, then /gu-gh-pr-status.
- Exit 2: `workspace.yaml` is missing or invalid, or a requirement is missing (above).

End with one line: what changed, in which repos, and the next step in the workflow
(start -> work -> `bump-versions` -> `ci` -> `pr` -> `pr-merge` -> `finish`).
