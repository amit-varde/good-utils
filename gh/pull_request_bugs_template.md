<!-- Bug fix template. Reach it with ?template=bug.md on the compare URL. -->

## The bug

<!-- What went wrong, in one or two sentences. Link the issue: Fixes #123 -->

## How to reproduce it

<!-- The exact steps, on the commit before this fix. -->

1.
2.

**Expected:**

**Actual:**

## Root cause

<!-- Why it happened, not just where. A fix whose cause is "the line was
     wrong" usually means the real cause has not been found yet. -->

## The fix

<!-- What changed, and why this is the right layer to fix it in. -->

## Scope

- [ ] Nothing else behaves differently
- [ ] Other behaviour changes too, and it is described above

<!-- Was this bug possible anywhere else in the codebase? If the same mistake
     appears in two other places, say so here, even if you did not fix them. -->

## Regression test

<!-- The test that fails before this change and passes after. A fix without one
     is a fix that comes back. Name the test file, and paste the run. -->

```
```

## Checklist

- [ ] A test fails without the fix and passes with it
- [ ] The root cause is addressed, not the symptom
- [ ] Docs updated if the documented behaviour was wrong
- [ ] No secrets, personal paths, internal hostnames or real email addresses
