#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: env/tests/test-gu-submodule-sync.sh
# Description: submodule depth of `gu update --ff`, against a throwaway $WORK.
#              No network, no gh.
# -----------------------------------------------------------------------------
# One rule: the submodules reported as updated are the ones that actually moved,
# and only down to the depth that was asked for. `--recursive <depth>` is a count
# of levels, so it is checked as one: 0 (the default) touches none, 1 the repo's
# own and stops, 2 and -1 both reach the bottom of this fixture, every spelling
# carries the same number, and a depth that is not a level count is refused with
# nothing changed. Then the skips that hold at every depth: a dirty or unpushed
# submodule is never touched, and a parent that cannot move is not descended into.
#
# The case this exists for: `git submodule update` matches its pathspec against
# gitlinks in the repo it runs in, so one `git -C <top> submodule update
# --recursive -- sub/nested` matches nothing and silently does nothing. Nested
# drift must be updated in the repo that records it.
#
# Fixtures are bare repos with file:// URLs, three deep (top -> sub -> nested):
#   chain  top c1->sub s1->nested n1, then c2->s2->n2 pushed: one pull moves all
#          three, so the walk has to reach depth two.
#   flat   top c1->sub s1->nested n1, then c2 touching only README: the parent
#          never moves, so nested drift can only come from a local checkout.
#
# Usage: tests/test-gu-submodule-sync.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The scripts under test resolve the repo from $BU, which env.sh exports into
# every configured shell. Without this, running the tests from your own shell
# would silently test a DIFFERENT checkout.
export BU="$REPO"

U="$REPO/claude/skills/gu-common/bin/gu"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/gu-subsync-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$T" ] && [ -d "$T" ] || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
WORK="$T/work"
mkdir -p "$WORK"

pass=0
fail=0
check() { # name, 0 to pass, [detail]
  if [ "$2" -eq 0 ]; then
    echo "  ok   $1"; pass=$((pass + 1))
  else
    echo "  FAIL $1 ${3:-}"; fail=$((fail + 1))
  fi
}
has()   { case "$1" in *"$2"*) echo 0 ;; *) echo 1 ;; esac; }
lacks() { case "$1" in *"$2"*) echo 1 ;; *) echo 0 ;; esac; }
is()    { [ "$1" = "$2" ] && echo 0 || echo 1; }

# gh is never reachable here: a stub that always fails keeps anything that
# reaches for it off the network.
mkdir -p "$T/bin"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/gh"
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"

# Identity and branch name come from the test, never from the developer's global
# config. Since git 2.38 a file:// submodule needs protocol.file.allow, and it
# has to reach the git calls inside gu too, so it goes in the environment rather
# than in one repo's config.
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=t@t
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always

gu() { WORK="$WORK" GU_COLOR=never bash "$U" "$@" 2>&1; }

# commit_file REPO FILE CONTENT MSG
commit_file() {
  printf '%s\n' "$3" > "$1/$2"
  git -C "$1" add "$2"
  git -C "$1" commit -qm "$4"
}

