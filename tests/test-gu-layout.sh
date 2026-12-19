#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-gu-layout.sh
# DESCRIPTION: The plugin layout holds together: gu finds its files from any
#   path that reaches it (direct, through a symlink), answers --prefix and
#   --version without libexec, the version in VERSION matches plugin.json, the
#   plugin's private copy of the libraries is in step with lib/, and no skill
#   or script still names the old ~/.claude/skills layout.
# USAGE:       tests/test-gu-layout.sh
# EXIT:        0 every check passed, 1 at least one failed
# STATE:       creates one temp directory and removes it on exit
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN="$REPO/plugins/gu"
GU="$PLUGIN/bin/gu"
T="$(mktemp -d "${TMPDIR:-/tmp}/gu-layout-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { # NAME EXIT_CODE [DETAIL]
  if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "  ok   $1"
  else fail=$((fail + 1)); echo "  FAIL $1 ${3:+($3)}"; fi
}
is() { [ "$1" = "$2" ]; echo $?; }

echo "gu answers from where it lives"
out=$(bash "$GU" --prefix 2>&1)
check "--prefix prints the plugin root"  "$(is "$out" "$PLUGIN")" "$out"
ver=$(tr -d '[:space:]' < "$PLUGIN/VERSION")
out=$(bash "$GU" --version 2>&1)
check "--version says good-utils and the version" "$(is "$out" "good-utils $ver")" "$out"
out=$(bash "$GU" -V 2>&1)
check "-V is the same"                    "$(is "$out" "good-utils $ver")" "$out"
ln -s "$GU" "$T/gu"
out=$(bash "$T/gu" --prefix 2>&1)
check "a symlink to gu still finds the root" "$(is "$out" "$PLUGIN")" "$out"
out=$(bash "$T/gu" help 2>&1 | grep -c '^  ')
check "help lists commands through the symlink" "$([ "$out" -ge 10 ]; echo $?)" "$out lines"

echo "versions and libraries agree"
pj=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$PLUGIN/.claude-plugin/plugin.json")
check "VERSION matches plugin.json"       "$(is "$ver" "$pj")" "VERSION=$ver plugin.json=$pj"
out=$(bash "$REPO/scripts/sync-libexec-libs.sh" --check 2>&1); rc=$?
check "libexec/lib is in step with lib/"  "$rc" "$out"

echo "no trace of the old layout"
hits=$(grep -rIl -e '\.claude/skills' -e 'skills/gu-common' "$PLUGIN" 2>/dev/null | tr '\n' ' ')
check "nothing under plugins/gu names ~/.claude/skills" "$([ -z "$hits" ]; echo $?)" "$hits"
# A person types /gu-<name>. A slash after one of these is inside a path such as
# <gitdir>/gu-lock, not a command. /gu:gu-<name> is the full skill id and stays valid.
typed='(^|[^A-Za-z0-9_/:.>)}~-])'
texts=$(ls "$PLUGIN"/skills/*/SKILL.md "$PLUGIN/libexec/CONVENTIONS.md")
# shellcheck disable=SC2086  # $texts is a list of file names without spaces
hits=$(for f in $texts; do sed 's#/gu:gu-#/#g' "$f" | grep -nE "$typed/gu:[a-z<{*]" | sed "s#^#${f#"$REPO"/}:#"; done | head -3 | tr '\n' ' ')
check "skills use /gu-name, not /gu:name" "$([ -z "$hits" ]; echo $?)" "$hits"
# A trailing "-" is the fixed part of a placeholder, such as /gu-<category>-<function>.
bad=""
# shellcheck disable=SC2086
for name in $(grep -ohE "$typed/gu-[a-z0-9-]*" $texts | sed 's#.*/##' | sort -u); do
  case "$name" in *-) continue ;; esac
  [ -d "$PLUGIN/skills/$name" ] || bad="$bad /$name"
done
check "every /gu-name the skills type is a skill" "$([ -z "$bad" ]; echo $?)" "$bad"
# The reverse slip: renaming the command also renamed the lock folder, and the lock
# stopped locking. Only lock.sh, which cleans those up, may spell a path with gu:.
hits=$(grep -rIn -E '[A-Za-z0-9_)}>.]/gu:[a-z]|gu:[a-z-]+/' "$PLUGIN" 2>/dev/null | grep -v '/libexec/cmd/lock\.sh:' | tr '\n' ' ')
check "no file or folder path is spelled gu:name" "$([ -z "$hits" ]; echo $?)" "$hits"
bad=""
for f in "$PLUGIN"/skills/*/SKILL.md; do
  d=$(basename "$(dirname "$f")")
  grep -q "^name: $d\$" "$f" || bad="$bad $d"
done
check "every skill's name matches its folder" "$([ -z "$bad" ]; echo $?)" "$bad"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
