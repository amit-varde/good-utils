---
name: gu-claude-statusline
description: "Install, refresh, compose or remove the gu status line (model, session cost, context bar, elapsed time, 5-hour limit) in the user's Claude Code settings. Shows the change first, asks once, keeps an existing status line (composed after it, or saved and restorable) and backs up settings.json before every change. Use for /gu-claude-statusline, install the status line, show the session cost in the status line, remove the gu status line."
argument-hint: "[status|uninstall]"
disable-model-invocation: true
---

# Statusline: install or change the gu status line

Follow the "Session skills" section of `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. The user typed this skill, so looking at the state needs no further yes;
changing `settings.json` always needs the answer to the question below. This skill starts no session.

The one implementation is `"${CLAUDE_PLUGIN_ROOT}/scripts/statusline-install.sh"`. Use only its flags: `--status`,
`--preview`, `--compose`, `--replace`, `--uninstall`. Never edit `settings.json` by hand or with `sed`, and never
retry with other flags unasked.

## 1. State
Run `"${CLAUDE_PLUGIN_ROOT}/scripts/statusline-install.sh" --status` (it changes nothing). It prints
`state: none|ours|other`, `files: current|stale|missing`, `command:` (the existing command, `-` for none) and
`settings:` (the file it manages, under the Claude config folder). Argument `status`: show those four lines in
plain words and stop. Argument `uninstall`: go to step 5.

## 2. State none
Run `"${CLAUDE_PLUGIN_ROOT}/scripts/statusline-install.sh" --preview` and show the diff and the files it would write.
Then ask once (AskUserQuestion): `Install the gu status line?`
- `Install (Recommended)`: writes `settings.json` (only its `statusLine` key) and the folder `gu-wtf/` beside it,
  after a timestamped backup of `settings.json`.
- `Not now`: nothing changes.

On yes run `"${CLAUDE_PLUGIN_ROOT}/scripts/statusline-install.sh"` and go to step 6.

## 3. State ours
- `files: current`: say the status line is installed and up to date, and change nothing. Offer to remove it
  (step 5) only when the user asked for that.
- `files: stale` (a plugin update left an older copy): ask once, `Refresh the gu status line?`:
  `Refresh (Recommended)` (copies the new files from this plugin version over the old ones; the installer backs up
  `settings.json` before any change to it) · `Not now`. On yes run `"${CLAUDE_PLUGIN_ROOT}/scripts/statusline-install.sh"` (add
  `--compose` when `command:` ends in `statusline-compose.sh`) and go to step 6.
- `files: missing` with state `ours` (the command points at files that are gone): treat it as stale.

## 4. State other
Show the existing `command:` line. The installer refuses to touch it (exit 3) unless a mode is given, so ask once
(AskUserQuestion): `A status line is already set. What should happen to it?`
- `Compose (Recommended)`: keeps your line and appends ours after ` | `. Your command still runs with the same input;
  only its first line is shown, and it gets 2 seconds. If it fails or is slow, only ours is shown.
- `Replace`: your line is saved and replaced by ours; `--uninstall` brings yours back.
- `Keep`: change nothing.

`Keep`: say nothing was changed, stop. Otherwise run `"${CLAUDE_PLUGIN_ROOT}/scripts/statusline-install.sh" --preview --compose`
(or `--replace`), show the diff, then run the same command without `--preview` (the answer above is the yes) and go
to step 6.

## 5. Uninstall
Only for the argument `uninstall` or an explicit ask. Run `"${CLAUDE_PLUGIN_ROOT}/scripts/statusline-install.sh" --uninstall --preview`,
show it, and ask once: `Remove the gu status line?` with `Remove (Recommended)` (puts your saved status line back,
or removes the key when none was saved, then removes the `gu-wtf/` folder) · `Keep it`. On yes run
`"${CLAUDE_PLUGIN_ROOT}/scripts/statusline-install.sh" --uninstall` and go to step 6.

## 6. Run and report
The installer writes the real `settings.json`, which the sandbox blocks: run that one command outside the sandbox,
with the user's approval, and never look for another way around the block.

Exit codes: `0` done or nothing to do. `3` refused because another status line exists: show the installer's message
as information (it is the step 4 question, not an error). `1` failure: show its one `statusline-install:` line from
stderr as it is (an invalid `settings.json` is named with its line and left untouched). `2` is a usage mistake of
yours: show it and stop.

After a change tell the user:
- The line shows on the next status line update; settings reload without a restart.
- It stays blank until the workspace is trusted, and `disableAllHooks` or `allowManagedHooksOnly` in their settings
  limits which status lines run.
- The backup of `settings.json` is the `settings.json.bak.<timestamp>` file the installer printed.
- To undo: `/gu-claude-statusline uninstall`, or run `"${CLAUDE_PLUGIN_ROOT}/scripts/statusline-install.sh" --uninstall`.
