#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-gu-wtf.sh
# DESCRIPTION: The gu-wtf plugin (plugins/gu-wtf): the naming rule, the hooks,
#   the state script, the manifests, the skills and spawn. One section per part,
#   each added with the part it covers. No network: every repository it makes is
#   a throwaway under one temp directory.
# USAGE:       tests/test-gu-wtf.sh
# EXIT:        0 every check passed, 1 at least one failed
# STATE:       creates one temp directory and removes it on exit
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN="$REPO/plugins/gu-wtf"
NAMING="$PLUGIN/scripts/naming.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/gu-wtf-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0

pass=0; fail=0
# ck NAME DETAIL CMD...: the check passes when CMD succeeds. DETAIL is shown on failure.
ck() {
  local name="$1" detail="$2"; shift 2
  if "$@"; then pass=$((pass + 1)); echo "  ok   $name"
  else fail=$((fail + 1)); echo "  FAIL $name ${detail:+($detail)}"; fi
}
eq()  { [ "$1" = "$2" ]; }
has() { [ "${1#*"$2"}" != "$1" ]; }
# A name without a trailing "-" and of the given length.
len_is() { [ "${#1}" = "$2" ]; }
no_trailing_dash() { [ "${1%-}" = "$1" ]; }

# Every naming case runs under the shell macOS ships (bash 3.2) when it is there,
# and under the bash on PATH, so a bash 4 feature cannot slip in.
BASHES="bash"; [ -x /bin/bash ] && BASHES="/bin/bash bash"

echo "naming: slug"
slug_case() { # TITLE EXPECTED_SLUG
  local sh out rc
  for sh in $BASHES; do
    out=$("$sh" "$NAMING" slug "$1" 2>/dev/null); rc=$?
    ck "slug $(printf '%q' "$1") is $2 ($sh)" "got '$out'" eq "$rc:$out" "0:$2"
  done
}
slug_none() { # TITLE: nothing is left, exit 1, nothing on stdout
  local out rc
  out=$(bash "$NAMING" slug "$1" 2>/dev/null); rc=$?
  ck "slug $(printf '%q' "$1") leaves nothing, exit 1" "rc=$rc out='$out'" eq "$rc:$out" "1:"
}
slug_case "Hello World" "hello-world"
slug_case "  --Foo__Bar!! " "foo-bar"
slug_case "Fix #12: add spaces" "fix-12-add-spaces"
slug_case "A--B" "a-b"
slug_case "x_y.z" "x-y-z"
slug_case "already-valid-1" "already-valid-1"
slug_case $'two\nlines' "two-lines"
slug_case "Caf$(printf '\303\251')" "caf"
long51=$(printf 'a%.0s' $(seq 1 51))
long50=$(printf 'a%.0s' $(seq 1 50))
slug_case "$long51" "$long50"
# Ten-character words: the 50th character is a "-", which the cut must not leave behind.
out=$(bash "$NAMING" slug "abcdefghi abcdefghi abcdefghi abcdefghi abcdefghi abcdefghi")
ck "a cut that lands on - keeps 49 characters" "'$out'" len_is "$out" 49
ck "a cut that lands on - leaves no trailing -" "'$out'" no_trailing_dash "$out"
slug_none ""
slug_none "!!!"
slug_none "---"
slug_none "$(printf '\303\251')"

echo "naming: check"
valid_name() {
  local out rc
  out=$(bash "$NAMING" check "$1" 2>&1); rc=$?
  ck "check accepts $(printf '%q' "$1")" "rc=$rc $out" eq "$rc:$out" "0:"
}
bad_name() { # NAME WORD_IN_REASON
  local out rc
  out=$(bash "$NAMING" check "$1" 2>&1 >/dev/null); rc=$?
  ck "check rejects $(printf '%q' "$1"), exit 1" "rc=$rc" eq "$rc" 1
  ck "  and says why ($2)" "$out" has "$out" "$2"
  ck "  and suggests a slug" "$out" has "$out" "suggested:"
}
valid_name a
valid_name a-b
valid_name abc-123
valid_name "$long50"
bad_name "A" "uppercase"
bad_name "-a" "starts with -"
bad_name "a-" "ends with -"
bad_name "a--b" "two - in a row"
bad_name "a_b" "characters other than"
bad_name "a b" "characters other than"
bad_name $'a\nb' "characters other than"
bad_name "$(printf '\303\251')" "characters other than"
bad_name "$long51" "limit is 50"
bad_name "" "empty"
out=$(bash "$NAMING" check "Foo Bar" 2>&1 >/dev/null)
ck "check suggests the slug of the name" "$out" has "$out" "suggested: foo-bar"
out=$(bash "$NAMING" check "!!!" 2>&1 >/dev/null)
ck "check says so when no slug is possible" "$out" has "$out" "suggested: (none"
out=$(bash "$NAMING" check "Foo Bar" 2>/dev/null)
ck "check writes nothing to stdout" "$out" eq "$out" ""