# build_set NAME CHAIN: three bare origins and the history above. CHAIN=1 makes
# the second top commit bump sub (which bumps nested); CHAIN=0 leaves both
# gitlinks alone and only touches top's README.
# Sets N1 N2 S1 S2 C1 for the caller to copy under its own names.
build_set() {
  local s="$1" chain="$2" o w r
  o="$T/origin/$s"; w="$T/build/$s"
  mkdir -p "$o" "$w"
  # -b main matters: these bare origins only ever receive a `main` branch, and a
  # bare repo's HEAD is set from init.defaultBranch at creation. Left to the
  # developer's config that is `main` on this author's machine but `master` on a
  # stock runner, where HEAD then dangles and `git submodule add` / `clone
  # --recursive` fail with "You are on a branch yet to be born". Same spelling as
  # tests/test-gu-br.sh.
  for r in nested sub top; do git init -q --bare -b main "$o/$r.git"; done

  git clone -q "file://$o/nested.git" "$w/nested"
  git -C "$w/nested" checkout -q -b main
  commit_file "$w/nested" f n1 n1
  git -C "$w/nested" push -q -u origin main
  commit_file "$w/nested" f n2 n2
  git -C "$w/nested" push -q origin main
  N1=$(git -C "$w/nested" rev-parse 'HEAD^')
  N2=$(git -C "$w/nested" rev-parse HEAD)

  git clone -q "file://$o/sub.git" "$w/sub"
  git -C "$w/sub" checkout -q -b main
  printf 'sub\n' > "$w/sub/README.md"
  git -C "$w/sub" add README.md
  git -C "$w/sub" submodule add -q "file://$o/nested.git" nested
  git -C "$w/sub/nested" checkout -q --detach "$N1"
  git -C "$w/sub" add nested .gitmodules
  git -C "$w/sub" commit -qm s1
  git -C "$w/sub" push -q -u origin main
  S1=$(git -C "$w/sub" rev-parse HEAD)
  S2=""
  if [ "$chain" = 1 ]; then
    git -C "$w/sub/nested" checkout -q --detach "$N2"
    git -C "$w/sub" add nested
    git -C "$w/sub" commit -qm s2
    git -C "$w/sub" push -q origin main
    S2=$(git -C "$w/sub" rev-parse HEAD)
  fi

  git clone -q "file://$o/top.git" "$w/top"
  git -C "$w/top" checkout -q -b main
  printf 'top\n' > "$w/top/README.md"
  git -C "$w/top" add README.md
  git -C "$w/top" submodule add -q "file://$o/sub.git" sub
  git -C "$w/top/sub" checkout -q --detach "$S1"
  git -C "$w/top" add sub .gitmodules
  git -C "$w/top" commit -qm c1
  git -C "$w/top" push -q -u origin main
  C1=$(git -C "$w/top" rev-parse HEAD)
  if [ "$chain" = 1 ]; then
    git -C "$w/top/sub" checkout -q --detach "$S2"
    git -C "$w/top" add sub
    git -C "$w/top" commit -qm c2
  else
    commit_file "$w/top" README.md "top again" c2
  fi
  git -C "$w/top" push -q origin main
}

# fresh SET AT NAME -> a clone one commit behind origin/main, submodules at the
# commits AT records. `reset --hard` here is fixture setup in a throwaway dir;
# it is never something the gu commands do (CONVENTIONS.md "Safety").
fresh() {
  local s="$1" at="$2" d
  d="$WORK/$3"
  rm -rf "$d"
  # The clone's stderr is KEPT, not discarded. A fixture that cannot build is
  # the one failure mode where every check below says nothing useful, so the
  # message git prints here is the whole diagnosis -- and it used to go to
  # /dev/null, which is why "the three-deep clone has its submodules: FAIL"
  # stood alone for as long as it did. The probe check prints this file.
  : > "$T/fixture.err"
  git clone -q --recursive "file://$T/origin/$s/top.git" "$d" >/dev/null 2>>"$T/fixture.err"
  git -C "$d" reset -q --hard "$at" 2>>"$T/fixture.err"
  git -C "$d" submodule update -q --init --recursive 2>>"$T/fixture.err"
  printf '%s' "$d"
}

echo "fixtures"
build_set chain 1
CHAIN_C1=$C1 CHAIN_S1=$S1 CHAIN_S2=$S2 CHAIN_N1=$N1 CHAIN_N2=$N2
build_set flat 0
FLAT_C1=$C1 FLAT_S1=$S1 FLAT_N1=$N1 FLAT_N2=$N2

C=$(fresh chain "$CHAIN_C1" probe)
# The detail is the fixture's own stderr plus the git version, not a guess. The
# hint that used to sit here named git 2.31 and GIT_CONFIG_COUNT, and when this
# check did fail -- on a stock runner, where the bare origins' HEAD dangled --
# it was wrong on both counts and sent the next person looking at git versions
# while the real message, "unable to checkout submodule", was being discarded
# in fresh() above. Whatever goes wrong with the fixture, this prints it.
check "the three-deep clone has its submodules" \
  "$([ -e "$C/sub/.git" ] && [ -e "$C/sub/nested/.git" ] && echo 0 || echo 1)" \
  "(git $(git --version | awk '{print $3}'): $(tr '\n' ' ' < "$T/fixture.err"))"
