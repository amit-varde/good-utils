#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-gu-br.sh
# Description: gu br against a throwaway repo and a local bare origin. No network.
# -----------------------------------------------------------------------------
# Builds a temporary $WORK with one repo and a bare origin beside it, then runs
# list, switch, create and delete. Every refusal is checked twice: that it says
# so, and that the repo did not change. Nothing outside the temp directory is
# touched, and gh is a fake that reads a fixture file.
#
# Usage: tests/test-gu-br.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
U="$REPO/plugins/gu/bin/gu"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/gu-br-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$T" ] && [ -d "$T" ] || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
unset GU_FORCE GU_STATUS GU_INTERACTIVE GU_COLOR GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
git config --global init.defaultBranch main
# A command that names no repo means "the one you are in": never let that be this checkout.
cd "$T" || exit 1
WORK="$T/work"
DEMO="$WORK/demo"
ORIGIN="$T/origin.git"

pass=0
fail=0
check() { # name, 0 to pass, [detail]
  if [ "$2" -eq 0 ]; then
    echo "  ok   $1"
    pass=$((pass + 1))
  else
    echo "  FAIL $1 ${3:-}"
    fail=$((fail + 1))
  fi
}
has() { case "$1" in *"$2"*) echo 0 ;; *) echo 1 ;; esac; }
lacks() { case "$1" in *"$2"*) echo 1 ;; *) echo 0 ;; esac; }
is() { [ "$1" = "$2" ] && echo 0 || echo 1; }

# gh is a fake: `gh api ...` reads one fixture, everything else reads the other.
# `gu br list` wants "<branch> #<n> <STATE>" lines and wt_gh_prs (used by delete)
# wants "<branch> <sha> <n> <STATE>", so the two never share a fixture.
mkdir -p "$T/bin"
{
  echo '#!/bin/sh'
  echo 'case "${1:-}" in'
  echo '  api) cat "$FAKE_GH_API" 2>/dev/null ;;'
  echo '  *) cat "$FAKE_GH_PRS" 2>/dev/null ;;'
  echo 'esac'
} > "$T/bin/gh"
chmod +x "$T/bin/gh"
: > "$T/gh.prs"
: > "$T/gh.api"

gu() { # gu "$@"; stdout in OUT, stderr in $T/err, status in RC
  RC=0
  OUT=$(PATH="$T/bin:$PATH" FAKE_GH_PRS="$T/gh.prs" FAKE_GH_API="$T/gh.api" \
        WORK="$WORK" bash "$U" "$@" 2>"$T/err") || RC=$?
}
absent() { # echo 0 if the local branch does not exist
  if git -C "$DEMO" show-ref --verify --quiet "refs/heads/$1"; then echo 1; else echo 0; fi
}
on() { git -C "$DEMO" branch --show-current; }
# macOS /var is a symlink of /private/var. Git records the physical path.
physical() {
  local p="$1" tail=""
  while [ ! -e "$p" ] && [ "$p" != / ]; do
    tail="/${p##*/}$tail"
    p=$(dirname "$p")
  done
  if [ -e "$p" ]; then p=$(cd "$p" && pwd -P); fi
  printf '%s%s\n' "$p" "$tail"
}

# ---- a repo with a real origin, so pushes and remote deletes need no network ----
git init -q --bare -b main "$ORIGIN"
mkdir -p "$DEMO"
git -C "$DEMO" init -q -b main
git -C "$DEMO" config user.email t@t
git -C "$DEMO" config user.name t
# A global commit.gpgsign would make every commit below depend on a working gpg agent.
git -C "$DEMO" config commit.gpgsign false
echo a > "$DEMO/f"
git -C "$DEMO" add f
git -C "$DEMO" commit -q -m a
git -C "$DEMO" remote add origin "$ORIGIN"
git -C "$DEMO" push -q -u origin main
git -C "$DEMO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
[ "$(git -C "$DEMO" rev-list --count HEAD)" = 1 ] || { echo "setup: expected one commit" >&2; exit 1; }

echo "1. gu help lists both names"
gu help
check "help lists br" "$(has "$OUT" "  br [--list|--switch|--create|--delete]")"
check "help lists branches" "$(has "$OUT" "  branches [repo]")"

