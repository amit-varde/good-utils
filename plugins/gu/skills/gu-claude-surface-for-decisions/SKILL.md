---
name: gu-claude-surface-for-decisions
description: "Use when the user asks to surface open or undecided questions (or types /gu-claude-surface-for-decisions) so they can resolve them interactively, with options and a recommendation for each."
argument-hint: "[scope: a doc, a plan, or leave empty for this conversation]"
---

# Surface undecided questions

Turn every open decision in the current work into a quick, clickable choice, with a recommended option for each.

## 1. Find the open questions

Look at the scope the user gave, or if they gave none, the current conversation plus any attached or linked plan, spec, doc or code. Collect anything that is still undecided:
- choices the user put off ("we'll figure out X later", "not sure yet")
- assumptions you made without confirming them
- TBDs, TODOs, placeholders, or open questions written in documents
- points where two reasonable paths split and the work depends on which one is picked

Leave out anything the user already settled, and anything with an obvious conventional default (pick that default and note it in the summary instead).

## 2. Rank and frame them

- Order by impact: decisions that block other work or are hard to reverse come first.
- Phrase each question so it stands on its own. The user may see only the question dialog, so include the context in one short clause ("For the pilot pricing, ...").
- Give each one 2 to 4 distinct options that don't overlap. Put the recommended option first and add " (Recommended)" to its label.
- Use the option description for the trade-off in one line: what you get and what it costs.
- Use a short header chip (12 characters or fewer), for example "Pricing", "Storage", "Timeline".
- Use multiSelect only when the choices really can be combined.

## 3. Ask interactively

- Use the AskUserQuestion tool with up to 4 questions per call.
- If there are more than 4, ask the highest-impact batch first. After the answers come back, check whether they settle or change any remaining questions, drop the ones that no longer apply, and ask the next batch.
- If AskUserQuestion is not available, list the questions in text: number each one, give its lettered options with the recommendation marked, and ask the user to reply in a compact form like "1b, 2a, 3 recommended".
- The user can always type a custom answer. Treat it as the decision.

## 4. Close the loop

When everything is answered, give a short decision log:

| # | Question | Decision | Note |
|---|----------|----------|------|

- Mark each decision as the user's choice or as "default applied" for anything you settled by convention.
- List any question the user skipped as still open.
- Then carry on with the work using the decisions. Don't stop to ask whether to proceed.

## Rules

- Recommendations must be honest. If the options are a close call, say so in the description rather than inventing a strong preference.
- Don't ask about things you can check yourself (in the code, the files, or with a quick search). Check them instead.
- Keep it short: a question per decision, no essays.