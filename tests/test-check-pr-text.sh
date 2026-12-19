#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-check-pr-text.sh
# DESCRIPTION: scripts/check-pr-text.sh flags a leak in pull request text, stays
#   quiet on clean text, and never echoes the text it matched.
# USAGE:       tests/test-check-pr-text.sh
# EXIT:        0 every check passed, 1 a check failed
# STATE:       one temp directory, removed on exit
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO/scripts/check-pr-text.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/check-pr-text-test.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "  ok   $1"; else fail=$((fail + 1)); echo "  FAIL $1"; fi; }

# A scan root with its own blocklist, so the test never depends on a real one.
mkdir -p "$T/root"
printf '%s\n' '# a comment' 'forbidden-term-[0-9]+' > "$T/root/.blocklist.local"
run() { SCAN_ROOT="$T/root" bash "$SCRIPT" "$@" 2>&1; }

printf 'Adds a feature.\nSee https://example.com/docs\n' > "$T/clean.md"
out=$(run "$T/clean.md"); rc=$?
check "clean text passes" "$rc"
check "the clean summary is printed" "$([ "${out#*clean (1 text(s))}" != "$out" ]; echo $?)"

printf 'Mentions Forbidden-Term-42 in passing\n' > "$T/term.md"
out=$(run "$T/term.md"); rc=$?
check "a blocklist term fails the check" "$([ "$rc" = 1 ]; echo $?)"
check "the category and line are named" "$([ "${out#*\[blocklist\] $T/term.md:1}" != "$out" ]; echo $?)"
check "the matched term is never printed" "$([ "${out#*Forbidden-Term}" = "$out" ]; echo $?)"

# Fixtures are assembled at run time, so this file holds no literal path, address or
# credential for env-scan or gitleaks to flag (they would flag the test itself).
printf 'My checkout is /%s/somebody/work\n' "Users" > "$T/path.md"
out=$(run "$T/path.md"); rc=$?
check "an absolute home path fails" "$([ "$rc" = 1 ]; echo $?)"
check "the path is never printed" "$([ "${out#*somebody}" = "$out" ]; echo $?)"

printf 'Contact person@%s\n' "private-domain.org" > "$T/mail.md"
out=$(run "$T/mail.md"); rc=$?
check "a personal email fails" "$([ "$rc" = 1 ]; echo $?)"
printf 'Co-authored by 1234+user@users.noreply.github.com\n' > "$T/noreply.md"
run "$T/noreply.md" >/dev/null; check "a GitHub noreply address is allowed" "$?"

printf '%s = "%s"\n' "token" "abcdefghijklmnop1234" > "$T/assign.md"
out=$(run "$T/assign.md"); rc=$?
check "a credential assignment fails" "$([ "$rc" = 1 ]; echo $?)"

# One line, far longer than a pipe buffer once split into matches, the real one
# first. A check that stops reading at it, under pipefail, can report this clean.
{ printf '/%s/somebody' "Users"
  i=0; while [ "$i" -lt 4000 ]; do printf ' /%s/username' "Users"; i=$((i + 1)); done
  printf '\n'
} > "$T/long.md"
out=$(run "$T/long.md"); rc=$?
check "an absolute home path on a very long line still fails" "$([ "$rc" = 1 ]; echo $?)"

printf 'a line the scanner would flag /Users/somebody/x env-scan:ignore\n' > "$T/ignore.md"
run "$T/ignore.md" >/dev/null; check "a line marked env-scan:ignore is skipped" "$?"

out=$(printf 'from stdin: forbidden-term-7\n' | run -); rc=$?
check "standard input is scanned" "$([ "$rc" = 1 ]; echo $?)"

out=$(SCAN_ROOT="$T/none" bash "$SCRIPT" "$T/term.md" 2>&1); rc=$?
check "with no blocklist the term passes, and the skip is announced" "$([ "$rc" = 0 ] && [ "${out#*no blocklist}" != "$out" ]; echo $?)"

# One term grep cannot compile would take every other term down with it.
mkdir -p "$T/bad"
printf '%s\n' 'forbidden-term-[0-9]+' '(zzbadterm' > "$T/bad/.blocklist.local"
out=$(SCAN_ROOT="$T/bad" bash "$SCRIPT" "$T/term.md" 2>&1); rc=$?
check "a term that is not a valid regex is exit 2" "$([ "$rc" = 2 ]; echo $?)"
check "it is not reported clean, and the line is named" "$([ "${out#*clean}" = "$out" ] && [ "${out#*on line(s): 2}" != "$out" ]; echo $?)"
check "no term is printed" "$([ "${out#*zzbadterm}" = "$out" ] && [ "${out#*forbidden-term}" = "$out" ]; echo $?)"

out=$(run "$T/missing.md"); rc=$?
check "a missing file is a usage error" "$([ "$rc" = 2 ]; echo $?)"
out=$(run); rc=$?
check "no arguments is a usage error" "$([ "$rc" = 2 ]; echo $?)"

echo; echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
