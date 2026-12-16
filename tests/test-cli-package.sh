#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-cli-package.sh
# Description: Build the command-line tarball, unpack it, and run every tool in
#              it with $BU pointing somewhere wrong.
# -----------------------------------------------------------------------------
# Why this exists. Every other test runs from a checkout, where a file left out
# of packaging/manifest-cli.yaml is still there. This one runs only what a user
# would have. The properties below are:
#
#   * scripts/build-tarball.sh builds gu-<version>.tar.gz and a checksum that
#     verifies, and builds the same bytes twice
#   * the tarball holds the manifest's files and nothing else, under
#     gu-<version>/, with the executables still executable
#   * all 14 tools answer -h, run directly and through a symlink (the way an
#     installer links them), and each does a real piece of work
#   * gu finds its libexec/, reports the version and prefix, every command file
#     loads, and gu ctx reads a repo
#   * the two tools/ scripts find their libraries and gh/ defaults
#
# $BU is exported for every run and points at a directory whose lib/common.bash
# and bin/run-cmd print POISONED and exit 97. No tool may load either.
#
# The package is built from HEAD: commit before running this, or the change
# under test is not in it.
#
# Usage: tests/test-cli-package.sh
# Exit:  0 all checks passed, 1 a check failed
# State: a temp directory, removed on exit. The repo is only read.
# Bash 3.2 (macOS /bin/bash) safe.
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/cli-package-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT

