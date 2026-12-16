#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-plugin-install.sh
# DESCRIPTION: Install the plugin the way a user does, on a machine that has never
#   seen it, and prove the installed copy works. A marketplace install copies
#   plugins/gu alone into a cache, so anything gu reaches outside that folder
#   would pass every other test and break for users. This catches it.
#
#   It uses a throwaway HOME (no ~/.claude), adds this checkout as a local
#   marketplace, installs gu@gu, then checks the installed copy: validation
#   (--strict), version, --prefix, the skills, the bundled libraries, a few
#   gu commands in a scratch repo, and that every `gu <command>` named in a
#   skill is a command gu has.
# USAGE:       tests/test-plugin-install.sh
# REQUIRES:    the claude CLI on PATH, git, bash. Without claude the test skips
#              (exit 0), except when CI is set, where a missing CLI is a failure.
# EXIT:        0 every check passed or skipped, 1 a check failed
# STATE:       writes only under one temp directory, removed on exit. The real
#              ~/.claude is never read or written.
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! command -v claude >/dev/null 2>&1; then
  if [ -n "${CI:-}" ]; then echo "FAIL the claude CLI is not installed, and CI is set" >&2; exit 1; fi
  echo "skipped: the claude CLI is not on PATH"; exit 0
fi

T="$(mktemp -d "${TMPDIR:-/tmp}/gu-install-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
REAL_PATH="$PATH"
export HOME="$T/home"; mkdir -p "$HOME"
unset CLAUDE_CONFIG_DIR WORK BU

pass=0; fail=0
check() { # NAME EXIT_CODE [DETAIL]
  if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "  ok   $1"
  else fail=$((fail + 1)); echo "  FAIL $1 ${3:+($3)}"; fi
}
is() { [ "$1" = "$2" ]; echo $?; }
# starts_with / has avoid `case` inside $( ), which bash 3.2 (macOS /bin/bash) cannot parse.
starts_with() { [ "${1#"$2"}" != "$1" ]; echo $?; }
has() { [ "${1#*"$2"}" != "$1" ]; echo $?; }

echo "validation"
out=$(cd "$REPO" && claude plugin validate --strict plugins/gu 2>&1); check "plugin.json and every skill pass --strict" "$?" "$(printf '%s' "$out" | tail -3)"
out=$(cd "$REPO" && claude plugin validate --strict . 2>&1);          check "marketplace.json passes --strict"          "$?" "$(printf '%s' "$out" | tail -3)"

echo "install on a clean HOME"
out=$(claude plugin marketplace add "$REPO" 2>&1); check "marketplace add (local checkout)" "$?" "$out"
out=$(claude plugin install gu@gu 2>&1);           check "install gu@gu"                    "$?" "$out"
json=$(claude plugin list --json 2>&1)
PLUG=$(printf '%s\n' "$json" | sed -n 's/.*"installPath": *"\([^"]*\)".*/\1/p' | head -1)
check "the install path exists" "$([ -n "$PLUG" ] && [ -d "$PLUG" ]; echo $?)" "$PLUG"
[ -n "$PLUG" ] && [ -d "$PLUG" ] || { echo; echo "passed: $pass   failed: $fail"; exit 1; }
# Compare resolved paths: TMPDIR may end in a slash, and /var is a link to /private/var on macOS.
phys_plug=$(cd "$PLUG" && pwd -P); phys_home=$(cd "$HOME" && pwd -P)
check "it is under the throwaway HOME, not the real one" "$(starts_with "$phys_plug" "$phys_home/")" "$phys_plug"

echo "the installed copy"
want=$(tr -d '[:space:]' < "$REPO/plugins/gu/VERSION")
check "bin/gu is executable"     "$([ -x "$PLUG/bin/gu" ]; echo $?)"
export PATH="$PLUG/bin:$REAL_PATH"
out=$(gu --version 2>&1);        check "gu --version"        "$(is "$out" "good-utils $want")" "$out"
out=$(gu --prefix 2>&1);         check "gu --prefix is the installed copy" "$(is "$out" "$PLUG")" "$out"
src_skills=$(ls "$REPO/plugins/gu/skills" | sort | tr '\n' ' ')
got_skills=$(ls "$PLUG/skills" | sort | tr '\n' ' ')
check "every skill was installed" "$(is "$got_skills" "$src_skills")" "source: $src_skills / installed: $got_skills"
bad=""
for d in "$PLUG"/skills/*/; do [ -f "$d/SKILL.md" ] || bad="$bad $(basename "$d")"; done
check "each installed skill has a SKILL.md" "$([ -z "$bad" ]; echo $?)" "$bad"
out=$(diff -r "$REPO/plugins/gu/libexec/lib" "$PLUG/libexec/lib" 2>&1)
check "the bundled libraries came across unchanged" "$?" "$out"
# Two of them refuse to load without the helpers lib.sh defines, so load each after lib.sh,
# as gu does, from the installed copy.
bad=""
for f in "$PLUG"/libexec/lib/*.bash; do
  bash -c '. "$1/libexec/lib.sh"; . "$2"' _ "$PLUG" "$f" >/dev/null 2>&1 || bad="$bad $(basename "$f")"
done
check "each bundled library loads after lib.sh" "$([ -z "$bad" ]; echo $?)" "$bad"

echo "gu in a scratch repo, from the installed copy"
R="$T/work/scratch"; mkdir -p "$R"
git -C "$R" init -q -b main && git -C "$R" config user.email 0+ci@users.noreply.github.com && git -C "$R" config user.name CI \
  && echo one > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -q -m init
export WORK="$T/work"
for c in "ctx" "ws" "br" "lock --status" "worktree --list" "readme" "release"; do
  out=$(cd "$R" && gu $c 2>&1); rc=$?
  check "gu $c runs" "$rc" "exit $rc: $(printf '%s' "$out" | head -2 | tr '\n' ' ')"
done
out=$(cd "$R" && gu worktree --list 2>&1)
check "worktree --list names the repo's main checkout (main-checkout library)" "$(has "$out" "|main")" "$out"
out=$(gu not-a-command 2>&1); rc=$?
check "an unknown command is refused, not run" "$([ "$rc" -ne 0 ]; echo $?)" "exit $rc"

echo "every gu command a skill names exists"
# The command file is tested for directly. Piping a list into "grep -q" under
# pipefail fails at random: grep leaves at the first match and the writer's
# broken pipe becomes the pipeline's status.
bad=""
for w in $(grep -rhoE '`gu [a-z][a-z-]*' "$PLUG/skills" "$PLUG/libexec/CONVENTIONS.md" | sed 's/`gu //' | sort -u); do
  [ "$w" = help ] && continue
  [ -f "$PLUG/libexec/cmd/$w.sh" ] || bad="$bad $w"
done
check "no skill names a gu command that does not exist" "$([ -z "$bad" ]; echo $?)" "$bad"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
