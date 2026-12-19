#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-gu-push.sh
# Description: gu push against a throwaway repo and a local bare origin. No
#              network, no gh.
# -----------------------------------------------------------------------------
# gu push commits and pushes, so every refusal is checked twice: that it says so,
# and that neither the repo nor the origin moved. Origin is a bare repo beside the
# work tree, so the pushes are real without touching the network, and a second
# clone ($PEER) is how "behind" and "diverged" are made. gh is a stub that always
# fails, so `protected` reads unknown and `pr` reads none - which is also why
# --to-default has to allow unknown.
#
# Usage: tests/test-gu-push.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Every repo here is created on the fly, submodule clones included, so the identity
# is exported once rather than configured per repo: `git submodule add` clones into
# <repo>/sub itself, and a CI runner with no global user.name made that commit die
# with "empty ident name". Same line as tests/test-gu-fork.sh.
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

U="$REPO/plugins/gu/bin/gu"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/gu-push-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$T" ] && [ -d "$T" ] || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
unset GU_FORCE GU_STATUS GU_INTERACTIVE GU_COLOR GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
git config --global init.defaultBranch main
# A command that names no repo means "the one you are in": never let that be this checkout.
cd "$T" || exit 1
WORK="$T/work"
DEMO="$WORK/demo"
ORIGIN="$T/origin.git"
PEER="$T/peer"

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

# gh always fails here: protected -> unknown, pr -> none, no network either way.
mkdir -p "$T/bin"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/gh"
chmod +x "$T/bin/gh"

gu() { # gu "$@"; stdout in OUT, stderr in $T/err, status in RC
  RC=0
  OUT=$(PATH="$T/bin:$PATH" WORK="$WORK" bash "$U" "$@" 2>"$T/err") || RC=$?
  OUT="$OUT
$(cat "$T/err")"
}
head_of()   { git -C "$DEMO" rev-parse HEAD; }
origin_of() { git -C "$ORIGIN" rev-parse "refs/heads/${1:-main}" 2>/dev/null || echo none; }
on()        { git -C "$DEMO" branch --show-current; }
absent()    { if git -C "$DEMO" show-ref --verify --quiet "refs/heads/$1"; then echo 1; else echo 0; fi; }

# ---- a repo with a real origin, so the pushes need no network ----
git init -q --bare -b main "$ORIGIN"
mkdir -p "$DEMO"
git -C "$DEMO" init -q -b main
printf 'a\n' > "$DEMO/f"
printf '# demo\n' > "$DEMO/README.md"
git -C "$DEMO" add f README.md
git -C "$DEMO" commit -q -m a
git -C "$DEMO" remote add origin "$ORIGIN"
git -C "$DEMO" push -q -u origin main
git -C "$DEMO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git clone -q "$ORIGIN" "$PEER"

echo "1. gu help lists push"
gu help
check "help lists push" "$(has "$OUT" "  push [repo]")"

echo "2. the default branch is refused, and nothing happens"
printf 'b\n' >> "$DEMO/f"
before=$(head_of); obefore=$(origin_of main)
gu push demo --message "change f" --no-gh
check "it refuses the default branch" "$(has "$OUT" "REFUSED: main is the default branch")" "$OUT"
check "  exit 2"                      "$(is "$RC" 2)" "$RC"
check "  it names the way out"        "$(has "$OUT" "--branch")" "$OUT"
check "  no commit was made"          "$(is "$(head_of)" "$before")"
check "  origin did not move"         "$(is "$(origin_of main)" "$obefore")"
check "  nothing was staged"          "$(is "$(git -C "$DEMO" diff --cached --name-only | wc -l | tr -d ' ')" 0)"

echo "3. no message is a refusal, not a guess - with -f too"
gu push demo --branch feat/x --no-gh -f
check "it refuses without --message" "$(has "$OUT" "to commit, and no --message")" "$OUT"
check "  exit 2"                     "$(is "$RC" 2)" "$RC"
check "  -f did not write one"       "$(has "$OUT" "never writes the message")" "$OUT"
check "  still on main"              "$(is "$(on)" main)"

