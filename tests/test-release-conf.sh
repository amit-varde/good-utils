#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-release-conf.sh
# Description: lib/release-conf.bash reads the release.yaml subset exactly, and
#              refuses every line outside it instead of skipping it.
# -----------------------------------------------------------------------------
# release.yaml drives `gu release` and create_release.sh, and the repo
# ships no yaml parser: the reader in lib/release-conf.bash accepts a
# deliberately restricted subset (see release.yaml's header). The whole point
# is that it is STRICT - a lookup that returns empty for a key it cannot find
# is right for optional shell settings, but a release that read "draft" or a
# gate from a typo is the failure this file prevents.
# So every refusal below is checked as a refusal, not as an empty value.
#
# The real release.yaml is parsed too, so a change to it that leaves the subset
# fails here rather than at the next release.
#
# Runs in a throwaway folder with no network.
#
# Usage: tests/test-release-conf.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016,SC2034  # check() evals the single-quoted conditions, which read these variables
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/release-conf-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export HOME="$T/home"
mkdir -p "$HOME"

# shellcheck source=lib/common.bash
source "$REPO/lib/common.bash"
# shellcheck source=lib/release-conf.bash
source "$REPO/lib/release-conf.bash"

pass=0
fail=0
check() {
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else echo "  FAIL $1"; fail=$((fail + 1)); fi
}

# conf TEXT -> write TEXT to a fresh file and echo its path
n=0
conf() {
  n=$((n + 1))
  local f="$T/conf-$n.yaml"
  printf '%s\n' "$1" > "$f"
  printf '%s' "$f"
}

contains_text() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

# refused FILE: true when the reader rejected the file rather than reading it.
# The subshell is what makes this a refusal test: die exits, so a reader that
# merely returned empty would leave status 0 here and fail the check.
refused() { ( release_conf_flat "$1" ) >/dev/null 2>&1; [ $? -ne 0 ]; }

echo "the repo's own release.yaml"
f="$REPO/release.yaml"
check "parses"                         'release_conf_flat "$f" >/dev/null 2>&1'
check "the layout is current"          'release_conf_validate "$f" >/dev/null 2>&1'
check "release_dirs is ."              '[ "$(release_conf_dirs "$f")" = "." ]'
check "release_schema.tag_prefix is set" '[ -n "$(release_conf_tag_prefix "$f")" ]'
check "no top-level tag_prefix remains" '[ -z "$(release_conf_get tag_prefix "$f")" ]'
check "first_version is gone"          '[ -z "$(release_conf_get first_version "$f")" ]'
check "release_schema has X, Y and Z"  '[ "$(release_conf_schema_x "$f")" = 0 ]'
check "release_schema.Y and Z are auto" \
      '[ "$(release_conf_get release_schema.Y "$f")" = auto ] && [ "$(release_conf_get release_schema.Z "$f")" = auto ]'
check "release.workflow names a workflow file" \
      'grep -qx "name: $(release_conf_get release.workflow "$f")" "$REPO/.github/workflows/ci.yml"'
check "release.notes_from is pr or commits" \
      'case "$(release_conf_get release.notes_from "$f")" in pr|commits) true ;; *) false ;; esac'
check "release.ci_poll_seconds is a positive integer" \
      '[[ "$(release_conf_get release.ci_poll_seconds "$f")" =~ ^[1-9][0-9]*$ ]]'
check "release.ci_wait_seconds is whole seconds" \
      '[[ "$(release_conf_get release.ci_wait_seconds "$f")" =~ ^[0-9]+$ ]]'
# A budget shorter than one interval would sleep past its own deadline, so the
# gate refuses it; 0 is the deliberate "do not wait at all".
check "release.ci_wait_seconds is 0 or at least one poll" \
      '[ "$(release_conf_get release.ci_wait_seconds "$f")" -eq 0 ] ||
       [ "$(release_conf_get release.ci_wait_seconds "$f")" -ge "$(release_conf_get release.ci_poll_seconds "$f")" ]'
