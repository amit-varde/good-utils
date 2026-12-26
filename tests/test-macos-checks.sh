#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-macos-checks.sh
# Description: scripts/macos-checks.sh against stub checks in a throwaway repo.
# -----------------------------------------------------------------------------
# uname is a stub, so this runs the same on Linux and macOS. The properties:
# it refuses anywhere but macOS, runs every listed check even after a failure,
# does not run a check twice for one tree, records nothing for a dirty tree,
# and hands no release settings to a check.
#
# Usage: tests/test-macos-checks.sh
# Exit:  0 all checks passed, 1 a check failed
# State: a temp directory, removed on exit. The repo is only read.
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016,SC2034  # check() evals the single-quoted conditions, which read these variables
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/macos-checks-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
unset RELEASE_CONF
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$T/bin" "$T/repo/scripts" "$T/repo/lib"

pass=0
fail=0
out=""
rc=0
check() { # NAME CONDITION
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else
    echo "  FAIL $1"; fail=$((fail + 1))
    [ -z "$out" ] || printf '%s\n' "$out" | tail -12 | sed 's/^/       | /'
  fi
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

printf '#!/bin/sh\necho "${FAKE_UNAME:-Darwin}"\n' > "$T/bin/uname"
chmod +x "$T/bin/uname"
export PATH="$T/bin:$PATH" RUNS="$T/runs"

W="$T/repo"
cp "$REPO/scripts/macos-checks.sh" "$W/scripts/"
cp "$REPO/lib/common.bash" "$REPO/lib/release-conf.bash" "$REPO/lib/yaml-subset.bash" "$W/lib/"
printf '#!/bin/sh\necho "one $* CI=${CI:-unset} CONF=${RELEASE_CONF:-unset} SIGN=$(git config --get commit.gpgsign)" >> "$RUNS"\n' > "$W/scripts/one.sh"
printf '#!/bin/sh\necho two >> "$RUNS"\n[ ! -e "$HOME/two-fails" ] || { echo "FAIL the stub"; exit 1; }\n' > "$W/scripts/two.sh"
chmod +x "$W/scripts/"*.sh
printf 'release:\n  macos_checks:\n    - scripts/one.sh --flag\n    - scripts/two.sh\n' > "$W/release.yaml"
(
  cd "$W" && git init -q . && git add -A \
    && git -c user.name=t -c user.email=t@release.invalid commit -q -m fixture   # env-scan:ignore - .invalid is reserved and unroutable
) || { echo "cannot build the fixture" >&2; exit 1; }

mc() { out="$("$W/scripts/macos-checks.sh" "$@" 2>&1)"; rc=$?; }
ran() { [ -f "$RUNS" ] && grep -c "^$1" "$RUNS" | tr -d ' ' || echo 0; }

mc --list
check "--list prints the checks and runs none" '[ "$rc" -eq 0 ] && has "$out" "scripts/two.sh" && [ ! -e "$RUNS" ]'

FAKE_UNAME=Linux mc
check "anywhere but macOS is refused" '[ "$rc" -eq 1 ] && has "$out" "need macOS" && [ ! -e "$RUNS" ]'

: > "$HOME/two-fails"
RELEASE_CONF="$W/release.yaml" mc
check "a failing check fails the run and is named" '[ "$rc" -eq 1 ] && has "$out" "scripts/two.sh failed" && has "$out" "FAIL the stub"'
check "a check gets its arguments, CI=true, no RELEASE_CONF and no commit signing" 'grep -x "one --flag CI=true CONF=unset SIGN=false" "$RUNS" >/dev/null'

rm "$HOME/two-fails"
mc
check "a re-run runs only what had not passed" '[ "$rc" -eq 0 ] && [ "$(ran one)" -eq 1 ] && [ "$(ran two)" -eq 2 ]'
mc
check "and then nothing" '[ "$rc" -eq 0 ] && [ "$(ran one)" -eq 1 ] && [ "$(ran two)" -eq 2 ]'
mc --fresh
check "--fresh runs them all again" '[ "$rc" -eq 0 ] && [ "$(ran one)" -eq 2 ] && [ "$(ran two)" -eq 3 ]'

printf 'x\n' >> "$W/release.yaml.note"; ( cd "$W" && git add release.yaml.note )
mc; mc
check "an uncommitted change is tested every time" '[ "$rc" -eq 0 ] && [ "$(ran one)" -eq 4 ] && has "$out" "uncommitted"'

printf 'release:\n  macos_checks:\n    - scripts/absent.sh\n' > "$T/absent.yaml"
RELEASE_CONF="$T/absent.yaml" mc
check "a listed script that is missing is a failure, not a skip" '[ "$rc" -eq 1 ] && has "$out" "missing or not executable"'
printf 'release:\n  macos_checks: scripts/one.sh\n' > "$T/scalar.yaml"
RELEASE_CONF="$T/scalar.yaml" mc
check "a single value instead of a list is refused" '[ "$rc" -eq 1 ] && has "$out" "must be a list"'
printf 'release:\n  macos_checks:\n    - ../outside.sh\n' > "$T/outside.yaml"
RELEASE_CONF="$T/outside.yaml" mc
check "a path outside the repo is refused" '[ "$rc" -eq 1 ] && has "$out" "is not allowed"'
mc --bogus
check "an unknown argument is bad usage" '[ "$rc" -eq 2 ]'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
