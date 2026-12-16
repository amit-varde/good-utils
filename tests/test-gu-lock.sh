#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-gu-lock.sh
# DESCRIPTION: gu lock really locks: a locked repo refuses a commit (even with
#   --no-verify), `gu lock --status` says so, and `gu unlock` puts back the
#   repo's own hooks and permissions. Also: a repo left by the broken lock,
#   whose state sat in <gitdir>/gu:lock where no hook looks, is recovered by
#   `gu lock` and `gu unlock`. No network, no gh.
# USAGE:       tests/test-gu-lock.sh
# EXIT:        0 every check passed, 1 at least one failed
# STATE:       creates one temp directory and removes it on exit
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GU="$REPO/plugins/gu/bin/gu"
T="$(mktemp -d "${TMPDIR:-/tmp}/gu-lock-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
# Git prints resolved paths, and on macOS the temp dir sits behind a symlink.
T="$(cd "$T" && pwd -P)" || exit 1
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0
check() { # NAME EXIT_CODE [DETAIL]
  if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "  ok   $1"
  else fail=$((fail + 1)); echo "  FAIL $1 ${3:+($3)}"; fi
}
is()    { [ "$1" = "$2" ]; echo $?; }
has()   { case "$1" in *"$2"*) echo 0 ;; *) echo 1 ;; esac; }
ok()    { "$@" >/dev/null 2>&1; echo $?; }
nok()   { if "$@" >/dev/null 2>&1; then echo 1; else echo 0; fi; }

# The caller's git settings (commit signing, a global core.hooksPath) must not
# reach the repos made here.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
umask 022

# "$BASH", so that `/bin/bash tests/test-gu-lock.sh` runs gu under bash 3.2 too.
gu()     { WORK="$T/work" GU_COLOR=never "$BASH" "$GU" "$@" 2>&1; }
g()      { git -C "$R" "$@"; }
hooks()  { g config --local --get core.hooksPath; }
commit() { g commit -q --allow-empty -m probe "$@"; }
head_()  { g rev-parse HEAD; }
group_() { ls -ld "$R/a" | cut -c5-10; }   # the group and other permission bits
status() { gu lock --status "$R"; }

new_repo() { # NAME [HOOKS_DIR]: sets R. With HOOKS_DIR the repo has its own pre-commit hook.
  R="$T/$1"
  git init -q "$R"
  g config user.name Test
  g config user.email t@t
  echo a >"$R/a"
  g add a
  g commit -qm add
  if [ -n "${2:-}" ]; then
    mkdir "$R/$2"
    printf '#!/bin/sh\necho ran >>"%s"\n' "$T/$1.hook-ran" >"$R/$2/pre-commit"
    chmod +x "$R/$2/pre-commit"
    g config core.hooksPath "$2"
  fi
}
hook_runs() { # -> 0 when a commit runs the repo's own pre-commit hook
  local mark="$T/$(basename "$R").hook-ran"
  rm -f "$mark"
  commit >/dev/null 2>&1
  [ -f "$mark" ]; echo $?
}
# The broken lock wrote exactly what a lock writes today, under gu:lock.
make_broken() { # [LEVEL]: turn $R into a repo the broken `gu lock` had locked
  gu lock "$R" --level "${1:-git}" --reason freeze >/dev/null
  mv "$R/.git/gu-lock" "$R/.git/gu:lock"
  if [ "${1:-git}" != files ]; then g config core.hooksPath "$R/.git/gu:lock/hooks"; fi
}
# The broken `gu unlock` restored permissions and removed the folder, but never
# touched core.hooksPath.
break_unlock() {
  gu unlock "$R" >/dev/null
  g config core.hooksPath "$R/.git/gu:lock/hooks"
}