check "release.draft is a boolean"     'release_conf_bool release.draft "$f" || [ $? -eq 1 ]'
check "release.ci_reuse_pr_run is off here" '! release_conf_bool release.ci_reuse_pr_run "$f"'
check "release.maintainers names someone" '[ -n "$(release_conf_maintainers "$f")" ]'
check "release.macos_checks lists scripts that exist" \
      '[ -n "$(release_conf_macos_checks "$f")" ] && release_conf_macos_checks "$f" | while read -r s _; do [ -x "$REPO/$s" ] || exit 1; done'
check "there is no pin section (this repo is installed, not pinned)" \
      '[ -z "$(release_conf_keys pin "$f")" ]'

echo "the accepted subset"
f="$(conf 'top: one
# a whole-line comment

section:
  child: two
  spaced: three   # trailing comment
  quoted: "has # a hash"
  single: '\''keeps   spaces'\''
after: four')"
check "left-margin scalar"             '[ "$(release_conf_get top "$f")" = one ]'
check "nested scalar"                  '[ "$(release_conf_get section.child "$f")" = two ]'
check "trailing comment stripped"      '[ "$(release_conf_get section.spaced "$f")" = three ]'
check "a hash inside quotes is kept"   '[ "$(release_conf_get section.quoted "$f")" = "has # a hash" ]'
check "single quotes keep inner spaces" '[ "$(release_conf_get section.single "$f")" = "keeps   spaces" ]'
check "a scalar after a section closes it" '[ "$(release_conf_get after "$f")" = four ]'
check "an absent key is empty, not an error" '[ -z "$(release_conf_get section.nope "$f")" ]'
check "release_conf_keys lists the section, in file order" \
      '[ "$(release_conf_keys section "$f" | tr "\n" " ")" = "child spaced quoted single " ]'
check "a left-margin key is not a child of a section" \
      '[ -z "$(release_conf_keys top "$f")" ]'

echo "lists, for release_backend"
f="$(conf 'section:
  order:
    - first
    - "second one"
    - third   # a comment
  plain: v
other:
  empty_below:
after: x')"
check "a list reads in file order"     '[ "$(release_conf_list section.order "$f" | tr "\n" "|")" = "first|second one|third|" ]'
check "a key with no list gives nothing" '[ -z "$(release_conf_list section.plain "$f")" ]'
check "release_conf_keys names a list without its brackets" \
      '[ "$(release_conf_keys section "$f" | tr "\n" " ")" = "order plain " ]'
check "a scalar next to a list still reads" '[ "$(release_conf_get section.plain "$f")" = v ]'
check "a list is not a scalar"         '[ -z "$(release_conf_get section.order "$f")" ]'
check "the shipped release.yaml has the backend order" \
      '[ "$(release_conf_list release_backend.order "$REPO/release.yaml" | tr "\n" " ")" = "git_homebrew gh git_local " ]'

echo "required keys and booleans"
f="$(conf 'yes_key: true
no_key: false
maybe: TRUE')"
check "bool true"                      'release_conf_bool yes_key "$f"'
check "bool false"                     '! release_conf_bool no_key "$f"'
check "a non-boolean is refused, not read as off" \
      '( release_conf_bool maybe "$f" ) >/dev/null 2>&1; [ $? -ne 0 ]'
check "require returns the value"      '[ "$(release_conf_require yes_key "$f")" = true ]'
check "require dies on a missing key"  '( release_conf_require gone "$f" ) >/dev/null 2>&1; [ $? -ne 0 ]'
check "a missing file is refused"      'refused "$T/no-such-file.yaml"'

# A complete release.yaml head, so each check below changes ONE thing in it.
DIRS='release_dirs: "."'
SCHEMA_OK='release_schema:
  tag_prefix: v
  X: 0
  Y: auto
  Z: auto'
