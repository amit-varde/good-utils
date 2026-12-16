#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-gu-dev.sh
# DESCRIPTION: `gu dev` and `gu pins` as the gu command runs them, against
#   throwaway repos. No network, no gh. Checks:
#     - help works with no command, and needs no pyyaml
#     - a verb works spelled `--<verb>` and `<verb>`, and --dry-run works after it
#     - a dry run of start-minor names the branch and writes nothing
#     - missing pyyaml, and a missing or too-old Python, stop with the install
#       command and exit 2 before anything is written; pins needs no pyyaml
#     - gu pins reports a submodule and exits 2 where there is no .gitmodules
#   The Python logic itself is covered by tests/py (pytest).
# USAGE:       tests/test-gu-dev.sh
# REQUIRES:    git, and python3 (3.11+) with pyyaml on PATH, or GU_PYTHON set
# EXIT:        0 every check passed, 1 at least one failed
# STATE:       creates one temp directory and removes it on exit
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GU="$REPO/plugins/gu/bin/gu"
T="$(mktemp -d "${TMPDIR:-/tmp}/gu-dev-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { # NAME EXIT_CODE [DETAIL]
  if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "  ok   $1"
  else fail=$((fail + 1)); echo "  FAIL $1 ${3:+($3)}"; fi
}
has() { case "$1" in *"$2"*) echo 0 ;; *) echo 1 ;; esac; }

# Keep the user's git config (signing, hooks) out of the throwaway repos.
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
: >"$GIT_CONFIG_GLOBAL"
unset GU_COLOR NO_COLOR DRY_RUN NAME Name release major minor patch GU_FORCE
PY="${GU_PYTHON:-$(command -v python3)}"
REAL_PY=$("$PY" -c 'import sys; print(sys.executable)' 2>/dev/null) || REAL_PY=""
if [ -z "$REAL_PY" ] || ! "$REAL_PY" -c 'import sys, yaml; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
  echo "  FAIL needs python3 3.11+ with pyyaml (set GU_PYTHON)"; exit 1
fi
export GU_PYTHON="$REAL_PY"

git_q() { git -C "$1" "${@:2}" >/dev/null 2>&1; }
product="$T/product"
mkdir -p "$product"
printf '[project]\nname = "demo"\nversion = "1.4.0"\n' >"$product/pyproject.toml"
git_q "$product" init -b main
git_q "$product" config user.email user@example.invalid
git_q "$product" config user.name Dev
git_q "$product" add pyproject.toml
git_q "$product" commit -m init
git_q "$product" update-ref refs/remotes/origin/main HEAD
git_q "$product" tag -a v1.4.0 -m v1.4.0
printf 'workspace.yaml\n' >>"$product/.git/info/exclude"
printf '%s\n' 'default_branch: main' 'minor_branch_prefix: minor/' 'patch_branch_prefix: patch/' \
  'major_branch_prefix: major/' 'repos:' '  - name: product' '    path: .' '    product: true' \
  '    submodule: false' '    version_files:' '      - pyproject.toml' >"$product/workspace.yaml"

echo "help"
out=$(cd "$T" && bash "$GU" dev 2>&1); rc=$?
check "gu dev with no command prints the help" "$([ "$rc" = 0 ] && [ "$(has "$out" "bump-versions")" = 0 ]; echo $?)" "rc=$rc"
check "the help names gu dev" "$(has "$out" "gu dev")"
out=$(bash "$GU" help 2>&1)
check "gu help lists dev and pins" "$([ "$(printf '%s\n' "$out" | grep -cE '^  (dev|pins) ')" = 2 ]; echo $?)"