echo "a locked repo refuses changes, says so, and unlocks to what it was"
new_repo plain .myhooks
before=$(head_)
out=$(gu lock "$R" --reason "release freeze"); check "gu lock succeeds" "$(has "$out" "locked (git)")" "$out"
check "  state is in gu-lock"            "$(ok test -f "$R/.git/gu-lock/state")"
check "  core.hooksPath points there"    "$(is "$(hooks)" "$R/.git/gu-lock/hooks")" "$(hooks)"
out=$(commit 2>&1); rc=$?
check "a commit is refused"              "$([ "$rc" != 0 ]; echo $?)" "$out"
check "  and names the reason"           "$(has "$out" "release freeze")" "$out"
check "--no-verify does not get past it" "$(nok commit --no-verify)"
check "a new branch is refused"          "$(nok g branch other)"
check "  HEAD did not move"              "$(is "$(head_)" "$before")"
out=$(status); check "gu lock --status reports it" "$(has "$out" "|LOCKED|git|")" "$out"
out=$(gu lock "$R"); check "locking again changes nothing" "$(has "$out" "already locked")" "$out"
git -C "$R" worktree add -q --detach "$T/plain-wt" >/dev/null 2>&1 \
  || git -C "$R" -c core.hooksPath=/dev/null worktree add -q --detach "$T/plain-wt" >/dev/null 2>&1
check "a linked worktree refuses a commit too" "$(nok git -C "$T/plain-wt" commit -q --allow-empty -m probe)"
out=$(gu unlock "$R"); check "gu unlock succeeds" "$(has "$out" "unlocked: ")" "$out"
check "  the lock folder is gone"        "$([ ! -e "$R/.git/gu-lock" ]; echo $?)"
check "  the previous hooksPath is back" "$(is "$(hooks)" .myhooks)" "$(hooks)"
check "  and the repo's own hook runs"   "$(hook_runs)"
check "  group and other access is back" "$(is "$(group_)" "r--r--")" "$(group_)"
out=$(status); check "status says unlocked" "$(has "$out" "|unlocked|")" "$out"

echo "level full, in a repo with no hooksPath of its own"
new_repo full
printf '#!/bin/sh\necho ran >>"%s"\n' "$T/full.hook-ran" >"$R/.git/hooks/pre-commit"
chmod +x "$R/.git/hooks/pre-commit"
gu lock "$R" --level full >/dev/null
check "tracked files are read-only"      "$([ ! -w "$R/a" ]; echo $?)"
check "a commit is refused"              "$(nok commit)"
gu unlock "$R" >/dev/null
check "unlock makes them writable"       "$([ -w "$R/a" ]; echo $?)"
check "  and leaves hooksPath unset"     "$(is "$(hooks)" "")" "$(hooks)"
check "  and the repo's own hook runs"   "$(hook_runs)"

echo "broken lock (gu:lock folder): status reports it, unlock removes it"
new_repo b1 .myhooks
make_broken full
check "setup: it blocks nothing"         "$(ok commit --no-verify)"
out=$(status); check "status reports PARTIAL" "$(has "$out" "|PARTIAL|-|-|broken lock")" "$out"
out=$(gu unlock "$R"); check "gu unlock cleans it up" "$(has "$out" "unlocked: ")" "$out"
check "  the gu:lock folder is gone"     "$([ ! -e "$R/.git/gu:lock" ]; echo $?)"
check "  the previous hooksPath is back" "$(is "$(hooks)" .myhooks)" "$(hooks)"
check "  files are writable again"       "$([ -w "$R/a" ]; echo $?)"
check "  group and other access is back" "$(is "$(group_)" "r--r--")" "$(group_)"

echo "broken lock: gu lock replaces it with a real one, at the same level and reason"
new_repo b2 .myhooks
make_broken full
out=$(gu lock "$R"); check "gu lock keeps level full" "$(has "$out" "locked (full)")" "$out"
check "  a commit is refused"            "$(nok commit --no-verify)"
check "  the gu:lock folder is gone"     "$([ ! -e "$R/.git/gu:lock" ]; echo $?)"
out=$(status); check "  status says LOCKED at level full" "$(has "$out" "|LOCKED|full|")" "$out"
check "  with the same reason"           "$(has "$out" "|freeze")" "$out"
gu unlock "$R" >/dev/null
check "  unlock restores the previous hooksPath" "$(is "$(hooks)" .myhooks)" "$(hooks)"
check "  and the permissions"            "$(is "$(group_)" "r--r--")" "$(group_)"
new_repo b3
make_broken full
out=$(gu lock "$R" --level git); check "--level still wins" "$(has "$out" "locked (git)")" "$out"
gu unlock "$R" >/dev/null