validate_refused() { ( release_conf_validate "$1" ) >/dev/null 2>&1; [ $? -ne 0 ]; }
validate_out()     { ( release_conf_validate "$1" ) 2>&1; }

echo "release_dirs"
check "a complete layout validates"    'release_conf_validate "$(conf "$DIRS
$SCHEMA_OK")" >/dev/null 2>&1'
f="$(conf "$SCHEMA_OK")"
check "a missing release_dirs is refused" 'validate_refused "$f"'
check "  and the message shows the line to add" 'contains_text "$(validate_out "$f")" "release_dirs: \".\""'
f="$(conf "release_dirs: ./scripts
$SCHEMA_OK")"
check "release_dirs other than . is refused" 'validate_refused "$f"'
check "  as not implemented yet"       'contains_text "$(validate_out "$f")" "sub-directory releases are not implemented yet"'
f="$(conf "release_dirs: ./
$SCHEMA_OK")"
check "./ is not . (no second spelling)" 'validate_refused "$f"'

echo "release_schema.tag_prefix"
f="$(conf "$DIRS
tag_prefix: v
$SCHEMA_OK")"
check "a top-level tag_prefix is refused, not ignored" 'validate_refused "$f"'
check "  as moved to release_schema.tag_prefix" 'contains_text "$(validate_out "$f")" "moved to release_schema.tag_prefix"'
check "  and release_conf_tag_prefix refuses it too" '( release_conf_tag_prefix "$f" ) >/dev/null 2>&1; [ $? -ne 0 ]'
f="$(conf "$DIRS
release_schema:
  X: 0
  Y: auto
  Z: auto")"
check "release_schema without tag_prefix is refused" 'validate_refused "$f"'
f="$(conf "$DIRS
release_schema:
  tag_prefix: release-
  X: 0
  Y: auto
  Z: auto")"
check "a different prefix is read"     '[ "$(release_conf_tag_prefix "$f")" = "release-" ]'
f="$(conf "$DIRS
release_schema:
  tag_prefix: v
  x: 0")"
check "a lower-case x is an unknown key" 'validate_refused "$f"'
check "  and the message says X is uppercase" 'contains_text "$(validate_out "$f")" "uppercase"'

echo "first_version"
f="$(conf "$DIRS
first_version: 0.1.0
$SCHEMA_OK")"
check "a leftover first_version still validates" '! validate_refused "$f"'
check "  but warns that it is ignored"  'contains_text "$(validate_out "$f")" "first_version is ignored"'
check "  the complete layout does not warn" '! contains_text "$(validate_out "$(conf "$DIRS
$SCHEMA_OK")")" "ignored"'

echo "release_schema X, Y and Z"
check "X, Y, Z all set gives X"        '[ "$(release_conf_schema_x "$(conf "$DIRS
$SCHEMA_OK")")" = 0 ]'
f="$(conf "$DIRS
release_schema:
  tag_prefix: v
  X: 12
  Y: auto
  Z: auto")"
check "a two-digit X is read"          '[ "$(release_conf_schema_x "$f")" = 12 ]'
f="$(conf "$DIRS
release_schema:
  tag_prefix: v")"
release_conf_schema_x "$f" >/dev/null; rc=$?
check "X, Y and Z missing returns 3 and prints nothing" '[ "$rc" -eq 3 ] && [ -z "$(release_conf_schema_x "$f")" ]'
f="$(conf "$DIRS
release_schema:
  tag_prefix: v
  X: 0
  Y: auto")"
release_conf_schema_x "$f" >/dev/null; rc=$?
check "Z missing is also 3"            '[ "$rc" -eq 3 ]'
f="$(conf "$DIRS
release_schema:
  tag_prefix: v
  Y: auto
  Z: auto")"