echo "4. --dry-run plans and changes nothing"
gu push demo --branch feat/x --message m --no-gh --dry-run
check "it says it is a plan"      "$(has "$OUT" "push: plan")" "$OUT"
check "  exit 0"                  "$(is "$RC" 0)" "$RC"
check "  the target is the new branch" "$(has "$OUT" "target: feat/x (new, from main)")" "$OUT"
check "  f is in the plan"        "$(has "$OUT" "stage|f|")" "$OUT"
check "  the branch was not made" "$(is "$(absent feat/x)" 0)"
check "  nothing was staged"      "$(is "$(git -C "$DEMO" diff --cached --name-only | wc -l | tr -d ' ')" 0)"
check "  still on main"           "$(is "$(on)" main)"

echo "5. a real commit and push to a new branch"
gu push demo --branch feat/x --message "change f" --no-gh
check "it committed"            "$(has "$OUT" "commit: ")" "$OUT"
check "  exit 0"                "$(is "$RC" 0)" "$RC"
check "  it created the branch" "$(has "$OUT" "created: feat/x (from main)")" "$OUT"
check "  HEAD is feat/x"        "$(is "$(on)" feat/x)"
check "  origin has it"         "$(is "$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)" "$(head_of)")"
check "  it tracks origin"      "$(is "$(git -C "$DEMO" rev-parse --abbrev-ref '@{u}')" origin/feat/x)"
check "  main did not move"     "$(is "$(origin_of main)" "$obefore")"
check "  the tree is clean"     "$(is "$(git -C "$DEMO" status --porcelain | wc -l | tr -d ' ')" 0)"

echo "6. an untracked file is never committed unless it is named"
printf 'junk\n' > "$DEMO/build.out"
printf 'c\n' >> "$DEMO/f"
gu push demo --message "f again" --no-gh
check "it skipped the untracked file" "$(has "$OUT" "skip|build.out|untracked")" "$OUT"
check "  and committed f"             "$(is "$RC" 0)" "$OUT"
check "  build.out is not tracked"    "$(is "$(git -C "$DEMO" ls-files build.out | wc -l | tr -d ' ')" 0)"
gu push demo --path build.out --message "add build.out" --no-gh
check "--path commits it"             "$(is "$(git -C "$DEMO" ls-files build.out | wc -l | tr -d ' ')" 1)" "$OUT"

echo "7. a clean tree with nothing unpushed is refused"
gu push demo --message m --no-gh
check "it says there is nothing to do" "$(has "$OUT" "nothing to commit and nothing unpushed")" "$OUT"
check "  exit 2"                       "$(is "$RC" 2)" "$RC"

echo "8. a clean tree with an unpushed commit pushes it (the resume path)"
printf 'd\n' >> "$DEMO/f"
git -C "$DEMO" commit -q -am "by hand"
hand=$(head_of)
gu push demo --no-gh
check "it needed no message"   "$(is "$RC" 0)" "$OUT"
check "  it says commit: none" "$(has "$OUT" "commit: none")" "$OUT"
check "  origin has it"        "$(is "$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)" "$hand")"

echo "9. behind only: fast-forward, then push"
git -C "$PEER" fetch -q origin
git -C "$PEER" checkout -q -B feat/x origin/feat/x
printf 'peer\n' > "$PEER/p"
git -C "$PEER" add p
git -C "$PEER" commit -q -m "from the peer"
git -C "$PEER" push -q origin feat/x
printf 'e\n' >> "$DEMO/f"
gu push demo --message "mine on top" --no-gh
check "it fast-forwarded"  "$(has "$OUT" "sync: ff")" "$OUT"
check "  exit 0"           "$(is "$RC" 0)" "$OUT"
check "  the peer commit is here" "$(is "$([ -f "$DEMO/p" ] && echo 0 || echo 1)" 0)"
check "  origin has mine"  "$(is "$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)" "$(head_of)")"

echo "10. diverged: refused without --sync, rebased with -f"
git -C "$PEER" pull -q --ff-only
printf 'peer2\n' >> "$PEER/p"
git -C "$PEER" commit -q -am "peer again"
git -C "$PEER" push -q origin feat/x
peertip=$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)
printf 'f\n' >> "$DEMO/f"
git -C "$DEMO" commit -q -am "mine, diverging"
gu push demo --no-gh
check "diverged is refused"      "$(has "$OUT" "REFUSED: diverged")" "$OUT"
check "  exit 2"                 "$(is "$RC" 2)" "$RC"
check "  it names --sync"        "$(has "$OUT" "--sync rebase")" "$OUT"
check "  origin did not move"    "$(is "$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)" "$peertip")"
gu push demo --no-gh -f
check "-f rebases and pushes"    "$(has "$OUT" "sync: rebase")" "$OUT"
check "  exit 0"                 "$(is "$RC" 0)" "$OUT"
check "  origin is my HEAD"      "$(is "$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)" "$(head_of)")"
check "  the peer commit survived" "$(is "$(git -C "$DEMO" merge-base --is-ancestor "$peertip" HEAD 2>/dev/null && echo 0 || echo 1)" 0)"