echo "2. gu branches is the same command as gu br list"
gu br --no-gh demo
a=$OUT; ra=$RC
gu branches --no-gh demo
check "gu br and gu branches print the same rows" "$(is "$a" "$OUT")" "br=[$a] branches=[$OUT]"
check "both exit 0" "$([ "$ra" = 0 ] && [ "$RC" = 0 ] && echo 0 || echo 1)"
gu br list --no-gh demo
check "a bare gu br means gu br list" "$(is "$a" "$OUT")"

echo "3. the repo can be positional, --repo or --repo="
gu br list --no-gh --repo demo
check "--repo demo agrees" "$(is "$a" "$OUT")"
gu br list --no-gh --repo=demo
check "--repo=demo agrees" "$(is "$a" "$OUT")"
gu br list --no-gh "$DEMO"
check "a path agrees" "$(is "$a" "$OUT")"

echo "4. a GitHub slug is refused, not guessed at"
gu br list --repo owner/name
check "--repo owner/name dies" "$([ "$RC" = 1 ] && echo 0 || echo 1)"
check "and names gu pr" "$(has "$(cat "$T/err")" "gu pr|prs|ci|threads")"
gu br switch x -R owner/name
check "-R dies" "$([ "$RC" = 1 ] && echo 0 || echo 1)"
check "-R explains the difference" "$(has "$(cat "$T/err")" "-R is the GitHub --repo")"
gu br list --nope demo
check "an unknown option dies" "$([ "$RC" = 1 ] && echo 0 || echo 1)"

echo "5. list classifies the kinds"
# merged: its commit is in origin/main
git -C "$DEMO" checkout -q -b done main
echo b > "$DEMO/h"; git -C "$DEMO" add h; git -C "$DEMO" commit -q -m b
git -C "$DEMO" checkout -q main
git -C "$DEMO" merge -q --no-ff -m "merge done" done
git -C "$DEMO" push -q origin main
# unpushed: a commit on no remote
git -C "$DEMO" checkout -q -b wip main
echo c > "$DEMO/i"; git -C "$DEMO" add i; git -C "$DEMO" commit -q -m "wip one"
git -C "$DEMO" checkout -q main
# gone: tracked a remote branch that was then deleted. It needs a commit of its own,
# or it is an ancestor of the base and LOCAL_MERGED is the truer answer.
git -C "$DEMO" checkout -q -b gonebr main
echo g > "$DEMO/g"; git -C "$DEMO" add g; git -C "$DEMO" commit -q -m "gone work"
git -C "$DEMO" push -q -u origin gonebr
git -C "$DEMO" checkout -q main
git -C "$DEMO" push -q origin --delete gonebr
git -C "$DEMO" fetch -q --prune origin
# remote-only and ahead of the base
git -C "$DEMO" checkout -q -b onlyremote main
echo r > "$DEMO/r"; git -C "$DEMO" add r; git -C "$DEMO" commit -q -m r
git -C "$DEMO" push -q -u origin onlyremote
git -C "$DEMO" checkout -q main
git -C "$DEMO" branch -D -q onlyremote
gu br list --no-gh demo
check "LOCAL_MERGED" "$(has "$OUT" "LOCAL_MERGED|done|")"
check "LOCAL_UNPUSHED" "$(has "$OUT" "LOCAL_UNPUSHED|wip|")"
check "LOCAL_GONE" "$(has "$OUT" "LOCAL_GONE|gonebr|")"
check "REMOTE_UNMERGED" "$(has "$OUT" "REMOTE_UNMERGED|onlyremote|")"
check "the six columns are unchanged" "$(has "$OUT" "kind|branch|ahead/behind|last commit|author|pr")"
check "no where column by default" "$(lacks "$OUT" "|where")"
check "the base is not listed by default" "$(lacks "$OUT" "DEFAULT|main|")"

echo "6. LOCAL_SQUASHED needs GitHub"
git -C "$DEMO" checkout -q -b squashed main
echo d > "$DEMO/j"; git -C "$DEMO" add j; git -C "$DEMO" commit -q -m "squash me"
git -C "$DEMO" checkout -q main
printf 'squashed #7 MERGED\n' > "$T/gh.prs"
gu br list demo
check "LOCAL_SQUASHED with gh" "$(has "$OUT" "LOCAL_SQUASHED|squashed|")"
gu br list demo --no-gh
check "--no-gh cannot see it" "$(lacks "$OUT" "LOCAL_SQUASHED")"
check "--no-gh leaves the pr column empty" "$(has "$OUT" "LOCAL_UNPUSHED|wip|1/0")"
: > "$T/gh.prs"

