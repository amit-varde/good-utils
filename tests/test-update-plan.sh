#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-update-plan.sh
# Description: the update plan owns the bucket's depth, and a submodule path
#              may contain a space
# -----------------------------------------------------------------------------
# Usage: tests/test-update-plan.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GU="$REPO/plugins/gu"
# shellcheck source=../plugins/gu/libexec/lib.sh
source "$GU/libexec/lib.sh"

pass=0
fail=0
check() {
    if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
    else echo "  FAIL $1"; [ -n "${3:-}" ] && echo "       $3"; fail=$((fail + 1)); fi
}

out="$(sub_status_split ' 0123456789abcdef my module (heads/main)')"
check "a submodule path may contain a space" '[ "$out" = " |my module" ]' "$out"
out="$(sub_status_split '+0123456789abcdef plain')"
check "a moved submodule with no describe keeps its path" '[ "$out" = "+|plain" ]' "$out"

check "FF with drift updates every level" '[ "$(plan_depth FF 2)" = -1 ]'
check "DEFAULT with drift updates every level" '[ "$(plan_depth DEFAULT 1)" = -1 ]'
check "FF with no drift stays at 0" '[ "$(plan_depth FF 0)" = 0 ]'
check "DECIDE never carries a depth" '[ "$(plan_depth DECIDE 4)" = 0 ]'
check "CURRENT never carries a depth" '[ "$(plan_depth CURRENT 3)" = 0 ]'

check "the plan row ends in bucket and depth" "grep -q '|bucket|depth' '$GU/libexec/cmd/ws.sh'"
check "the skill passes the depth column" "grep -q 'depth column' '$GU/skills/gu-git-update/SKILL.md'"

if [ "$fail" -eq 0 ]; then echo "$pass checks passed"; exit 0; fi
echo "$fail failed, $pass passed"
exit 1