echo "11. a locked repo is refused, with -f too"
gu lock demo
printf 'g\n' >> "$DEMO/f"
before=$(head_of)
gu push demo --message m --no-gh -f
check "it refuses a locked repo" "$(has "$OUT" "REFUSED: locked")" "$OUT"
check "  exit 2"                 "$(is "$RC" 2)" "$RC"
check "  no commit was made"     "$(is "$(head_of)" "$before")"
gu unlock demo
check "unlock worked"            "$(is "$RC" 0)" "$OUT"

echo "12. an operation in progress is refused, with -f too"
touch "$(git -C "$DEMO" rev-parse --absolute-git-dir)/CHERRY_PICK_HEAD"
gu push demo --message m --no-gh -f
check "it refuses mid-operation" "$(has "$OUT" "in progress")" "$OUT"
check "  exit 2"                 "$(is "$RC" 2)" "$RC"
check "  no commit was made"     "$(is "$(head_of)" "$before")"
rm -f "$(git -C "$DEMO" rev-parse --absolute-git-dir)/CHERRY_PICK_HEAD"

echo "13. a secret in the staged diff is refused, and -f does not pass it"
# The planted leak this check is about, so the repo's own scan must skip this line:
printf 'aws = AKIAIOSFODNN7EXAMPLE\n' > "$DEMO/leak.conf"   # env-scan:ignore
otip=$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)
before=$(head_of)
gu push demo --path leak.conf --message "add config" --no-gh -f
check "it refuses a secret"   "$(has "$OUT" "carries a secret")" "$OUT"
check "  exit 2"              "$(is "$RC" 2)" "$RC"
check "  no commit was made"  "$(is "$(head_of)" "$before")"
check "  origin did not move" "$(is "$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)" "$otip")"
git -C "$DEMO" reset -q
rm -f "$DEMO/leak.conf"

echo "14. the README rule gates a push to the default branch"
git -C "$DEMO" checkout -q -- f            # the leftover edit from 11 and 12
git -C "$DEMO" checkout -q main
mkdir -p "$DEMO/bin"
printf '#!/bin/sh\necho hi\n' > "$DEMO/bin/newtool"
chmod +x "$DEMO/bin/newtool"
before=$(head_of); obefore=$(origin_of main)
gu push demo --to-default --path bin/newtool --message "add newtool" --no-gh
check "it refuses an undocumented name" "$(has "$OUT" "the README rule")" "$OUT"
check "  exit 2"                        "$(is "$RC" 2)" "$RC"
check "  it shows the MISSING line"     "$(has "$OUT" "MISSING")" "$OUT"
check "  no commit was made"            "$(is "$(head_of)" "$before")"
check "  origin did not move"           "$(is "$(origin_of main)" "$obefore")"
printf '# demo\n\n- bin/newtool: says hi\n' > "$DEMO/README.md"
gu push demo --to-default --path bin/newtool --path README.md --message "add newtool" --no-gh
check "documented, it goes through"     "$(is "$RC" 0)" "$OUT"
check "  readme: clean"                 "$(has "$OUT" "readme: clean")" "$OUT"
check "  origin/main moved"             "$(is "$(origin_of main)" "$(head_of)")"

