---
name: plan
description: "Alias of /gu-wtf:start - name the session, its worktree and its branch, plan in rounds of questions, then build in the right place. Use for /gu-wtf:plan, plan this, plan then build, and whenever the user prefers to say plan instead of start."
argument-hint: "[task words]"
---

# Plan (alias of /gu-wtf:start)

This skill is an alias of `/gu-wtf:start`: it has no instructions of its own. Run the `gu-wtf:start` skill now with
the same arguments, and follow every step of it, from the question `What would you like to name this claude session?`
to the build and the fan-out. If that skill cannot be run, read `${CLAUDE_PLUGIN_ROOT}/skills/start/SKILL.md` and follow it as
written.

Whichever skill you follow, the rule below binds this session.

MODE GUARD. This session never switches itself, or any session it starts, to acceptEdits, auto or bypassPermissions unless the user has just said yes to an explicit AskUserQuestion that names the target mode. The app's approval card is a second gate, not a replacement for that question.