pass=0
fail=0
out=""
rc=0
check() { # NAME CONDITION
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else
    echo "  FAIL $1"; fail=$((fail + 1))
    [ -z "$out" ] || { echo "       rc=$rc, last lines:"; printf '%s\n' "$out" | tail -8 | sed 's/^/       | /'; }
  fi
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
# run CMD... : sets out and rc
run() { out="$("$@" 2>&1)"; rc=$?; }

TOOLS="env-check env-check-path env-scan env-scan-commits fname fu-dos2unix fu-open fu-split-file pydev pypi-setup-project pypi-validate-project run-cmd run-make run-py"

echo "== build =="
VER="$(git -C "$REPO" show HEAD:plugins/gu/VERSION | tr -d '[:space:]')"
TB="$T/dist/gu-$VER.tar.gz"
run "$REPO/scripts/build-tarball.sh" --out "$T/dist"
check "scripts/build-tarball.sh builds gu-$VER.tar.gz" '[ "$rc" -eq 0 ] && [ -s "$TB" ] && [ -s "$TB.sha256" ]'
[ -s "$TB" ] || { echo; echo "$pass passed, $fail failed"; exit 1; }
SHA_CMD="shasum -a 256"; command -v shasum >/dev/null 2>&1 || SHA_CMD="sha256sum"
check "the checksum verifies" '( cd "$T/dist" && $SHA_CMD -c "gu-$VER.tar.gz.sha256" >/dev/null 2>&1 )'
run "$REPO/scripts/build-tarball.sh" --out "$T/dist2"
check "a second build gives the same bytes" 'cmp -s "$TB" "$T/dist2/gu-$VER.tar.gz"'
run "$REPO/scripts/build-tarball.sh" --ref no-such-ref --out "$T/dist3"
check "an unknown ref fails and writes nothing" '[ "$rc" -eq 1 ] && [ ! -e "$T/dist3" ]'
run "$REPO/scripts/build-tarball.sh" --frobnicate
check "an unknown option is bad usage" '[ "$rc" -eq 2 ]'

echo "== what is in it =="
listed="$( cd "$REPO" && source lib/common.bash && source lib/release-tarball.bash \
  && release_tarball_manifest_load HEAD packaging/manifest-cli.yaml \
  && printf '%s\n' "${TARBALL_MANIFEST_FILES[@]}" | LC_ALL=C sort )"
entries="$(tar -tzf "$TB")"
held="$(printf '%s\n' "$entries" | grep -v '/$' | sed "s|^gu-$VER/||" | LC_ALL=C sort)"
out=""
check "every entry is under gu-$VER/" '[ -z "$(printf "%s\n" "$entries" | grep -v "^gu-$VER/")" ]'
check "its files are the manifest's, no more and no fewer" '[ -n "$listed" ] && [ "$held" = "$listed" ]'

mkdir -p "$T/install" && tar -xzf "$TB" -C "$T/install" || { echo "cannot unpack $TB" >&2; exit 1; }
INSTALL="$T/install/gu-$VER"
GU="$INSTALL/plugins/gu/bin/gu"
bad=""
for f in "$INSTALL"/bin/* "$INSTALL"/tools/*.sh "$GU"; do [ -x "$f" ] || bad="$bad ${f#"$INSTALL"/}"; done
check "the tools, tools/*.sh and gu are executable" '[ -z "$bad" ]'
check "exactly the 14 tools are in bin/" '[ "$(cd "$INSTALL/bin" && echo *)" = "$TOOLS" ]'

# --- from here on, nothing may touch the checkout ---------------------------
export GIT_CONFIG_NOSYSTEM=1 HOME="$T/home"
mkdir -p "$HOME" "$T/links" "$T/work" "$T/poison/lib" "$T/poison/bin"
git config --global user.name  "Test Author"
git config --global user.email "0+test-author@users.noreply.github.com"
git config --global commit.gpgsign false
git config --global init.defaultBranch main
for t in $TOOLS; do ln -s "$INSTALL/bin/$t" "$T/links/$t"; done
ln -s "$GU" "$T/links/gu"
printf '%s\n' 'echo POISONED' 'exit 97' > "$T/poison/lib/common.bash"
printf '%s\n' '#!/bin/sh' 'echo POISONED' 'exit 97' > "$T/poison/bin/run-cmd"
chmod +x "$T/poison/bin/run-cmd"
export BU="$T/poison"
cd "$T/work" || exit 1
L="$T/links"

echo "== every tool answers -h, BU poisoned =="
for t in $TOOLS; do
  bad=""
  for path in "$L/$t" "$INSTALL/bin/$t"; do
    run "$path" -h
    if [ "$rc" -ne 0 ] || has "$out" POISONED || ! has "$out" DESCRIPTION; then bad="$bad $path(rc=$rc)"; fi
  done
  check "$t -h, linked and direct" '[ -z "$bad" ]'
done

echo "== every tool does its work =="
mk_repo() { mkdir -p "$1" && git -C "$1" init -q; }
# A home path built at run time, so this file holds no literal for env-scan to find.
LEAK="$(printf '%s%s' '/Users/' 'zedwhite')"
CLEAN="$T/clean"; mk_repo "$CLEAN"; printf 'nothing here\n' > "$CLEAN/readme.txt"
git -C "$CLEAN" add -A && git -C "$CLEAN" commit -q -m one
LEAKY="$T/leaky"; mk_repo "$LEAKY"; printf 'path %s\n' "$LEAK" > "$LEAKY/leak.txt"
ID="$T/ident"; mk_repo "$ID"
printf '%s\n' 'allow:' "  - '^Test Author <0\\+test-author@users\\.noreply\\.github\\.com>\$'" > "$ID/identities.yaml"
git -C "$ID" add -A && git -C "$ID" commit -q -m one
printf 'x\n' > "$ID/x" && git -C "$ID" add -A && git -C "$ID" commit -q -m two

run "$L/env-scan" --repo "$CLEAN"
check "env-scan: a clean repo passes" '[ "$rc" -eq 0 ]'
run "$L/env-scan" --repo "$LEAKY"
check "env-scan: a home path is found" '[ "$rc" -eq 1 ] && has "$out" "[abs-path] leak.txt:1"'
run "$L/env-scan-commits" --repo "$ID" --range HEAD~1..HEAD
check "env-scan-commits: reads that repo's identities.yaml" '[ "$rc" -eq 0 ]'
run env CLI_PLAIN=visible "$L/env-check" CLI_PLAIN
check "env-check" '[ "$rc" -eq 0 ] && has "$out" "CLI_PLAIN is set: visible"'
run "$L/env-check-path"
check "env-check-path" '[ "$rc" -eq 0 ] && has "$out" "/bin"'
run "$L/fname" "$CLEAN/readme.txt"
check "fname" '[ "$rc" -eq 0 ] && [ "$out" = "$CLEAN/readme.txt" ]'
printf 'a\r\nb\r\n' > crlf.txt
run "$L/fu-dos2unix" crlf.txt
check "fu-dos2unix" '[ "$rc" -eq 0 ] && [ "$(wc -c < crlf.txt | tr -d " ")" = 4 ]'
i=0; : > big.txt; while [ "$i" -lt 200 ]; do echo "line $i of the file to split" >> big.txt; i=$((i + 1)); done
run "$L/fu-split-file" -f big.txt --size 1K -out parts
check "fu-split-file" '[ "$rc" -eq 0 ] && [ "$(ls parts | wc -l | tr -d " ")" -gt 1 ] && [ "$(cat parts/* | wc -l | tr -d " ")" = 200 ]'
mkdir -p "$T/stubs"
for s in open xdg-open; do printf '%s\n' '#!/bin/sh' 'echo "opened $*"' > "$T/stubs/$s"; chmod +x "$T/stubs/$s"; done
run env -u EDITOR_APP PATH="$T/stubs:$PATH" "$L/fu-open" crlf.txt
check "fu-open" '[ "$rc" -eq 0 ] && has "$out" "crlf.txt"'
run "$L/pydev"
check "pydev" '[ "$rc" -eq 0 ] && has "$out" ython'
# The two pypi tools need a network and a package index for real work, so each
# is run far enough to load its libraries and refuse an argument.
for t in pypi-setup-project pypi-validate-project; do
  run "$L/$t" --no-such-option
  check "$t: refuses an unknown option" '[ "$rc" -ne 0 ] && ! has "$out" POISONED && ! has "$out" "No such file"'
done
run env RUN_OUT="$T/run.out" "$L/run-cmd" echo from-run-cmd
check "run-cmd" '[ "$rc" -eq 0 ] && has "$(cat "$T/run.out")" from-run-cmd'
printf 'all:\n\t@echo from-run-make\n' > Makefile
run env RUN_OUT="$T/make.out" "$L/run-make"
check "run-make (runs the package's run-cmd, not BU's)" '[ "$rc" -eq 0 ] && has "$out" from-run-make && ! has "$out" POISONED'
printf 'print("from-run-py")\n' > script.py
run env RUN_OUT="$T/py.out" "$L/run-py" script.py
check "run-py (runs the package's run-cmd, not BU's)" '[ "$rc" -eq 0 ] && has "$out" from-run-py && ! has "$out" POISONED'

echo "== gu =="
run "$L/gu" --version
check "gu --version" '[ "$rc" -eq 0 ] && [ "$out" = "good-utils $VER" ]'
run "$L/gu" --prefix
check "gu --prefix is the unpacked plugin folder" '[ "$rc" -eq 0 ] && [ "$out" = "$INSTALL/plugins/gu" ]'
run "$L/gu" help
check "gu help lists the commands" '[ "$rc" -eq 0 ] && has "$out" "usage: gu <command>" && has "$out" "  ctx "'
bad=""; n=0
for c in "$INSTALL"/plugins/gu/libexec/cmd/*.sh; do
  n=$((n + 1))
  run bash -c 'GU_HOME="$1"; . "$GU_HOME/lib.sh"; . "$2"; declare -F main >/dev/null' load "$INSTALL/plugins/gu/libexec" "$c"
  { [ "$rc" -eq 0 ] && ! has "$out" "No such file"; } || bad="$bad ${c##*/}"
