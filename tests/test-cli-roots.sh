#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-cli-roots.sh
# Description: The tools in bin/ work from an install: they find their own
#              libraries, whatever $BU holds, and the two scanners scan the
#              repo they are pointed at, not their own install folder.
# -----------------------------------------------------------------------------
# Why this exists. Every tool used to start with ': "${BU:=<own root>}"', so an
# exported BU (env.sh puts one in every login shell) silently redirected the
# libraries to another checkout. And in env-scan and env-scan-commits, BU also
# named the repo to scan, so an installed copy would have scanned its own
# install folder. The properties below are what a Homebrew or tarball install
# needs:
#
#   * all 14 tools answer -h with BU unset, empty-dir and POISONED, run both
#     directly and through a symlink (the way Homebrew links them). The
#     poisoned BU holds a lib/common.bash that prints a marker and exits 97
#   * env-scan and env-scan-commits scan: --repo, else $BU, else the git repo
#     they are run in; with none of those they exit 2 and say so
#   * env-scan-commits has no built-in allow list: no identities.yaml in the
#     repo means exit 2 (fail closed), and --conf supplies one
#   * env-check hides the value of a secret-looking name, --show prints it,
#     and a name that is not a plain identifier is refused, never evaluated
#   * fu-open has no built-in editor, and a mapped app that is not installed
#     falls back to the system opener
#
# The "install" is a copy of bin/ and lib/ only: no identities.yaml, no tests,
# no .git, which is what the release tarball will hold.
#
# Usage: tests/test-cli-roots.sh
# Exit:  0 all checks passed, 1 a check failed
# Bash 3.2 (macOS /bin/bash) safe: no here-docs, no case inside $( ).
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/cli-roots-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_NOSYSTEM=1 HOME="$T/home"
mkdir -p "$HOME"

pass=0
fail=0
check() {
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else echo "  FAIL $1"; fail=$((fail + 1)); fi
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

TOOLS="env-check env-check-path env-scan env-scan-commits fname fu-dos2unix fu-open fu-split-file pydev pypi-setup-project pypi-validate-project run-cmd run-make run-py"

# --- the install ------------------------------------------------------------
INSTALL="$T/install/gu-0"
mkdir -p "$INSTALL" "$T/links" "$T/other" "$T/empty"
cp -R "$REPO/bin" "$REPO/lib" "$INSTALL/" || { echo "cannot copy bin/ and lib/" >&2; exit 1; }
for t in $TOOLS; do ln -s "$INSTALL/bin/$t" "$T/links/$t"; done
# Where a login shell's BU might point: a lib/common.bash that must never run.
mkdir -p "$T/poison/lib"
printf '%s\n' 'echo POISONED-COMMON-LOADED' 'exit 97' > "$T/poison/lib/common.bash"

echo "== every tool finds its own libraries =="
for t in $TOOLS; do
  bad=""
  for mode in unset empty poison; do
    case "$mode" in
      unset)  out="$(cd "$T/other" && env -u BU "$T/links/$t" -h 2>&1)"; rc=$? ;;
      empty)  out="$(cd "$T/other" && env BU="$T/empty" "$T/links/$t" -h 2>&1)"; rc=$? ;;
      poison) out="$(cd "$T/other" && env BU="$T/poison" "$INSTALL/bin/$t" -h 2>&1)"; rc=$? ;;
    esac
    if [ "$rc" -ne 0 ] || has "$out" POISONED || ! has "$out" DESCRIPTION; then bad="$bad $mode(rc=$rc)"; fi
  done
  check "$t: -h works with BU unset, empty and poisoned" '[ -z "$bad" ]'
  [ -z "$bad" ] || echo "       failed modes:$bad"
done

# --- a repo to scan ---------------------------------------------------------
AUTHOR_NAME="Test Author"
AUTHOR_MAIL="0+test-author@users.noreply.github.com"
mk_repo() { # mk_repo DIR: an empty repo on main
  mkdir -p "$1" && git -C "$1" init -q -b main
}
commit_in() { # commit_in DIR SUBJECT [NAME EMAIL]
  local d="$1" s="$2" n="${3:-$AUTHOR_NAME}" e="${4:-$AUTHOR_MAIL}"
  printf '%s\n' "$s" >> "$d/log.txt"
  git -C "$d" add -A
  GIT_AUTHOR_NAME="$n" GIT_AUTHOR_EMAIL="$e" GIT_COMMITTER_NAME="$n" GIT_COMMITTER_EMAIL="$e" \
    git -C "$d" commit -q -m "$s"
}

# A home path built at run time, so this file holds no literal for env-scan to find.
LEAK="$(printf '%s%s' '/Users/' 'zedwhite')"

CLEAN="$T/clean"; mk_repo "$CLEAN"; printf 'nothing here\n' > "$CLEAN/readme.txt"
LEAKY="$T/leaky"; mk_repo "$LEAKY"; printf 'path %s\n' "$LEAK" > "$LEAKY/leak.txt"
NOGIT="$T/nogit"; mkdir -p "$NOGIT"

