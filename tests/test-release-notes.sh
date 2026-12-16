#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-release-notes.sh
# Description: gu release and create_release.sh share one release-notes module
# -----------------------------------------------------------------------------
# The bump, the grouping, the first version and the tag prefix used to be two
# copies. The drift test compared the copied text, so the version arithmetic
# outside the copies could disagree and the test stayed green. Both callers
# now source plugins/gu/libexec/release-notes.bash, and this test runs
# that module.
#
# It also pins the version rule: the major comes only from the schema's X, a
# pull request chooses only minor or patch, and the notes and the bump share
# one definition of "feature". Every example in release.yaml's comment is a
# check here.
#
# Usage: tests/test-release-notes.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOD="$REPO/plugins/gu/libexec/release-notes.bash"
REL="$REPO/plugins/gu/libexec/cmd/release.sh"

pass=0
fail=0
check() {
    if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
    else echo "  FAIL $1"; [ -n "${3:-}" ] && echo "       $3"; fail=$((fail + 1)); fi
}

# shellcheck source=../plugins/gu/libexec/release-notes.bash
source "$MOD"
die() { printf 'die: %s\n' "$*" >&2; exit 1; }

rows=$'12|feat: add widgets|feature\n9|fix: stop the crash|bug\n3|chore: tidy|\n4|feat!: drop the old flag|breaking'
rows_breaking_only='43|fix(gu br)!: refuse more|'

# ---- the bump: pull requests choose minor or patch, never major ------------
check "a breaking row alone is a patch, not a major" '[ "$(release_notes_bump "$rows_breaking_only")" = patch ]'
check "a breaking row beside a feature is a minor"   '[ "$(release_notes_bump "$rows")" = minor ]'
check "a feature row is minor" '[ "$(release_notes_bump "1|feat: add|")" = minor ]'
check "anything else is a patch" '[ "$(release_notes_bump "1|chore: tidy|")" = patch ]'
check "introduce is a feature in the bump" '[ "$(release_notes_bump "1|introduce the thing|")" = minor ]'
check "a feature label is a minor"     '[ "$(release_notes_bump "1|tidy up|feature")" = minor ]'
check "an enhancement label is a minor" '[ "$(release_notes_bump "1|tidy up|enhancement")" = minor ]'
check "the word feature in a title alone is not a label" '[ "$(release_notes_bump "1|fix: the feature flag|bug")" = patch ]'
check "a breaking label alone is a patch" '[ "$(release_notes_bump "1|anything|breaking")" = patch ]'

# The notes and the bump share one classifier, so no row is a feature in one and
# a patch in the other. Check it for every opening word the notes know.
for w in feat add new introduce; do
    row="1|$w the thing|"
    check "the notes and the bump agree on \"$w\"" \
          'printf "%s" "$(release_notes_render "$row")" | grep "^## Features$" >/dev/null && [ "$(release_notes_bump "$row")" = minor ]'
done

notes="$(release_notes_render "$rows")"
check "breaking is its own section" 'printf "%s" "$notes" | grep "^## Breaking$" >/dev/null'
check "a breaking row is listed under Breaking, not Features" '! printf "%s" "$notes" | sed -n "/^## Features/,/^## Fixes/p" | grep "drop the old flag" >/dev/null'

# ---- breaking rows with no version signal -----------------------------------
check "a breaking fix is named"          '[ "$(release_notes_breaking "$rows_breaking_only")" = "- fix(gu br)!: refuse more (#43)" ]'
check "a breaking feature is not named"  '[ -z "$(release_notes_breaking "4|feat!: drop the old flag|breaking")" ]'
check "nothing breaking, nothing named"  '[ -z "$(release_notes_breaking "1|fix: x|")" ]'
check "a breaking label names its row"   '[ "$(release_notes_breaking "5|tidy|breaking")" = "- tidy (#5)" ]'
check "a commit subject has no number"   '[ "$(release_notes_breaking "-|fix!: x|")" = "- fix!: x" ]'

# ---- release_notes_next: the schema examples from release.yaml --------------
check "no last tag, X 0: 0.1.0"          '[ "$(release_notes_next "" v 0 "$rows")" = "0.1.0 first release" ]'
check "no last tag, X 1: 1.0.0"          '[ "$(release_notes_next "" v 1 "$rows")" = "1.0.0 first release" ]'
check "no last tag, X 3: 3.0.0"          '[ "$(release_notes_next "" v 3 "$rows")" = "3.0.0 first release" ]'
check "only fixes on v0.2.0 -> 0.2.1"    '[ "$(release_notes_next v0.2.0 v 0 "1|fix: x|bug")" = "0.2.1 patch" ]'
check "fixes plus a feat on v0.2.0 -> 0.3.0" \
      '[ "$(release_notes_next v0.2.0 v 0 $'"'"'1|fix: x|bug\n2|feat: y|'"'"')" = "0.3.0 minor" ]'
check "a lone breaking fix! on v0.2.0 -> 0.2.1" \
      '[ "$(release_notes_next v0.2.0 v 0 "43|fix(gu br)!: x|")" = "0.2.1 patch" ]'