echo "15. a branch you rewrote yourself: refused, then --force-with-lease under -f"
git -C "$DEMO" checkout -q feat/x
git -C "$DEMO" commit -q --amend -m "amended, so the branch was rewritten"
amended=$(head_of)
otip=$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)
gu push demo --no-gh
check "a rewritten branch is refused"  "$(has "$OUT" "REFUSED: diverged")" "$OUT"
check "  exit 2"                       "$(is "$RC" 2)" "$RC"
check "  it offers --sync"             "$(has "$OUT" "--sync rebase")" "$OUT"
check "  origin did not move"          "$(is "$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)" "$otip")"
gu push demo --no-gh --sync none -f
check "--sync none -f forces with a lease" "$(has "$OUT" "force-with-lease")" "$OUT"
check "  and says what it dropped"     "$(has "$OUT" "dropping: 1 commit")" "$OUT"
check "  exit 0"                       "$(is "$RC" 0)" "$OUT"
check "  origin is the amended commit" "$(is "$(git -C "$ORIGIN" rev-parse refs/heads/feat/x)" "$amended")"
git -C "$DEMO" checkout -q main

echo "16. one repo at a time"
gu push demo --all-repos --message m
check "--all-repos is refused"   "$(has "$OUT" "one repo at a time")" "$OUT"
check "  it names /gu-git-push-all"     "$(has "$OUT" "/gu-git-push-all")" "$OUT"
check "  exit 1 (bad usage)"     "$(is "$RC" 1)" "$RC"

echo "17. a failed push leaves the commit, and a re-run pushes it"
printf 'h\n' >> "$DEMO/f"
git -C "$DEMO" remote set-url origin "$T/nope.git"
gu push demo --to-default --message "will not reach origin" --no-gh
check "the push failed"      "$(is "$(if [ "$RC" = 2 ] || [ "$RC" = 4 ]; then echo 0; else echo 1; fi)" 0)" "$RC: $OUT"
check "  but the commit is made" "$(is "$(git -C "$DEMO" log -1 --format=%s)" "will not reach origin")"
check "  the tree is clean"  "$(is "$(git -C "$DEMO" status --porcelain | wc -l | tr -d ' ')" 0)"
git -C "$DEMO" remote set-url origin "$ORIGIN"
gu push demo --no-gh
check "the re-run pushes it, with no message" "$(is "$RC" 0)" "$OUT"
check "  origin/main is my HEAD"              "$(is "$(origin_of main)" "$(head_of)")"

echo "18. a submodule with unpushed commits of its own stops the parent"
git init -q --bare -b main "$T/sub.git"
git clone -q "$T/sub.git" "$T/subwork"
printf 's\n' > "$T/subwork/s"
git -C "$T/subwork" add s
git -C "$T/subwork" commit -q -m s
git -C "$T/subwork" push -q -u origin main
git -C "$DEMO" -c protocol.file.allow=always submodule add -q "$T/sub.git" sub 2>/dev/null
printf 'more\n' >> "$DEMO/sub/s"
git -C "$DEMO/sub" commit -q -am "unpushed in the submodule"
git -C "$DEMO" add sub
before=$(head_of)
gu push demo --to-default --staged-only --message "bump the submodule" --no-gh -f
check "it refuses an unpushed submodule" "$(has "$OUT" "unpushed commit")" "$OUT"
check "  exit 2"                         "$(is "$RC" 2)" "$RC"
check "  it names the submodule first"   "$(has "$OUT" "gu push")" "$OUT"
check "  no commit was made"             "$(is "$(head_of)" "$before")"

echo "19. -n is --dry-run, and --message-file reads the message from a file"
git -C "$DEMO" reset -q
printf 'i\n' >> "$DEMO/f"
printf 'subject from a file\n\nand its body.\n' > "$T/msg.txt"
before=$(head_of)
gu push demo -n --message-file "$T/msg.txt" --to-default --no-gh
check "-n plans"                 "$(has "$OUT" "push: plan")" "$OUT"
check "  exit 0"                 "$(is "$RC" 0)" "$OUT"
check "  no commit was made"     "$(is "$(head_of)" "$before")"
check "  f is still uncommitted" "$(is "$(git -C "$DEMO" status --porcelain -- f | wc -l | tr -d ' ')" 1)"
gu push demo --message-file "$T/msg.txt" --to-default --no-gh
check "it commits and pushes"    "$(is "$RC" 0)" "$OUT"
check "  the subject is the file's first line" "$(is "$(git -C "$DEMO" log -1 --format=%s)" "subject from a file")"
check "  the body came too"      "$(is "$(git -C "$DEMO" log -1 --format=%b)" "and its body.")"
check "  origin/main moved"      "$(is "$(origin_of main)" "$(head_of)")"