echo "7. --all adds where and the branches the kinds skip"
git -C "$DEMO" checkout -q -b synced main
echo s > "$DEMO/s"; git -C "$DEMO" add s; git -C "$DEMO" commit -q -m "synced work"
git -C "$DEMO" push -q -u origin synced
git -C "$DEMO" checkout -q main
gu br list demo --no-gh
# Its remote branch is ahead of the base, so the remote half of the table lists it.
# What --all adds is the LOCAL_ view of the same branch.
check "a pushed branch shows as REMOTE_UNMERGED by default" "$(has "$OUT" "REMOTE_UNMERGED|synced|")"
check "and gets no LOCAL_ kind without --all" "$(lacks "$OUT" "LOCAL_SYNCED")"
gu br list demo --no-gh --all
check "the where column is there" "$(has "$OUT" "|pr|where")"
check "DEFAULT for the base" "$(has "$OUT" "DEFAULT|main|")"
check "where names the checkout for the base" "$(has "$OUT" "$(physical "$DEMO")")"
check "LOCAL_SYNCED for a branch in step with its upstream" "$(has "$OUT" "LOCAL_SYNCED|synced|")"
gu br switch synced demo
gu br list demo --no-gh --all
check "LOCAL_CURRENT for the branch checked out here" "$(has "$OUT" "LOCAL_CURRENT|synced|")"
gu br switch main demo
gu worktree add demo held
check "worktree add for the where check" "$RC" "$(cat "$T/err")"
gu br list demo --no-gh --all
check "where names the worktree holding a branch" "$(has "$OUT" "$(physical "$DEMO/.claude/worktrees/held")")"

