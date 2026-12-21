#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-gu-spend.sh
# DESCRIPTION: `gu spend` reaches its Python: help, the command list, a report
#   over an empty home, the refusal when ccusage is not installed, and the exit
#   codes. The logic is tested in tests/py/test_spend.py.
# USAGE:       tests/test-gu-spend.sh   (GU_PYTHON: Python 3.11+ with pyyaml)
# EXIT:        0 every check passed, 1 at least one failed
# STATE:       creates one temp directory and removes it on exit
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GU="$REPO/plugins/gu/bin/gu"
T="$(mktemp -d "${TMPDIR:-/tmp}/gu-spend-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
H="$T/h" # the throwaway HOME
pass=0; fail=0
check() { # NAME EXIT_CODE [DETAIL]
  if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "  ok   $1"
  else fail=$((fail + 1)); echo "  FAIL $1 ${3:+($3)}"; fi
}
# Run gu spend with a throwaway HOME, so no real log or ledger is read or written.
spend() {
  env -u CLAUDE_CONFIG_DIR -u GU_SPEND_CONFIG -u GU_SPEND_CCUSAGE \
    HOME="$H" GU_PYTHON="${GU_PYTHON:-$(command -v python3)}" bash "$GU" spend "$@" 2>&1
}
mkdir -p "$H"
GU_PYTHON="${GU_PYTHON:-$(python3 -c 'import sys; print(sys.executable)')}"
export GU_PYTHON

echo "gu spend"
out=$(bash "$GU" help 2>&1)
check "gu help lists spend" "$(grep -q '^  spend ' <<<"$out"; echo $?)"
out=$(spend --help); rc=$?
check "--help exits 0" "$rc" "$out"
out=$(spend); rc=$?
check "no logs: says so and exits 0" "$([ "$rc" = 0 ] && grep -q 'No sessions found' <<<"$out"; echo $?)" "$out"
mkdir -p "$H/.claude/projects/-repo"
printf '%s\n' '{"sessionId":"a","timestamp":"2026-12-01T00:00:00Z","message":{"id":"m","usage":{"output_tokens":1}}}' \
  > "$H/.claude/projects/-repo/a.jsonl"
out=$(spend); rc=$?
check "without ccusage it says to run setup, exit 1" \
  "$([ "$rc" = 1 ] && grep -q 'gu spend setup' <<<"$out"; echo $?)" "rc=$rc $out"
out=$(spend --since nope); rc=$?
check "a bad date is refused with exit 1" "$([ "$rc" = 1 ]; echo $?)" "rc=$rc"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
