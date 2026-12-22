#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-gu-implement.sh
# DESCRIPTION: scripts/implement-progress.py, the progress record behind
#   /gu-wtf-implement: create, resume, update, refusals, tree and cost.
# USAGE:       tests/test-gu-implement.sh
# EXIT:        0 every check passed, 1 at least one failed
# STATE:       creates one temp directory and removes it on exit
# -----------------------------------------------------------------------------
# SC2016: expected money strings are literal. SC2319: $? of a test is the result wanted.
# shellcheck disable=SC2016,SC2319
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO/plugins/gu/scripts/implement-progress.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/gu-implement-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { # NAME EXIT_CODE [DETAIL]
  if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "  ok   $1"
  else fail=$((fail + 1)); echo "  FAIL $1 ${3:+($3)}"; fi
}
has() { grep -qF -- "$2" <<<"$1"; echo $?; }
run() { (cd "$T/repo" && PATH="$T/bin:$PATH" python3 "$SCRIPT" "$@" 2>&1); }
git init -q "$T/repo" && mkdir "$T/bin"
printf '%s\n' '#!/bin/sh' \
  'echo '\''[{"key":"local_a","cli_ids":["me"],"total_usd":3.5,"children":[{"key":"local_b","cli_ids":["kid"],"total_usd":1.25,"children":[]}]}]'\''' >"$T/bin/gu"
chmod +x "$T/bin/gu"

echo "implement-progress"
out=$(run init my-plan --plan plans/my-plan.md parser docs); check "init creates the record" "$?" "$out"
run step my-plan 1 running --detail "writing" >/dev/null; check "a step can start" "$?"
run session my-plan local_b running --step 1 --title building-1-parser --id local_b >/dev/null; check "a child is recorded" "$?"
run session my-plan a1 "done" --step 2 --kind agent >/dev/null; check "a subagent is recorded" "$?"
run assume my-plan "tabs are spaces" >/dev/null; run assume my-plan "tabs are spaces" >/dev/null
out=$(run assumptions my-plan); check "an assumption is kept once" "$([ "$out" = "1. tabs are spaces" ]; echo $?)" "$out"
out=$(run init my-plan --plan other.md x); check "a second init resumes and changes nothing" "$(has "$out" "resume:")" "$out"
out=$(run show my-plan --cost-id me)
check "the tree numbers the steps" "$(has "$out" "Step (1 of 2)  running")" "$out"
check "the tree shows the total cost" "$(has "$out" 'est $3.50')" "$out"
check "the tree shows a child's cost" "$(has "$out" 'building-1-parser  running  0s  $1.25')" "$out"
out=$(run show my-plan); check "without a session id the cost is unknown, not zero" "$(has "$out" 'est $?')" "$out"
run pause my-plan "usage limit" >/dev/null
out=$(run show my-plan); check "a pause is shown" "$(has "$out" "PAUSED: usage limit")" "$out"
run resume my-plan >/dev/null
out=$(run show my-plan); check "resume ends it" "$([ "$(has "$out" PAUSED)" = 1 ]; echo $?)" "$out"
out=$(run step my-plan 3 "done"); rc=$?; check "an unknown step is refused" "$([ "$rc" = 1 ]; echo $?)" "rc=$rc $out"
out=$(run show ../x); rc=$?; check "a path as a name is refused" "$([ "$rc" = 1 ]; echo $?)" "rc=$rc $out"
printf 'not json' >"$T/repo/.git/gu-implement/my-plan.json"
out=$(run show my-plan); rc=$?; check "a damaged record exits 2" "$([ "$rc" = 2 ]; echo $?)" "rc=$rc $out"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