echo "broken lock at level files: only the folder and the permissions"
new_repo b4 .myhooks
make_broken files
gu unlock "$R" >/dev/null
check "files are writable again"         "$([ -w "$R/a" ]; echo $?)"
check "  hooksPath is left alone"        "$(is "$(hooks)" .myhooks)" "$(hooks)"
check "  the gu:lock folder is gone"     "$([ ! -e "$R/.git/gu:lock" ]; echo $?)"

echo "after the broken unlock: hooksPath points into a removed folder"
new_repo b5
printf '#!/bin/sh\necho ran >>"%s"\n' "$T/b5.hook-ran" >"$R/.git/hooks/pre-commit"
chmod +x "$R/.git/hooks/pre-commit"
make_broken
break_unlock
check "setup: the repo's hooks are off"  "$([ "$(hook_runs)" != 0 ]; echo $?)"
out=$(status); check "status reports PARTIAL" "$(has "$out" "|PARTIAL|")" "$out"
out=$(gu unlock "$R"); check "gu unlock unsets hooksPath" "$(is "$(hooks)" "")" "$out"
check "  and says the earlier value is lost" "$(has "$out" "was not kept")" "$out"
check "  the repo's hooks run again"     "$(hook_runs)"
make_broken
break_unlock
out=$(gu lock "$R"); check "gu lock works from that state" "$(has "$out" "locked (git)")" "$out"
check "  a commit is refused"            "$(nok commit --no-verify)"
gu unlock "$R" >/dev/null
check "  and unlock leaves hooksPath unset" "$(is "$(hooks)" "")" "$(hooks)"

echo "a broken lock laid over a real one (one made by the older tool)"
over_real() { # sets up $R: a real lock, then what the broken `gu lock` added on top of it
  new_repo "$1" .myhooks
  gu lock "$R" >/dev/null
  mkdir -p "$R/.git/gu:lock/hooks"
  cp "$R/.git/gu-lock/hooks/"* "$R/.git/gu:lock/hooks/"
  : >"$R/.git/gu:lock/modes-before"
  printf 'level=git\nreason=\ndate=x\nprev_hooks_set=1\nprev_hooks=%s\nphase=locked\n' \
    "$R/.git/gu-lock/hooks" >"$R/.git/gu:lock/state"
  g config core.hooksPath "$R/.git/gu:lock/hooks"
}
over_real o1
gu unlock "$R" >/dev/null
check "one unlock removes both"          "$([ ! -e "$R/.git/gu:lock" ] && [ ! -e "$R/.git/gu-lock" ]; echo $?)"
check "  the original hooksPath is back" "$(is "$(hooks)" .myhooks)" "$(hooks)"
over_real o2
out=$(gu lock "$R"); check "gu lock keeps the real one" "$(has "$out" "already locked")" "$out"
check "  and it blocks"                  "$(nok commit --no-verify)"
gu unlock "$R" >/dev/null
check "  unlock restores the original hooksPath" "$(is "$(hooks)" .myhooks)" "$(hooks)"
over_real o3
rm -rf "$R/.git/gu:lock"                 # the broken unlock ran: hooksPath dangles
gu lock "$R" >/dev/null
check "a dangling hooksPath is rewired to the real lock" "$(is "$(hooks)" "$R/.git/gu-lock/hooks")" "$(hooks)"
check "  so it blocks again"             "$(nok commit --no-verify)"
gu unlock "$R" >/dev/null

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