echo "verbs and options"
out=$(cd "$product" && bash "$GU" dev status 2>&1); rc=$?
check "gu dev status runs" "$([ "$rc" = 0 ]; echo $?)" "rc=$rc $out"
check "status names the repo and branch" "$(has "$out" "product  main")" "$out"
out2=$(cd "$product" && bash "$GU" dev --status 2>&1)
check "--status is the same command" "$([ "$out" = "$out2" ]; echo $?)" "$out2"
out=$(cd "$product" && bash "$GU" dev start-minor --name price --release 1.4.0 --dry-run 2>&1); rc=$?
check "--dry-run after the command is accepted" "$([ "$rc" = 0 ]; echo $?)" "rc=$rc $out"
check "the dry run names the branch" "$(has "$out" "minor/1-price")" "$out"
check "the dry run left the branch alone" "$([ "$(git -C "$product" branch --show-current)" = main ]; echo $?)"
check "the dry run created no branch" "$([ -z "$(git -C "$product" branch --list 'minor/*')" ]; echo $?)"
check "the dry run left no journal" "$([ ! -e "$product/.git/gu/dev-journal.json" ]; echo $?)"
out=$(cd "$product" && bash "$GU" dev --nope 2>&1); rc=$?
check "an unknown command is refused" "$([ "$rc" != 0 ]; echo $?)" "rc=$rc"

echo "requirements"
# A Python with no site-packages: the stdlib works, pyyaml does not import.
printf '#!/bin/sh\nexec "%s" -S -s "$@"\n' "$REAL_PY" >"$T/py-noyaml"
printf '#!/bin/sh\nexit 1\n' >"$T/py-broken"
chmod +x "$T/py-noyaml" "$T/py-broken"
before=$(git -C "$product" for-each-ref | cksum)
out=$(cd "$product" && GU_PYTHON="$T/py-noyaml" bash "$GU" dev bump-versions </dev/null 2>&1); rc=$?
check "missing pyyaml exits 2" "$([ "$rc" = 2 ]; echo $?)" "rc=$rc"
check "missing pyyaml is named" "$(has "$out" "pyyaml is not installed")" "$out"
check "the message gives the install command" "$(has "$out" "Install it with:")" "$out"
check "the message says nothing changed" "$(has "$out" "Nothing was changed")" "$out"
check "nothing changed" "$([ "$(git -C "$product" for-each-ref | cksum)" = "$before" ] && [ -z "$(git -C "$product" status --porcelain)" ]; echo $?)"
out=$(cd "$product" && GU_PYTHON="$T/py-noyaml" bash "$GU" dev --help </dev/null 2>&1); rc=$?
check "help needs no pyyaml" "$([ "$rc" = 0 ]; echo $?)" "rc=$rc $out"
out=$(cd "$product" && GU_PYTHON="$T/py-broken" bash "$GU" dev status </dev/null 2>&1); rc=$?
check "a Python that does not run exits 2" "$([ "$rc" = 2 ]; echo $?)" "rc=$rc"
check "and asks for Python 3.11" "$(has "$out" "Python 3.11 or newer is needed")" "$out"
out=$(cd "$product" && GU_FORCE=1 GU_PYTHON="$T/py-noyaml" bash "$GU" dev status 2>&1 </dev/null); rc=$?
check "-f does not install anything" "$([ "$rc" = 2 ]; echo $?)" "rc=$rc"

echo "gu pins"
lib="$T/lib"
mkdir -p "$lib"
printf 'x\n' >"$lib/f"
git_q "$lib" init -b main
git_q "$lib" config user.email user@example.invalid
git_q "$lib" config user.name Dev
git_q "$lib" add f
git_q "$lib" commit -m init
git_q "$lib" tag v0.1.0
git_q "$product" -c protocol.file.allow=always submodule add "$lib" libs/lib
git_q "$product" commit -m "add lib"
out=$(cd "$product" && GU_PYTHON="$T/py-noyaml" bash "$GU" pins --report 2>&1); rc=$?
check "pins runs without pyyaml" "$([ "$rc" = 0 ]; echo $?)" "rc=$rc $out"
check "pins reports the submodule as pinned" "$(has "$out" "libs/lib")" "$out"
check "pins shows its tag" "$(has "$out" "v0.1.0")" "$out"
out=$(cd "$product" && bash "$GU" pins --require-branch main 2>&1); rc=$?
check "--require-branch fails a pinned submodule" "$([ "$rc" = 1 ]; echo $?)" "rc=$rc"
check "and points at gu dev finish" "$(has "$out" "gu dev finish")" "$out"
out=$(cd "$T" && bash "$GU" pins 2>&1); rc=$?
check "pins outside a repo with submodules exits 2" "$([ "$rc" = 2 ]; echo $?)" "rc=$rc $out"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