echo "8. create"
gu br create feat demo
check "create feat" "$RC" "$(cat "$T/err")"
check "it says where it started" "$(has "$OUT" "created: feat (from origin/main")"
check "feat is checked out" "$(is "$(on)" feat)"
check "feat does not track origin/main" "$([ -z "$(git -C "$DEMO" config branch.feat.merge)" ] && echo 0 || echo 1)"
check "it says the branch is local only" "$(has "$OUT" "first push needs -u")"
check "feat is at origin/main" "$(is "$(git -C "$DEMO" rev-parse feat)" "$(git -C "$DEMO" rev-parse origin/main)")"
gu br switch main demo
gu br create feat demo
check "an existing name is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "and points at switch" "$(has "$OUT" "gu br switch feat")"
gu br create from-wip demo --from wip
check "--from wip" "$RC" "$(cat "$T/err")"
check "from-wip is at wip" "$(is "$(git -C "$DEMO" rev-parse from-wip)" "$(git -C "$DEMO" rev-parse wip)")"
gu br switch main demo
gu br create nosw demo --no-switch
check "--no-switch" "$RC" "$(cat "$T/err")"
check "nosw exists" "$([ "$(absent nosw)" = 1 ] && echo 0 || echo 1)"
check "HEAD did not move" "$(is "$(on)" main)"
check "it says HEAD is unchanged" "$(has "$OUT" "(unchanged)")"

echo "9. create refuses bad names and changes nothing"
for bad in 'foo..bar' '-x' 'a/' 'has space'; do
  gu br create "$bad" demo
  check "refuses '$bad'" "$([ "$RC" = 1 ] && echo 0 || echo 1)" "$(cat "$T/err")"
done
check "nothing was created" "$(is "$(git -C "$DEMO" for-each-ref --format='%(refname:short)' refs/heads | grep -c '\.\.\|^-\|/$\| ')" 0)"
gu br create main demo
check "the default branch is refused" "$([ "$RC" = 1 ] && echo 0 || echo 1)"
check "and says why" "$(has "$(cat "$T/err")" "default branch")"
gu br create claude/x demo
check "claude/* is refused" "$([ "$RC" = 1 ] && echo 0 || echo 1)"
check "claude/x was not created" "$(absent claude/x)"
check "and says whose namespace it is" "$(has "$(cat "$T/err")" "Claude Code desktop sessions")"
gu br create claude/x demo --claude --no-switch
check "--claude allows it" "$RC" "$(cat "$T/err")"
check "claude/x now exists" "$([ "$(absent claude/x)" = 1 ] && echo 0 || echo 1)"
git -C "$DEMO" branch -D -q claude/x

echo "10. switch"
gu br switch feat demo
check "switch to a local branch" "$RC" "$(cat "$T/err")"
check "HEAD moved" "$(is "$(on)" feat)"
check "it reports from and to" "$(has "$OUT" "from: main")"
gu br switch feat demo
check "already on it exits 0" "$([ "$RC" = 0 ] && echo 0 || echo 1)"
check "and says so without switching" "$(has "$OUT" "on: feat")"
gu br switch nope demo
check "an unknown branch is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "HEAD did not move" "$(is "$(on)" feat)"
check "and points at create" "$(has "$OUT" "gu br create nope")"
gu br switch onlyremote demo
check "a remote-only branch is created locally" "$RC" "$(cat "$T/err")"
check "it tracks origin" "$(is "$(git -C "$DEMO" config branch.onlyremote.merge)" refs/heads/onlyremote)"
check "and says it created it" "$(has "$OUT" "created: onlyremote (tracking origin/onlyremote)")"
gu br switch held demo
check "a branch a worktree holds is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "the path is named" "$(has "$OUT" "$(physical "$DEMO/.claude/worktrees/held")")"
check "HEAD did not move" "$(is "$(on)" onlyremote)"

echo "11. switch carries uncommitted changes, as git does"
git -C "$DEMO" checkout -q main
echo CHANGED > "$DEMO/f"
gu br switch feat demo
check "the switch happened" "$RC" "$(cat "$T/err")"
check "it says the change came along" "$(has "$OUT" "uncommitted file(s) carried over")"
check "the edit survived" "$(is "$(cat "$DEMO/f")" CHANGED)"
check "on feat now" "$(is "$(on)" feat)"
git -C "$DEMO" checkout -q -- f
# a file that differs on both branches is one git will not carry
git -C "$DEMO" checkout -q main
echo mainside > "$DEMO/conflict"; git -C "$DEMO" add conflict
git -C "$DEMO" commit -q -m "conflict on main"
git -C "$DEMO" checkout -q -b other main~1
echo otherside > "$DEMO/conflict"; git -C "$DEMO" add conflict
git -C "$DEMO" commit -q -m "conflict on other"
echo local-edit > "$DEMO/conflict"
gu br switch main demo
check "a carry git refuses is refused here too" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "git's own words are shown" "$(has "$OUT" "REFUSED: git would not switch")"
check "it offers push or a worktree" "$(has "$OUT" "/gu-git-push")"
check "HEAD did not move" "$(is "$(on)" other)"
check "the edit is still there" "$(is "$(cat "$DEMO/conflict")" local-edit)"
git -C "$DEMO" checkout -q -- conflict
git -C "$DEMO" checkout -q main
# "merged" means merged into origin/<default>, not into the local branch. Publish the
# commit this section just made, or every branch cut from main afterwards is one commit
# ahead of the base and is rightly kept.
git -C "$DEMO" push -q origin main

echo "12. switch and create refuse a locked repo and a half-done operation"
gd=$(git -C "$DEMO" rev-parse --absolute-git-dir)
mkdir -p "$gd/rebase-merge"
gu br switch feat demo
check "mid-rebase switch is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "and names the operation" "$(has "$OUT" "REBASE in progress")"
check "HEAD did not move" "$(is "$(on)" main)"
rmdir "$gd/rebase-merge"
gu lock demo --level git
check "lock demo" "$RC" "$(cat "$T/err")"
gu br switch feat demo
check "a locked switch is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "and points at /gu-git-unlock" "$(has "$OUT" "/gu-git-unlock")"
check "HEAD did not move" "$(is "$(on)" main)"
gu br create whilelocked demo
check "a locked create is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "the branch was not created" "$(absent whilelocked)"
gu br delete feat demo
check "a locked delete is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "the branch is still there" "$([ "$(absent feat)" = 1 ] && echo 0 || echo 1)"
gu unlock demo
check "unlock demo" "$RC" "$(cat "$T/err")"

echo "13. delete: what is provably merged goes, the rest is kept"
gu br delete done demo
check "a merged branch is deleted" "$([ "$RC" = 0 ] && echo 0 || echo 1)" "$OUT"
check "the row says so" "$(has "$OUT" "deleted|done|merged|local")"
check "it is gone" "$(absent done)"
git -C "$DEMO" branch attip main
gu br delete attip demo
check "a branch at the base tip is deleted, not kept" "$([ "$RC" = 0 ] && echo 0 || echo 1)" "$OUT"
check "it is gone" "$(absent attip)"
gu br delete wip demo
check "an unmerged branch exits 2" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "it is kept" "$([ "$(absent wip)" = 1 ] && echo 0 || echo 1)"
check "the row says kept" "$(has "$OUT" "kept|wip|unmerged|")"
check "its commits are listed" "$(has "$OUT" "wip one")"
check "and --force is named" "$(has "$OUT" "--force")"
gu br delete wip demo --force
check "--force deletes it" "$([ "$RC" = 0 ] && echo 0 || echo 1)" "$OUT"
check "the row admits it was forced" "$(has "$OUT" "(--force:")"
check "it is gone" "$(absent wip)"

echo "14. delete: a squash-merged branch is deleted without --force"
printf 'squashed %s 7 MERGED\n' "$(git -C "$DEMO" rev-parse squashed)" > "$T/gh.prs"
gu br delete squashed demo
check "squash-merged is deleted" "$([ "$RC" = 0 ] && echo 0 || echo 1)" "$OUT"
check "the PR is named" "$(has "$OUT" "merged(#7)")"
check "it is gone" "$(absent squashed)"
: > "$T/gh.prs"

echo "15. delete refuses what no flag should change"
gu br delete main demo
check "the default branch is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "the row says default" "$(has "$OUT" "REFUSED|main|default|")"
check "main is still there" "$([ "$(absent main)" = 1 ] && echo 0 || echo 1)"
git -C "$DEMO" checkout -q feat
gu br delete feat demo
check "the current branch is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "the row says current" "$(has "$OUT" "REFUSED|feat|current|")"
check "feat is still there" "$([ "$(absent feat)" = 1 ] && echo 0 || echo 1)"
git -C "$DEMO" checkout -q main
gu br delete held demo
check "a branch a worktree holds is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "the row says worktree" "$(has "$OUT" "REFUSED|held|worktree|")"
check "held is still there" "$([ "$(absent held)" = 1 ] && echo 0 || echo 1)"
gu br delete nosuchbranch demo
check "a branch that is not there is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "the row says missing" "$(has "$OUT" "REFUSED|nosuchbranch|missing|")"

echo "16. delete --remote"
git -C "$DEMO" checkout -q -b pushed main
git -C "$DEMO" push -q -u origin pushed
git -C "$DEMO" checkout -q main
gu br delete pushed demo --remote
check "--remote without --yes dies" "$([ "$RC" = 1 ] && echo 0 || echo 1)"
check "and says it needs --yes" "$(has "$(cat "$T/err")" "needs --yes")"
check "nothing was deleted" "$([ "$(absent pushed)" = 1 ] && echo 0 || echo 1)"
printf 'pushed %s 9 OPEN\n' "$(git -C "$DEMO" rev-parse pushed)" > "$T/gh.prs"
gu br delete pushed demo --remote --yes
check "an open PR blocks it" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "the row names the PR" "$(has "$OUT" "open-pr(#9)")"
check "the local branch survives" "$([ "$(absent pushed)" = 1 ] && echo 0 || echo 1)"
check "and so does the remote one" "$([ -n "$(git -C "$ORIGIN" for-each-ref refs/heads/pushed)" ] && echo 0 || echo 1)"
: > "$T/gh.prs"
echo 'true' > "$T/gh.api"
gu br delete pushed demo --remote --yes
check "a protected branch is refused" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "the row says protected" "$(has "$OUT" "REFUSED|pushed|protected|")"
check "the remote branch survives" "$([ -n "$(git -C "$ORIGIN" for-each-ref refs/heads/pushed)" ] && echo 0 || echo 1)"
echo 'false' > "$T/gh.api"
gu br delete pushed demo --remote --yes
check "--remote --yes deletes both" "$([ "$RC" = 0 ] && echo 0 || echo 1)" "$OUT"
check "the row says local+remote" "$(has "$OUT" "local+remote")"
check "the local branch is gone" "$(absent pushed)"
check "the remote branch is gone" "$([ -z "$(git -C "$ORIGIN" for-each-ref refs/heads/pushed)" ] && echo 0 || echo 1)"
check "origin still has main" "$([ -n "$(git -C "$ORIGIN" for-each-ref refs/heads/main)" ] && echo 0 || echo 1)"
: > "$T/gh.api"

echo "17. delete takes several branches, and a trailing repo"
git -C "$DEMO" branch m1 main
git -C "$DEMO" branch m2 main
gu br delete m1 m2 demo
check "both are deleted" "$([ "$RC" = 0 ] && echo 0 || echo 1)" "$OUT"
check "m1 is gone" "$(absent m1)"
check "m2 is gone" "$(absent m2)"
check "the summary counts them" "$(has "$OUT" "deleted: 2")"
git -C "$DEMO" branch m3 main
gu br delete m3 --repo demo
check "--repo works for delete too" "$([ "$RC" = 0 ] && echo 0 || echo 1)" "$OUT"
check "m3 is gone" "$(absent m3)"
# A branch named like the repo must still be read as a branch, not eaten as the repo.
git -C "$DEMO" branch demo main
gu br delete demo --repo demo
check "a branch named like the repo is deleted" "$([ "$RC" = 0 ] && echo 0 || echo 1)" "$OUT"
check "the branch demo is gone" "$(absent demo)"

echo "18. the output contract"
check "captured output has no escapes" "$(lacks "$a" "$(printf '\033')")"
RC=0; OUT=$(PATH="$T/bin:$PATH" FAKE_GH_PRS="$T/gh.prs" FAKE_GH_API="$T/gh.api" \
            GU_COLOR=always WORK="$WORK" bash "$U" br list demo --no-gh 2>"$T/err") || RC=$?
check "GU_COLOR=always colors the header" "$(has "$OUT" "$(printf '\033[1mkind')")"
plain=$(printf '%s\n' "$OUT" | sed "s/$(printf '\033')\[[0-9;]*m//g")
check "the table is aligned, without |" "$(lacks "$plain" "|")"
RC=0; OUT=$(PATH="$T/bin:$PATH" FAKE_GH_PRS="$T/gh.prs" FAKE_GH_API="$T/gh.api" \
            GU_STATUS=1 WORK="$WORK" bash "$U" br list demo --no-gh 2>&1) || RC=$?
check "GU_STATUS=1 adds git status for the repo" "$(has "$OUT" "== git status: demo ==")"
echo "19. delete --remote when origin refuses says what happened to each half"
git -C "$DEMO" branch stuck main
git -C "$DEMO" push -q origin stuck
tip=$(git -C "$DEMO" rev-parse stuck)
short=$(git -C "$DEMO" rev-parse --short stuck)
# A deletion is a push whose new object name is all zeros. Everything else is accepted.
{
  echo '#!/bin/sh'
  echo 'while read -r old new ref; do'
  echo '  case "$new" in'
  echo '    *[!0]*) ;;'
  echo '    *) echo "deletion refused by test hook" >&2; exit 1 ;;'
  echo '  esac'
  echo 'done'
} > "$ORIGIN/hooks/pre-receive"
chmod +x "$ORIGIN/hooks/pre-receive"
on_origin() { [ -n "$(git -C "$ORIGIN" for-each-ref "refs/heads/$1")" ] && echo 0 || echo 1; }
gu br --delete stuck demo --remote --yes
check "it exits 2" "$(is "$RC" 2)" "$OUT"
check "the row says the local branch was deleted, and where it was" "$(has "$OUT" "REFUSED|stuck|remote|local deleted (was $short)")"
check "and that the remote one was not" "$(has "$OUT" "remote NOT deleted")"
check "origin's reason is shown" "$(has "$OUT" "deletion refused by test hook")"
check "the local branch is gone, as reported" "$(absent stuck)"
check "the remote branch survives, as reported" "$(on_origin stuck)"
recover=$(printf '%s\n' "$OUT" | sed -n 's/^recover: //p')
check "the recover line has the full SHA" "$(has "$recover" "branch stuck $tip")"
eval "$recover"
check "running it brings the branch back" "$(is "$(git -C "$DEMO" rev-parse --verify --quiet refs/heads/stuck)" "$tip")"
git -C "$DEMO" branch -D -q stuck
gu br --delete stuck demo --remote --yes
check "a refused remote-only delete exits 2" "$(is "$RC" 2)" "$OUT"
check "the row says there was no local branch" "$(has "$OUT" "REFUSED|stuck|remote|no local branch, remote NOT deleted")"
check "and offers nothing to recover" "$(lacks "$OUT" "recover:")"
check "the remote branch is still there" "$(on_origin stuck)"
rm -f "$ORIGIN/hooks/pre-receive"
gu br --delete stuck demo --remote --yes
check "once origin allows it, the same command finishes the job" "$(is "$RC" 0)" "$OUT"
check "the remote branch is gone" "$([ "$(on_origin stuck)" = 1 ] && echo 0 || echo 1)"

# A second clone stands in for a colleague: its commits reach origin without DEMO
# ever seeing them until it fetches.
OTHER="$T/other"
git clone -q "$ORIGIN" "$OTHER"
git -C "$OTHER" config user.email o@o
git -C "$OTHER" config user.name o
git -C "$OTHER" config commit.gpgsign false
colleague() { # add one commit to branch $1 on origin, creating it from main if needed
  git -C "$OTHER" fetch -q --prune origin
  git -C "$OTHER" checkout -q -B "$1" "origin/$1" 2>/dev/null || git -C "$OTHER" checkout -q -B "$1" origin/main
  echo more >> "$OTHER/colleague-$1"
  git -C "$OTHER" add "colleague-$1"
  git -C "$OTHER" commit -q -m "colleague on $1"
  git -C "$OTHER" push -q origin "$1"
}
tip_of() { git -C "$ORIGIN" rev-parse --verify --quiet "refs/heads/$1"; }
shared() { # a branch at main, both here and on origin
  git -C "$DEMO" branch "$1" main
  git -C "$DEMO" push -q origin "$1"
}
recover_line() { printf '%s\n' "$OUT" | sed -n 's/^recover: //p'; }

echo "20. delete --remote keeps a branch that is ahead on origin"
shared ahead
colleague ahead
git -C "$DEMO" fetch -q origin
tip=$(tip_of ahead)
gu br --delete ahead demo --remote --yes
check "it exits 2" "$(is "$RC" 2)" "$OUT"
check "the row names origin's commit" "$(has "$OUT" "kept|ahead|remote-unmerged|origin/ahead is at $(git -C "$DEMO" rev-parse --short "$tip"), 1 commit(s) not in origin/main")"
check "the commit is listed" "$(has "$OUT" "colleague on ahead")"
check "--force is named" "$(has "$OUT" "--force to delete anyway")"
check "origin still has the commit" "$(is "$(tip_of ahead)" "$tip")"
check "the local branch is kept too" "$([ "$(absent ahead)" = 1 ] && echo 0 || echo 1)"
check "the summary counts it as kept" "$(has "$OUT" "kept: 1")"

shared unfetched
colleague unfetched
tip=$(tip_of unfetched)
check "setup: this clone has not seen the commit" "$(git -C "$DEMO" cat-file -e "$tip" 2>/dev/null && echo 1 || echo 0)"
gu br --delete unfetched demo --remote --yes
check "a commit never fetched is still protected" "$(is "$RC" 2)" "$OUT"
check "it says kept" "$(has "$OUT" "kept|unfetched|remote-unmerged|")"
check "origin still has it" "$(is "$(tip_of unfetched)" "$tip")"

echo "21. --force deletes it, and the recover line brings it back"
shared forced
colleague forced
tip=$(tip_of forced)
gu br --delete forced demo --remote --yes --force
check "--force deletes both" "$(is "$RC" 0)" "$OUT"
check "the row admits origin's commits were forced" "$(has "$OUT" "deleted|forced|merged|local+remote (--force: 1 commit(s) on origin not in origin/main)")"
check "the local branch is gone" "$(absent forced)"
check "the remote branch is gone" "$([ -z "$(tip_of forced)" ] && echo 0 || echo 1)"
recover=$(recover_line)
check "the recover line has the full SHA" "$(has "$recover" "$tip:refs/heads/forced")"
eval "$recover" >/dev/null 2>&1
check "running it restores the branch on origin" "$(is "$(tip_of forced)" "$tip")"

echo "22. a branch that exists only on origin needs the same proof"
colleague theirs
git -C "$DEMO" fetch -q origin
tip=$(tip_of theirs)
gu br --delete theirs demo --remote --yes
check "an unmerged one exits 2" "$(is "$RC" 2)" "$OUT"
check "it says kept" "$(has "$OUT" "kept|theirs|remote-unmerged|")"
check "origin still has it" "$(is "$(tip_of theirs)" "$tip")"
gu br --delete theirs demo --remote -f
check "-f deletes it" "$(is "$RC" 0)" "$OUT"
check "it is gone from origin" "$([ -z "$(tip_of theirs)" ] && echo 0 || echo 1)"
eval "$(recover_line)" >/dev/null 2>&1
check "the recover line restores it" "$(is "$(tip_of theirs)" "$tip")"

git -C "$DEMO" push -q origin main:refs/heads/landed
tip=$(tip_of landed)
gu br --delete landed demo --remote --yes
check "a merged one is deleted without --force" "$(is "$RC" 0)" "$OUT"
check "the row says remote-only" "$(has "$OUT" "deleted|landed|remote-only|origin only")"
check "a proven delete prints a recover line too" "$(has "$(recover_line)" "$tip:refs/heads/landed")"

colleague remotesquash
git -C "$DEMO" fetch -q origin
printf 'remotesquash %s 11 MERGED\n' "$(tip_of remotesquash)" > "$T/gh.prs"
gu br --delete remotesquash demo --remote --yes
check "a squash-merged one is deleted without --force" "$(is "$RC" 0)" "$OUT"
check "it is gone from origin" "$([ -z "$(tip_of remotesquash)" ] && echo 0 || echo 1)"

colleague movedon
printf 'movedon %s 12 MERGED\n' "$(tip_of movedon)" > "$T/gh.prs"
colleague movedon
git -C "$DEMO" fetch -q origin
tip=$(tip_of movedon)
gu br --delete movedon demo --remote --yes
check "commits pushed after the PR merged keep it" "$(is "$RC" 2)" "$OUT"
check "origin still has them" "$(is "$(tip_of movedon)" "$tip")"
: > "$T/gh.prs"

echo "23. when origin cannot be read, neither half is deleted"
shared offline
git -C "$DEMO" remote set-url origin "$T/nowhere.git"
gu br --delete offline demo --remote --yes
check "it exits 2" "$(is "$RC" 2)" "$OUT"
check "the row says why" "$(has "$OUT" "REFUSED|offline|remote|cannot read origin, nothing deleted")"
check "the local branch survives" "$([ "$(absent offline)" = 1 ] && echo 0 || echo 1)"
gu br --delete offline demo --remote -f
check "-f does not skip that" "$(is "$RC" 2)" "$OUT"
check "the local branch still survives" "$([ "$(absent offline)" = 1 ] && echo 0 || echo 1)"
git -C "$DEMO" remote set-url origin "$ORIGIN"

echo "24. a branch already gone from origin"
shared vanished
git -C "$ORIGIN" update-ref -d refs/heads/vanished
gu br --delete vanished demo --remote --yes
check "the local branch is deleted" "$(is "$RC" 0)" "$OUT"
check "the row says there was nothing on origin" "$(has "$OUT" "deleted|vanished|merged|local; nothing on origin")"
check "and offers nothing to recover" "$(lacks "$OUT" "recover:")"
git -C "$DEMO" push -q origin main:refs/heads/stale
git -C "$ORIGIN" update-ref -d refs/heads/stale
gu br --delete stale demo --remote --yes
check "a stale tracking ref alone is refused" "$(is "$RC" 2)" "$OUT"
check "and says how to clear it" "$(has "$OUT" "git fetch --prune")"

echo "25. a push that lands after the check is not deleted"
shared raced
colleague elsewhere
newtip=$(tip_of elsewhere)
# A git that moves origin's branch just after gu has read it.
REAL_GIT=$(command -v git)
mkdir -p "$T/racebin"
{
  echo '#!/bin/sh'
  echo 'case " $* " in'
  echo "  *' ls-remote '*)"
  echo "    '$REAL_GIT' \"\$@\"; rc=\$?"
  echo "    '$REAL_GIT' --git-dir='$ORIGIN' update-ref refs/heads/raced $newtip"
  echo '    exit $rc ;;'
  echo 'esac'
  echo "exec '$REAL_GIT' \"\$@\""
} > "$T/racebin/git"
chmod +x "$T/racebin/git"
PATH="$T/racebin:$PATH" gu br --delete raced demo --remote --yes
check "it exits 2" "$(is "$RC" 2)" "$OUT"
check "the row says the branch moved" "$(has "$OUT" "remote NOT deleted; origin refused: the branch moved after it was checked")"
check "origin keeps the new commit" "$(is "$(tip_of raced)" "$newtip")"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