echo "20. a worktree added from a clone pushes under its own name"
CLONE="$WORK/clone"
git clone -q "$ORIGIN" "$CLONE"
WT="$CLONE/.claude/worktrees/feat/wt"
wt_up() { git -C "$WT" rev-parse --abbrev-ref '@{u}' 2>/dev/null || echo none; }
wt_commit() { printf '%s\n' "$1" >> "$WT/f"; git -C "$WT" commit -q -am "$1"; }
gu worktree add clone feat/wt
check "the worktree is added"     "$(is "$RC" 0)" "$OUT"
check "  the branch has no upstream" "$(is "$(wt_up)" none)" "$(wt_up)"
obefore=$(origin_of main)
printf 'w\n' >> "$WT/f"
gu push "$WT" --message "from a worktree" --no-gh
check "gu push publishes it"      "$(is "$RC" 0)" "$OUT"
check "  as a first push"         "$(has "$OUT" "first push, -u")" "$OUT"
check "  origin has the branch"   "$(is "$(origin_of feat/wt)" "$(git -C "$WT" rev-parse HEAD)")"
check "  it tracks its own name"  "$(is "$(wt_up)" origin/feat/wt)" "$(wt_up)"
check "  main did not move"       "$(is "$(origin_of main)" "$obefore")"

echo "21. a branch that already tracks the default is not pushed onto it"
# What gu worktree add used to leave behind, under both values of push.default that matter.
for mode in simple upstream; do
  git -C "$ORIGIN" branch -q -D feat/wt
  git -C "$CLONE" fetch -q --prune origin
  git -C "$WT" branch -q --set-upstream-to=origin/main
  git -C "$WT" config push.default "$mode"
  wt_commit "with push.default=$mode"
  gu push "$WT" --no-gh
  check "$mode: it is pushed"          "$(is "$RC" 0)" "$OUT"
  check "  it says whose upstream"     "$(has "$OUT" "origin/main is a default branch")" "$OUT"
  check "  origin has the branch"      "$(is "$(origin_of feat/wt)" "$(git -C "$WT" rev-parse HEAD)")"
  check "  it now tracks its own name" "$(is "$(wt_up)" origin/feat/wt)" "$(wt_up)"
  check "  main did not move"          "$(is "$(origin_of main)" "$obefore")"
done

echo "22. -f never forces a first push"
# origin/feat/wt holds a commit this branch does not, and the upstream is main again:
# a bare --force-with-lease here would rewrite main under push.default=upstream.
git -C "$PEER" fetch -q origin
git -C "$PEER" checkout -q -B feat/wt origin/feat/wt
git -C "$PEER" commit -q --allow-empty -m "someone else"
git -C "$PEER" push -q origin feat/wt
theirs=$(origin_of feat/wt)
git -C "$WT" branch -q --set-upstream-to=origin/main
wt_commit "mine"
gu push "$WT" --no-gh -f
check "it is refused"             "$(has "$OUT" "origin already has a feat/wt")" "$OUT"
check "  exit 2"                  "$(is "$RC" 2)" "$RC"
check "  nothing was forced"      "$(lacks "$OUT" "force-with-lease (")" "$OUT"
check "  their commit survived"   "$(is "$(origin_of feat/wt)" "$theirs")"
check "  main did not move"       "$(is "$(origin_of main)" "$obefore")"

git -C "$WT" branch -q --set-upstream-to=origin/feat/wt
gu push "$WT" --no-gh --sync rebase
check "the way out it names works" "$(is "$RC" 0)" "$OUT"
check "  their commit is kept"     "$(is "$(git -C "$WT" merge-base --is-ancestor "$theirs" HEAD && echo 0 || echo 1)" 0)"

echo "23. another upstream of another name is left to git, with the way out"
git -C "$WT" config push.default simple
git -C "$PEER" push -q origin "$obefore:refs/heads/release/1"
git -C "$WT" fetch -q origin
git -C "$WT" reset -q --hard origin/release/1
git -C "$WT" branch -q --set-upstream-to=origin/release/1
wt_commit "on a release branch"
gu push "$WT" --no-gh
check "git's refusal stands"      "$(is "$RC" 2)" "$OUT"
check "  it names the way out"    "$(has "$OUT" "branch --unset-upstream")" "$OUT"
check "  release/1 did not move"  "$(is "$(origin_of release/1)" "$obefore")"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