check "X changed to 1 on v0.2.0 -> 1.0.0" '[ "$(release_notes_next v0.2.0 v 1 "1|fix: x|")" = "1.0.0 major" ]'
check "X 1 wins over a feature too"      '[ "$(release_notes_next v0.2.0 v 1 "1|feat: x|")" = "1.0.0 major" ]'
check "a fix on v1.2.3 is 1.2.4"         '[ "$(release_notes_next v1.2.3 v 1 "1|fix: x|bug")" = "1.2.4 patch" ]'
check "a feature on v1.2.3 is 1.3.0"     '[ "$(release_notes_next v1.2.3 v 1 "1|feat: x|")" = "1.3.0 minor" ]'
check "a breaking feat on v1.2.3 is 1.3.0, not 2.0.0" \
      '[ "$(release_notes_next v1.2.3 v 1 "1|feat!: x|breaking")" = "1.3.0 minor" ]'
check "a non-v prefix is stripped"       '[ "$(release_notes_next release-1.2.3 release- 1 "1|fix: x|")" = "1.2.4 patch" ]'
release_notes_next v1.2.3 release- 1 "1|fix: x|" >/dev/null; rc=$?
check "a tag that is not the prefix fails (1)" '[ "$rc" -eq 1 ]'
release_notes_next v1.2.3 v 0 "1|fix: x|" >/dev/null; rc=$?
check "X below the last major fails (2)" '[ "$rc" -eq 2 ]'
release_notes_next v1.2.3 v 3 "1|fix: x|" >/dev/null; rc=$?
check "X two above the last major fails (3)" '[ "$rc" -eq 3 ]'
release_notes_next v1.2.3 v one "1|fix: x|" >/dev/null; rc=$?
check "X that is not a number fails (4)" '[ "$rc" -eq 4 ]'
release_notes_next "" v "" "1|fix: x|" >/dev/null; rc=$?
check "an empty X fails (4), even with no tag" '[ "$rc" -eq 4 ]'
check "the error for 3 names the choices" \
      'release_notes_next_error 3 v1.2.3 v 3 "release_schema.X in release.yaml" | grep "set it to 1 or 2" >/dev/null'
check "the error for 2 says the major cannot go down" \
      'release_notes_next_error 2 v1.2.3 v 0 "--major=0" | grep "cannot go down" >/dev/null'

# ---- --version's major ------------------------------------------------------
check "a version with major X is fine"   'release_notes_version_major_ok 0 0.3.0'
check "a version with another major is not" '! release_notes_version_major_ok 0 1.0.0'
check "a major above X is not"           '! release_notes_version_major_ok 1 0.9.0'
check "X that is not a number is not"    '! release_notes_version_major_ok x 0.9.0'
check "the major of a tag"               '[ "$(release_notes_major_of v4.5.6 v)" = 4 ] && [ "$(release_notes_major_of "" v)" = 0 ] && [ "$(release_notes_major_of nonsense v)" = 0 ]'

# ---- release_notes_settings -------------------------------------------------
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/release-notes-test.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/repo" "$T/xyz" "$T/old" "$T/noschema"
printf 'release_dirs: "."\nrelease_schema:\n  tag_prefix: release-\n  X: 2\n  Y: auto\n  Z: auto\n' > "$T/repo/release.yaml"
settings="$(release_notes_settings "$T/repo")"
check "release.yaml supplies prefix and X" '[ "$settings" = "release- 2" ]' "$settings"
printf 'release_dirs: "."\nrelease_schema:\n  tag_prefix: v\n' > "$T/noschema/release.yaml"
settings="$(release_notes_settings "$T/noschema")"
check "a release.yaml without X, Y, Z gives X none" '[ "$settings" = "v none" ]' "$settings"
printf 'release_dirs: "."\nrelease_schema:\n  tag_prefix: v\n  X: 0\n' > "$T/xyz/release.yaml"
settings="$(release_notes_settings "$T/xyz")"
check "X without Y and Z is also none"   '[ "$settings" = "v none" ]' "$settings"
settings="$(release_notes_settings "$T/empty")"
check "no release.yaml gives v and none" '[ "$settings" = "v none" ]' "$settings"
printf 'tag_prefix: v\nfirst_version: 0.1.0\n' > "$T/old/release.yaml"
out="$(release_notes_settings "$T/old" 2>&1)"; rc=$?
check "the old layout is refused"        '[ "$rc" -ne 0 ] && printf "%s" "$out" | grep "moved to release_schema.tag_prefix" >/dev/null' "$out"
hint="$(release_notes_hint "$T/empty" 0)"
check "the hint for no file shows the whole block" \
      'printf "%s\n" "$hint" | grep "release_dirs" >/dev/null && printf "%s\n" "$hint" | grep "X: 0" >/dev/null'

CALLERS=("$REL" "$REPO/create_release.sh")
for f in "${CALLERS[@]}"; do
    base="${f#"$REPO/"}"
    check "$base calls release_notes_next" "grep -q release_notes_next '$f'"
    check "$base calls release_notes_render" "grep -q release_notes_render '$f'"
    check "$base has no copied bump block" "! grep -q '>>> release-bump' '$f'"
    check "$base has no copied notes awk" "! grep -q '## Breaking' '$f'"
done

if [ "$fail" -eq 0 ]; then
    echo "$pass checks passed"
    exit 0
fi
echo "$fail failed, $pass passed"
exit 1
