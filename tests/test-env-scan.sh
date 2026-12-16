#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-env-scan.sh
# DESCRIPTION: bin/env-scan reports a finding however long the line holding it
#   is, and still passes a long line that holds only placeholders.
# -----------------------------------------------------------------------------
# A minified file is one very long line with many matches. A check that stops
# reading at the first real one, under pipefail, turns the writer's broken pipe
# into "nothing found": a secret gate that passes exactly what it should stop.
#
# Runs against a throwaway copy of this checkout, so it tests the working tree.
#
# USAGE: tests/test-env-scan.sh
# EXIT:  0 all checks passed, 1 a check failed
# STATE: only a temporary directory, removed on exit
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/env-scan-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_NOSYSTEM=1 HOME="$T/home"
mkdir -p "$HOME"

pass=0
fail=0
check() {
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else echo "  FAIL $1"; fail=$((fail + 1)); fi
}
contains() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

SRC="$T/src"
mkdir -p "$SRC"
( cd "$REPO" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf - ) | tar -xf - -C "$SRC"
git -C "$SRC" init -q -b main

# Built from parts, so that this file holds no path the scanner would report.
HOMES="Users"
REAL="/$HOMES/realperson"
PLACEHOLDER="/$HOMES/username"

# long_line TEXT FILE: TEXT twenty thousand times on one line, well past a pipe buffer.
long_line() { awk -v s="$1 " 'BEGIN { for (i = 0; i < 20000; i++) printf "%s", s; print "" }' > "$2"; }
scan() { env BU="$SRC" bash "$SRC/bin/env-scan" --only abs-path 2>&1; }

echo "a long line of real paths"
long_line "$REAL" "$SRC/long-line.txt"
out="$(scan)"; rc=$?
check "is reported"                 '[ "$rc" -eq 1 ] && contains "$out" "[abs-path] long-line.txt:1"'
check "the path itself is not echoed" '! contains "$out" "realperson"'

echo "a long line of placeholders"
long_line "$PLACEHOLDER" "$SRC/long-line.txt"
out="$(scan)"; rc=$?
check "is clean"                    '[ "$rc" -eq 0 ]'

echo "one real path at the end of a long line of placeholders"
long_line "$PLACEHOLDER" "$SRC/long-line.txt"
printf '%s' "$REAL" >> "$SRC/long-line.txt"
out="$(scan)"; rc=$?
check "is reported"                 '[ "$rc" -eq 1 ] && contains "$out" "long-line.txt"'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