echo "== env-scan scans the right repo =="
out="$(cd "$LEAKY" && env -u BU "$T/links/env-scan" 2>&1)"; rc=$?
check "in a repo with BU unset: finds the leak there" '[ "$rc" -eq 1 ] && has "$out" "[abs-path] leak.txt:1"'
check "the finding never prints the value" '! has "$out" zedwhite'
out="$(cd "$CLEAN" && env -u BU "$T/links/env-scan" 2>&1)"; rc=$?
check "a clean repo is clean, and only its own files are counted (not the install)" '[ "$rc" -eq 0 ] && has "$out" "clean (1 files"'
out="$(cd "$T/other" && env -u BU "$T/links/env-scan" --repo "$LEAKY" 2>&1)"; rc=$?
check "--repo scans that repo from anywhere" '[ "$rc" -eq 1 ] && has "$out" "[abs-path] leak.txt:1"'
out="$(cd "$CLEAN" && env BU="$LEAKY" "$T/links/env-scan" 2>&1)"; rc=$?
check "BU still names the repo to scan when --repo is absent (CI and old callers)" '[ "$rc" -eq 1 ] && has "$out" "leak.txt"'
out="$(cd "$CLEAN" && env BU="$LEAKY" "$T/links/env-scan" --repo "$CLEAN" 2>&1)"; rc=$?
check "--repo wins over BU" '[ "$rc" -eq 0 ]'
out="$(cd "$NOGIT" && env -u BU "$T/links/env-scan" 2>&1)"; rc=$?
check "no repo anywhere: exit 2 and says why" '[ "$rc" -eq 2 ] && has "$out" "No repo to scan"'
out="$(cd "$NOGIT" && env -u BU "$T/links/env-scan" --repo "$T/missing" 2>&1)"; rc=$?
check "--repo with a missing directory: exit 2" '[ "$rc" -eq 2 ] && has "$out" "Not a directory"'
out="$(cd "$NOGIT" && env -u BU "$T/links/env-scan" --repo 2>&1)"; rc=$?
check "--repo with no value: exit 2" '[ "$rc" -eq 2 ]'

echo "== env-scan-commits scans the right repo =="
ID="$T/ident"; mk_repo "$ID"
printf '%s\n' 'allow:' "  - '^Test Author <0\\+test-author@users\\.noreply\\.github\\.com>\$'" > "$ID/identities.yaml"
commit_in "$ID" "first"
commit_in "$ID" "second"
out="$(cd "$ID" && env -u BU "$T/links/env-scan-commits" --range HEAD~1..HEAD 2>&1)"; rc=$?
check "in a repo with BU unset, uses that repo's identities.yaml: clean" '[ "$rc" -eq 0 ]'
out="$(cd "$T/other" && env -u BU "$T/links/env-scan-commits" --repo "$ID" --range HEAD~1..HEAD 2>&1)"; rc=$?
check "--repo from anywhere" '[ "$rc" -eq 0 ]'
out="$(cd "$T/other" && env BU="$ID" "$T/links/env-scan-commits" --range HEAD~1..HEAD 2>&1)"; rc=$?
check "BU still names the repo when --repo is absent" '[ "$rc" -eq 0 ]'
BAD_MAIL="$(printf '%s@%s' someone an-employer.example)"
commit_in "$ID" "third" "Someone Else" "$BAD_MAIL"
out="$(cd "$ID" && env -u BU "$T/links/env-scan-commits" --range HEAD~1..HEAD 2>&1)"; rc=$?
check "an identity not on the list fails" '[ "$rc" -eq 1 ]'
check "and its address is never printed" '! has "$out" "$BAD_MAIL" && ! has "$out" employer'
out="$(cd "$CLEAN" && env -u BU "$T/links/env-scan-commits" --range HEAD..HEAD 2>&1)"; rc=$?
check "a repo with no identities.yaml fails closed: exit 2, no built-in list" '[ "$rc" -eq 2 ] && has "$out" "allow list not found"'
check "the install holds no identities.yaml to fall back on" '[ ! -e "$INSTALL/identities.yaml" ]'
commit_in "$CLEAN" "one"
commit_in "$CLEAN" "two"
out="$(cd "$CLEAN" && env -u BU "$T/links/env-scan-commits" --conf "$ID/identities.yaml" --range HEAD~1..HEAD 2>&1)"; rc=$?
check "--conf supplies a list for a repo without one" '[ "$rc" -eq 0 ]'
out="$(cd "$NOGIT" && env -u BU "$T/links/env-scan-commits" 2>&1)"; rc=$?
check "no repo anywhere: exit 2 and says why" '[ "$rc" -eq 2 ] && has "$out" "no repo to scan"'
out="$(cd "$NOGIT" && env -u BU "$T/links/env-scan-commits" --repo "$T/missing" 2>&1)"; rc=$?
check "--repo with a missing directory: exit 2" '[ "$rc" -eq 2 ] && has "$out" "not a directory"'