done
out="$bad"
check "every command file loads ($n of them)" '[ -z "$bad" ] && [ "$n" -gt 10 ]'
run bash -c 'GU_HOME="$1"; . "$GU_HOME/lib.sh"; . "$GU_HOME/cmd/release.sh"; release_notes_hint "$2" 0' hint "$INSTALL/plugins/gu/libexec" "$CLEAN"
check "gu release reaches its release.yaml reader" '[ "$rc" -eq 0 ] && has "$out" "release_schema"'
run "$L/gu" ctx "$CLEAN"
check "gu ctx reads a repo" '[ "$rc" -eq 0 ] && has "$out" "repo: $CLEAN"'

echo "== tools/ =="
run "$INSTALL/tools/gh_pr_template.sh" --list --repo "$CLEAN"
check "gh_pr_template.sh reads gh/pr_templates.yaml" '[ "$rc" -eq 0 ] && has "$out" bug && ! has "$out" POISONED'
run "$INSTALL/tools/gh_ruleset.sh" -h
check "gh_ruleset.sh loads its libraries" '[ "$rc" -eq 0 ] && has "$out" USAGE && ! has "$out" POISONED'
# --list asks GitHub what is applied; a stub gh answers "nothing".
mkdir -p "$T/fake-gh"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$T/fake-gh/gh" && chmod +x "$T/fake-gh/gh"
run env PATH="$T/fake-gh:$PATH" "$INSTALL/tools/gh_ruleset.sh" --list --repo test-owner/test-repo
check "gh_ruleset.sh reads gh/branchset_rules.yaml" 'has "$out" default_branch && ! has "$out" POISONED'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
