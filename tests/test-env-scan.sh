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

# grep rejects the whole alternation for one bad term, so a scan that carried on
# would check no term at all and report clean.
echo "a blocklist term that is not a valid regex"
rm "$SRC/long-line.txt"
printf 'a line holding zzgoodterm\n' > "$SRC/probe.txt"
# A good term on line 2, then one bad term per case on line 3.
for bad in '(zzbadterm' 'zzbadterm[' 'zzbadterm\'; do
    printf '# comment\nzzgoodterm\n%s\n' "$bad" > "$SRC/.blocklist.local"
    out="$(env BU="$SRC" bash "$SRC/bin/env-scan" 2>&1)"; rc=$?
    check "$bad: exit 2, not clean"     '[ "$rc" -eq 2 ] && ! contains "$out" "clean"'
    check "$bad: names the line"        'contains "$out" "on line(s): 3"'
    check "$bad: never prints a term"   '! contains "$out" "zzbadterm" && ! contains "$out" "zzgoodterm"'
done
out="$(scan)"; rc=$?
check "--only another category still refuses the list" '[ "$rc" -eq 2 ]'

printf 'zzgoodterm\n' > "$SRC/.blocklist.local"
out="$(env BU="$SRC" bash "$SRC/bin/env-scan" --only blocklist 2>&1)"; rc=$?
check "the good term alone is found" '[ "$rc" -eq 1 ] && contains "$out" "[blocklist] probe.txt:1"'
printf 'zzgoodterm' > "$SRC/.blocklist.local"
out="$(env BU="$SRC" bash "$SRC/bin/env-scan" --only blocklist 2>&1)"; rc=$?
check "and with no newline at the end of the list" '[ "$rc" -eq 1 ]'

# A CR left on a term matches no LF line, so the scan would report clean.
echo "a blocklist with CRLF line endings"
printf '# comment\r\n\r\nzzgoodterm\r\nzzotherterm\r\n' > "$SRC/.blocklist.local"
out="$(env BU="$SRC" bash "$SRC/bin/env-scan" --only blocklist 2>&1)"; rc=$?
check "the term is still found" '[ "$rc" -eq 1 ] && contains "$out" "[blocklist] probe.txt:1"'

# root reads a file whatever its mode, so there is nothing to check there.
if [ "$(id -u)" -ne 0 ]; then
    echo "a blocklist that cannot be read"
    chmod 000 "$SRC/.blocklist.local"
    out="$(env BU="$SRC" bash "$SRC/bin/env-scan" 2>&1)"; rc=$?
    check "is exit 2, not clean" '[ "$rc" -eq 2 ] && contains "$out" "cannot read"'
    chmod 600 "$SRC/.blocklist.local"
fi

# The release notes are checked against the same list. The function is taken
# from create_release.sh alone; a whole release run takes minutes.
echo "create_release.sh: notes checked against an unusable blocklist"
printf 'zzgoodterm\n(zzbadterm\n' > "$SRC/.blocklist.local"
printf 'notes mentioning zzgoodterm\n' > "$T/notes.md"
out="$(
    _REL_DIR="$SRC"
    . "$SRC/lib/scan-patterns.bash"
    die()     { echo "DIED: $*"; exit 1; }
    warn()    { echo "WARNED: $*"; }
    confirm() { return 0; }
    eval "$(sed -n '/^notes_sanity() {/,/^}/p' "$SRC/create_release.sh")"
    notes_sanity "$T/notes.md" 2>&1 && echo "PASSED"
)"; rc=$?
check "stops the release"      '[ "$rc" -eq 1 ] && contains "$out" "DIED:" && ! contains "$out" "PASSED"'
check "never prints a term"    '! contains "$out" "zzbadterm" && ! contains "$out" "zzgoodterm"'
rm "$SRC/.blocklist.local" "$SRC/probe.txt"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