echo "== env-check hides secrets =="
out="$(env -u ENV_CHECK_SECRET_RE CLI_PLAIN=visible-value CLI_API_TOKEN=tok-value-1 CLI_Password=pw-value-2 "$T/links/env-check" CLI_PLAIN CLI_API_TOKEN CLI_Password 2>&1)"; rc=$?
check "a plain variable shows its value" 'has "$out" "CLI_PLAIN is set: visible-value"'
check "a TOKEN name is set but hidden" 'has "$out" "CLI_API_TOKEN is set: (hidden" && ! has "$out" tok-value-1'
check "the match ignores case" 'has "$out" "CLI_Password is set: (hidden" && ! has "$out" pw-value-2'
check "all set: exit 0" '[ "$rc" -eq 0 ]'
out="$(env CLI_API_TOKEN=tok-value-1 "$T/links/env-check" --show CLI_API_TOKEN 2>&1)"; rc=$?
check "--show prints it" '[ "$rc" -eq 0 ] && has "$out" "CLI_API_TOKEN is set: tok-value-1"'
out="$(env CLI_PLAIN=visible-value ENV_CHECK_SECRET_RE='PLAIN' "$T/links/env-check" CLI_PLAIN 2>&1)"
check "ENV_CHECK_SECRET_RE replaces the name rule" 'has "$out" "CLI_PLAIN is set: (hidden" && ! has "$out" visible-value'
out="$(env -u CLI_MISSING "$T/links/env-check" CLI_MISSING 2>&1)"; rc=$?
check "a missing variable: exit 1" '[ "$rc" -eq 1 ] && has "$out" "CLI_MISSING is NOT set"'
MARK="$T/pwned"
out="$(env CLI_PLAIN=x "$T/links/env-check" "CLI_PLAIN[\$(touch $MARK)]" 2>&1)"; rc=$?
check "a name with a command substitution is refused, not evaluated" '[ "$rc" -eq 1 ] && [ ! -e "$MARK" ] && has "$out" "not a valid variable name"'
out="$("$T/links/env-check" 2>&1)"; rc=$?
check "no names: usage and exit 1" '[ "$rc" -eq 1 ] && has "$out" USAGE'

echo "== fu-open has no built-in editor =="
check "no mention of Cursor in the tool" '! grep -qi cursor "$REPO/bin/fu-open"'
STUBS="$T/stubs"; mkdir -p "$STUBS"
printf '%s\n' '#!/bin/sh' 'echo "open $*" >> "$STUB_LOG"' \
  'if [ "$1" = "-Ra" ] && [ -n "${STUB_NO_APP:-}" ]; then exit 1; fi' 'exit 0' > "$STUBS/open"
printf '%s\n' '#!/bin/sh' 'echo "xdg-open $*" >> "$STUB_LOG"' 'exit 0' > "$STUBS/xdg-open"
chmod +x "$STUBS/open" "$STUBS/xdg-open"
run_open() { # run_open LOGFILE [VAR=VALUE...] -- FILE
  local log="$1"; shift
  : > "$log"
  env -u EDITOR_APP PATH="$STUBS:$PATH" STUB_LOG="$log" "$@" 2>&1
}
printf 'x\n' > "$T/notes.txt"; printf '{}\n' > "$T/p.code-workspace"
if [ "${OSTYPE:-}" = "${OSTYPE#darwin}" ]; then
  run_open "$T/log1" "$T/links/fu-open" "$T/p.code-workspace" >/dev/null
  check "linux: a workspace opens with the system opener" 'has "$(cat "$T/log1")" "xdg-open $T/p.code-workspace"'
  run_open "$T/log2" "$T/links/fu-open" "$T/notes.txt" >/dev/null
  check "linux: a .txt opens with the system opener" 'has "$(cat "$T/log2")" "xdg-open $T/notes.txt"'
else
  run_open "$T/log1" "$T/links/fu-open" "$T/p.code-workspace" >/dev/null
  check "macos: a workspace with EDITOR_APP unset opens with plain open" '[ "$(cat "$T/log1")" = "open $T/p.code-workspace" ]'
  run_open "$T/log2" EDITOR_APP="Some Editor.app" "$T/links/fu-open" "$T/p.code-workspace" >/dev/null
  check "macos: EDITOR_APP is used when set" 'has "$(cat "$T/log2")" "open -a Some Editor.app $T/p.code-workspace"'
  run_open "$T/log3" "$T/links/fu-open" "$T/notes.txt" >/dev/null
  check "macos: .txt uses Sublime Text when it is installed" 'has "$(cat "$T/log3")" "open -a Sublime Text.app $T/notes.txt"'
  run_open "$T/log4" STUB_NO_APP=1 "$T/links/fu-open" "$T/notes.txt" >/dev/null
  check "macos: .txt falls back to plain open when it is not" 'has "$(cat "$T/log4")" "open $T/notes.txt" && ! has "$(cat "$T/log4")" "open -a"'
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