check "it starts one commit behind" "$(is "$(git -C "$C" rev-list --count 'HEAD..@{u}')" 1)"
if [ "$fail" -ne 0 ]; then
  echo; echo "passed: $pass   failed: $fail"; exit 1
fi

echo "depth 0 is the default: the superproject only"
C=$(fresh chain "$CHAIN_C1" top-depth-0)
out=$(gu update --ff "$C")
check "the superproject updated"   "$(has "$out" "updated: ")" "$out"
check "sub is left where it was"   "$(is "$(git -C "$C/sub" rev-parse HEAD)" "$CHAIN_S1")" "$out"
check "nothing claims to be updated" "$(lacks "$out" "submodules updated:")" "$out"
check "the drift is named"         "$(has "$out" "submodules skipped: sub")" "$out"
check "the line says the depth"    "$(has "$out" "(depth 0;")" "$out"

echo "an explicit 0 is the same as no flag"
C=$(fresh chain "$CHAIN_C1" top-depth-0-explicit)
out=$(gu update --ff "$C" --recursive 0)
check "sub is still left alone"    "$(is "$(git -C "$C/sub" rev-parse HEAD)" "$CHAIN_S1")" "$out"
check "the drift is named"         "$(has "$out" "submodules skipped: sub")" "$out"

echo "depth 1 is the repo's own submodules, and stops there"
C=$(fresh chain "$CHAIN_C1" top-depth-1)
out=$(gu update --ff "$C" --recursive 1)
check "sub is at its new commit"   "$(is "$(git -C "$C/sub" rev-parse HEAD)" "$CHAIN_S2")" "$out"
check "sub is the only one named"  "$(has "$out" "submodules updated: sub")" "$out"
check "nested is left where it was" "$(is "$(git -C "$C/sub/nested" rev-parse HEAD)" "$CHAIN_N1")" "$out"
check "nested is named as skipped" "$(has "$out" "submodules skipped: sub/nested")" "$out"
check "the line says the depth"    "$(has "$out" "(depth 1;")" "$out"

echo "depth -1 reaches the submodule under the one that moved"
C=$(fresh chain "$CHAIN_C1" top-depth-all)
out=$(gu update --ff "$C" --recursive -1)
check "both submodules are named"  "$(has "$out" "submodules updated: sub sub/nested")" "$out"
check "sub is at its new commit"   "$(is "$(git -C "$C/sub" rev-parse HEAD)" "$CHAIN_S2")" "$out"
check "nested followed its parent" "$(is "$(git -C "$C/sub/nested" rev-parse HEAD)" "$CHAIN_N2")" "$out"
check "nothing is left skipped"    "$(lacks "$out" "submodules skipped:")" "$out"

echo "depth 2 covers this fixture exactly, and is not -1"
C=$(fresh chain "$CHAIN_C1" top-depth-2)
out=$(gu update --ff "$C" --recursive 2)
check "both submodules are named"  "$(has "$out" "submodules updated: sub sub/nested")" "$out"
check "nested followed its parent" "$(is "$(git -C "$C/sub/nested" rev-parse HEAD)" "$CHAIN_N2")" "$out"
check "nothing is left skipped"    "$(lacks "$out" "submodules skipped:")" "$out"

echo "nested drift under a parent that did not move (the pathspec case)"
C=$(fresh flat "$FLAT_C1" top-nested-only)
git -C "$C/sub/nested" checkout -q --detach "$FLAT_N2"
out=$(gu update --ff "$C" --recursive -1)
check "nested is put back"         "$(is "$(git -C "$C/sub/nested" rev-parse HEAD)" "$FLAT_N1")" "$out"
check "nested is named"            "$(has "$out" "submodules updated: sub/nested")" "$out"
check "sub itself is untouched"    "$(is "$(git -C "$C/sub" rev-parse HEAD)" "$FLAT_S1")" "$out"

C=$(fresh flat "$FLAT_C1" top-nested-only-shallow)
git -C "$C/sub/nested" checkout -q --detach "$FLAT_N2"
out=$(gu update --ff "$C" --recursive 1)
check "depth 1: nothing claims to be updated" "$(lacks "$out" "submodules updated:")" "$out"
check "depth 1: it is named as skipped"       "$(has "$out" "submodules skipped: sub/nested")" "$out"
check "depth 1: nested stays put"             "$(is "$(git -C "$C/sub/nested" rev-parse HEAD)" "$FLAT_N2")" "$out"

echo "a dirty nested submodule is left alone, at depth"
C=$(fresh chain "$CHAIN_C1" top-dirty-nested)
printf 'mine\n' > "$C/sub/nested/f"
out=$(gu update --ff "$C" --recursive -1)
rc=$?
check "the parent still updated"   "$(is "$(git -C "$C/sub" rev-parse HEAD)" "$CHAIN_S2")" "$out"
check "nested needs a decision"    "$(has "$out" "SUBMODULE_NEEDS_DECISION: sub/nested")" "$out"
check "it is not also called skipped" "$(lacks "$out" "submodules skipped:")" "$out"
check "the local edit survived"    "$(is "$(cat "$C/sub/nested/f")" mine)" "$out"
check "the exit code stays 0"      "$(is "$rc" 0)" "$out"

echo "every spelling carries the same number"
# Only the submodule lines: the `updated:` line carries the clone's own path.
subs() { grep -E '^(submodules|SUBMODULE)'; }
C=$(fresh chain "$CHAIN_C1" top-spell-long); a=$(gu update --ff "$C" --recursive -1 | subs)
C=$(fresh chain "$CHAIN_C1" top-spell-short); b=$(gu update --ff "$C" -r -1 | subs)
C=$(fresh chain "$CHAIN_C1" top-spell-long-eq); c=$(gu update --ff "$C" --recursive=-1 | subs)
C=$(fresh chain "$CHAIN_C1" top-spell-short-eq); d=$(gu update --ff "$C" -r=-1 | subs)
C=$(fresh chain "$CHAIN_C1" top-spell-depth); e=$(gu update --ff "$C" --depth=-1 | subs)
check "-r -1 matches --recursive -1"  "$(is "$b" "$a")" "[-r] $b [--recursive] $a"
check "--recursive=-1 matches"        "$(is "$c" "$a")" "$c"
check "-r=-1 matches"                 "$(is "$d" "$a")" "$d"
check "--depth=-1 matches"            "$(is "$e" "$a")" "$e"

echo "a depth that is not a level count is refused"
C=$(fresh chain "$CHAIN_C1" top-bad-depth)
out=$(gu update --ff "$C" --recursive)
check "a bare --recursive dies"     "$(has "$out" "needs a depth")" "$out"
out=$(gu update --ff "$C" -r)
check "a bare -r dies"              "$(has "$out" "needs a depth")" "$out"
out=$(gu update --ff "$C" --recursive abc)
check "a word is refused"           "$(has "$out" "not 'abc'")" "$out"
out=$(gu update --ff "$C" --depth=-2)
check "-2 is refused"               "$(has "$out" "not '-2'")" "$out"
check "the refusals changed nothing" "$(is "$(git -C "$C" rev-list --count 'HEAD..@{u}')" 1)" "$out"

echo "nothing drifted, nothing reported"
C=$(fresh flat "$FLAT_C1" top-quiet)
out=$(gu update --ff "$C" --recursive -1)
check "the superproject updated"   "$(has "$out" "updated: ")" "$out"
check "no submodule line at all"   "$(lacks "$out" "submodules")" "$out"

echo "the flag is documented where it is discoverable"
out=$(gu help)
check "gu help lists the depth"    "$(has "$out" "[--recursive|-r <depth>]")" "$out"
check "gu help drops --no-submodules" "$(lacks "$out" "--no-submodules")" "$out"
out=$(gu update --ff "$C" --bogus)
check "an unknown option still dies" "$(has "$out" "unknown option --bogus")" "$out"
sk="$REPO/claude/skills/gu-update/SKILL.md"
check "the skill takes --recursive" "$(has "$(sed -n '2,/^---$/p' "$sk")" "--recursive")"
check "the skill reads SUBMODULE_FAILED" "$(has "$(cat "$sk")" "SUBMODULE_FAILED")"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