release_conf_schema_x "$f" >/dev/null; rc=$?
check "X missing is also 3"            '[ "$rc" -eq 3 ]'
# pick BAD KEY DEFAULT: the line BAD when it sets KEY, else "KEY: DEFAULT". A
# function, because bash 3.2 cannot parse a case statement inside $( ).
pick() { case "$1" in "$2":*) printf '%s' "$1" ;; *) printf '%s: %s' "$2" "$3" ;; esac; }
for bad in "X: one" "X: 01" "X: -1" "X: 1.5" "Y: manual" "Z: 3" "Y: minor"; do
  # one line replaced, never added: the parser refuses a duplicate key
  f="$(conf "$DIRS
release_schema:
  tag_prefix: v
  $(pick "$bad" X 0)
  $(pick "$bad" Y auto)
  $(pick "$bad" Z auto)")"
  check "\"$bad\" is refused"          '( release_conf_schema_x "$f" ) >/dev/null 2>&1; [ $? -eq 1 ]'
done

echo "the hint"
hint="$(release_conf_schema_hint "$T/none.yaml" 4)"
check "no file: the whole block, X suggested" \
      'contains_text "$hint" "release_dirs: \".\"" && contains_text "$hint" "tag_prefix: v" && contains_text "$hint" "X: 4" && contains_text "$hint" "Y: auto" && contains_text "$hint" "Z: auto"'
f="$(conf "$DIRS
release_schema:
  tag_prefix: v")"
hint="$(release_conf_schema_hint "$f" 0)"
check "a file with the section: only X, Y, Z, not repeating the rest" \
      'contains_text "$hint" "X: 0" && contains_text "$hint" "Y: auto" && ! contains_text "$hint" "release_dirs" && ! contains_text "$hint" "tag_prefix" && contains_text "$hint" "existing release_schema"'
f="$(conf "$DIRS
release_schema:
  tag_prefix: v
  X: 0")"
hint="$(release_conf_schema_hint "$f" 0)"
check "only the missing keys are listed" '! contains_text "$hint" "X: 0" && contains_text "$hint" "Y: auto" && contains_text "$hint" "Z: auto"'

echo "everything outside the subset is refused"
check "a tab indent"                   'refused "$(conf "s:
'"$(printf '\t')"'x: 1")"'
check "a three-space indent"           'refused "$(conf "s:
   x: 1")"'
check "a list item with no key above it" 'refused "$(conf "- one")"'
check "a list item with the wrong indent" 'refused "$(conf "s:
  k:
  - one")"'
check "a key with no colon"            'refused "$(conf "just-a-word")"'
check "an indented key with no section above it" \
      'refused "$(conf "  orphan: 1")"'
check "an indented key under a scalar" 'refused "$(conf "scalar: v
  child: 1")"'
check "a duplicate key"                'refused "$(conf "k: 1
k: 2")"'
check "a duplicate nested key"         'refused "$(conf "s:
  k: 1
  k: 2")"'
check "a reopened section"             'refused "$(conf "s:
  a: 1
s:
  b: 2")"'
check "a flow collection"              'refused "$(conf "k: [one, two]")"'
check "a flow mapping"                 'refused "$(conf "k: {a: 1}")"'
check "an anchor"                      'refused "$(conf "k: &anchor 1")"'
check "a block scalar"                 'refused "$(conf "k: |")"'
check "an unterminated double quote"   'refused "$(conf "k: \"open")"'
check "a space inside a key name"      'refused "$(conf "two words: 1")"'
# An explicitly empty value is refused rather than read as a section header:
# "k:" and "k: \"\"" look the same once the quotes are stripped, and a release
# must not depend on telling them apart.
check "an explicitly empty value"      'refused "$(conf "k: \"\"")"'
check "a second level of nesting"      'refused "$(conf "a:
  b:
    c: 1")"'

echo "a refusal names the file and the line"
f="$(conf 'good: 1
k: [bad]')"
msg="$( ( release_conf_flat "$f" ) 2>&1 )"
check "the message carries the file and line 2" 'case "$msg" in *"$f:2:"*) true ;; *) false ;; esac'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
