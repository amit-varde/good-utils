#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-release-tag.sh
# Description: one peel and one X.Y.Z filter for the release tooling
# -----------------------------------------------------------------------------
# Usage: tests/test-release-tag.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/release-tag.bash
source "$REPO/lib/release-tag.bash"

pass=0
fail=0
check() {
    if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
    else echo "  FAIL $1"; [ -n "${3:-}" ] && echo "       $3"; fail=$((fail + 1)); fi
}

ls_remote=$'aaa\trefs/tags/v1.2.3\nbbb\trefs/tags/v1.2.3^{}\nccc\trefs/tags/v1.0.0\n'
check "an annotated tag peels to the commit" '[ "$(printf "%s" "$ls_remote" | release_tag_peel v1.2.3)" = bbb ]'
check "a lightweight tag uses its own line" '[ "$(printf "%s" "$ls_remote" | release_tag_peel v1.0.0)" = ccc ]'
check "a missing tag peels to nothing" '[ -z "$(printf "%s" "$ls_remote" | release_tag_peel v9.9.9)" ]'

names=$'v1.2.0\nv1.10.0\nv1.2.3\nnot-a-version\nv1.2\n'
check "ascending keeps only X.Y.Z, oldest first" \
    '[ "$(printf "%s" "$names" | release_tag_select v asc)" = "$(printf "v1.2.0\nv1.2.3\nv1.10.0\n")" ]'
check "descending is newest first" \
    '[ "$(printf "%s" "$names" | release_tag_select v desc)" = "$(printf "v1.10.0\nv1.2.3\nv1.2.0\n")" ]'
check "strip removes the prefix" '[ "$(release_tag_strip release- release-1.2.3)" = 1.2.3 ]'
check "strip refuses a different prefix" '! release_tag_strip release- v1.2.3 >/dev/null'

check "the git backend peels through the module" "grep -q release_tag_peel '$REPO/lib/release-git.bash'"
check "the git backend keeps no private peel" "! grep -q 'peeled =' '$REPO/lib/release-git.bash'"
check "create_release.sh keeps no private peel" "! grep -q 'peeled =' '$REPO/create_release.sh'"

if [ "$fail" -eq 0 ]; then echo "$pass checks passed"; exit 0; fi
echo "$fail failed, $pass passed"
exit 1