echo "naming: the command line and sourcing"
bash "$NAMING" >/dev/null 2>&1;           ck "no arguments is a usage error (2)" "" eq "$?" 2
bash "$NAMING" nope >/dev/null 2>&1;      ck "an unknown command is a usage error (2)" "" eq "$?" 2
bash "$NAMING" slug >/dev/null 2>&1;      ck "slug without a title is a usage error (2)" "" eq "$?" 2
bash "$NAMING" check a b >/dev/null 2>&1; ck "check with two names is a usage error (2)" "" eq "$?" 2
out=$(bash "$NAMING" --help 2>&1);        rc=$?
ck "--help exits 0" "rc=$rc" eq "$rc" 0
ck "--help prints usage" "$out" has "$out" "usage:"
ln -s "$NAMING" "$T/naming-link"
out=$(bash "$T/naming-link" slug "Via Link" 2>&1)
ck "it runs through a symlink" "$out" eq "$out" "via-link"
out=$(bash "$T/naming-link" 2>&1)
ck "usage names the name it was called by" "$out" has "$out" "naming-link"
out=$(bash -c '. "$1"; wtf_slug "A B"; wtf_check_name "a-b" && echo valid' _ "$NAMING" 2>&1)
ck "sourcing defines wtf_slug" "$out" has "$out" "a-b"
ck "sourcing defines wtf_check_name" "$out" has "$out" "valid"
out=$(bash -c 'set -euo pipefail; before=$-; . "$1"; [ "$before" = "$-" ] && echo same' _ "$NAMING" 2>&1)
ck "sourcing changes no shell option" "$out" eq "$out" "same"

echo "manifests"
PJ="$PLUGIN/.claude-plugin/plugin.json"
MJ="$REPO/.claude-plugin/marketplace.json"
json_value() { sed -n "s/.*\"$2\": *\"\([^\"]*\)\".*/\1/p" "$1" | head -1; }
ck "plugin.json is named gu-wtf" "$(json_value "$PJ" name)" eq "$(json_value "$PJ" name)" "gu-wtf"
for field in version description license; do
  ck "plugin.json has a $field" "" test -n "$(json_value "$PJ" "$field")"
done
ck "the marketplace lists gu-wtf from ./plugins/gu-wtf" "" has "$(tr -d '\n ' < "$MJ")" '"name":"gu-wtf","source":"./plugins/gu-wtf"'
ck "the marketplace still lists gu" "" has "$(tr -d '\n ' < "$MJ")" '"name":"gu","source":"./plugins/gu"'
gu_version=$(tr -d '[:space:]' < "$REPO/plugins/gu/VERSION")
ck "gu-wtf is in lock-step with gu (plugin.json version equals plugins/gu/VERSION)" "gu-wtf $(json_value "$PJ" version), gu $gu_version" eq "$(json_value "$PJ" version)" "$gu_version"
if command -v claude >/dev/null 2>&1; then
  out=$(cd "$REPO" && claude plugin validate --strict plugins/gu-wtf 2>&1); rc=$?
  ck "claude plugin validate --strict passes for plugins/gu-wtf" "$(printf '%s' "$out" | tail -3)" eq "$rc" 0
  out=$(cd "$REPO" && claude plugin validate --strict . 2>&1); rc=$?
  ck "claude plugin validate --strict passes for the marketplace" "$(printf '%s' "$out" | tail -3)" eq "$rc" 0
elif [ -n "${CI:-}" ]; then
  ck "the claude CLI is installed (CI is set)" "claude is not on PATH" false
else
  echo "  skip claude plugin validate: the claude CLI is not on PATH"
fi

echo
echo "passed: $pass   failed: $fail"
[ "$fail" = 0 ]
