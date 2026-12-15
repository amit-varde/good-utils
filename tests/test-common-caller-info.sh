#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: env/tests/test-common-caller-info.sh
# Description: err and die name the line of their caller, not of die itself
# -----------------------------------------------------------------------------
# die() calls err(), and err() asks _get_caller_info for "[line:file]". The
# helper looked one frame too shallow for die, so every die printed its own
# line ("[126:common.bash]") and said nothing about where the failure was.
# A message that points at the logging helper cannot be traced, so this plants
# a die and an err at known lines and checks that the message names them.
#
# Runs the probe under bash and, where it is installed, zsh: the helper has a
# separate branch for each, and tests/check-helper-drift.sh keeps the copy in
# bootstrap.sh identical.
#
# Usage: tests/test-common-caller-info.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/caller-info-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

pass=0
fail=0
check() {
    if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
    else echo "  FAIL $1"; fail=$((fail + 1)); [ -n "${out:-}" ] && printf '%s\n' "$out" | sed 's/^/       | /'; fi
}
contains() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

# The probe. Line numbers matter: die is on line 4, err on line 7, the nested
# die (two functions deep) on line 10.
cat > "$T/probe.bash" <<PROBE
source "$REPO/lib/common.bash"
BU_VERBOSE_LEVEL=0
f() {
    die "plain die"
}
g() {
    err "plain err"
}
h() {
    die "nested die"
}
outer() { h; }
case "\$1" in
    die)    f ;;
    err)    g ;;
    nested) outer ;;
esac
PROBE

probe() {   # probe SHELL MODE -> the message on stderr, colour codes removed
    "$1" "$T/probe.bash" "$2" 2>&1 >/dev/null | sed $'s/\033\\[[0-9;]*m//g'
}

for sh in bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || { echo "  skip  $sh is not installed"; continue; }
    echo "$sh"
    out="$(probe "$sh" die)"
    check "die names the line that called it"      'contains "$out" "[4:probe.bash] plain die"'
    check "die no longer names common.bash"        '! contains "$out" "common.bash"'
    out="$(probe "$sh" err)"
    check "err still names the line that called it" 'contains "$out" "[7:probe.bash] plain err"'
    out="$(probe "$sh" nested)"
    check "die in a nested call names its own line, not its caller's" \
          'contains "$out" "[10:probe.bash] nested die"'
done

if [ "$fail" -eq 0 ]; then echo "$pass checks passed"; exit 0; fi
echo "$fail failed, $pass passed"
exit 1
