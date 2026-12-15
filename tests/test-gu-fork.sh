#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-gu-fork.sh
# Description: gu fork against throwaway repos (an original, its fork, a clone). No network.
# -----------------------------------------------------------------------------
# Builds a temporary $WORK where "orig.git" plays the original on GitHub, "fork.git"
# its fork, and work/demo the user's clone of the fork. Runs wire, status, the
# repo's own follow-ups (.gu/fork.yaml), pull (clean, merge and conflict), land,
# send and take. gh is never called (--no-gh,
# or commands that do not need it). Nothing outside the temporary directory is touched.
#
# Usage: tests/test-gu-fork.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
U="$REPO/plugins/gu/bin/gu"
# TMPDIR ends with a slash on macOS, which would put "//" inside every path
# built from it, and the paths gu prints are normalised.
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/gu-fork-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
WORK="$T/work"
DEMO="$WORK/demo"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global init.defaultBranch main
git config --global advice.detachedHead false

pass=0
fail=0
check() { # name, 0 to pass, [detail]
  if [ "$2" -eq 0 ]; then echo "  ok   $1"; pass=$((pass + 1)); else echo "  FAIL $1 ${3:-}"; fail=$((fail + 1)); fi
}
has() { case "$1" in *"$2"*) echo 0 ;; *) echo 1 ;; esac; }
gu() { # stdout in OUT, stderr in $T/err, status in RC
  RC=0
  OUT=$(cd "$DEMO" && WORK="$WORK" GU_COLOR=never bash "$U" "$@" 2>"$T/err") || RC=$?
}
commit() { # dir file text message
  printf '%s\n' "$3" > "$1/$2" && git -C "$1" add "$2" && git -C "$1" commit -q -m "$4"
}

# The original, with a checkout to make upstream commits from
git init -q "$T/orig-src"
commit "$T/orig-src" a.txt one "Initial"
commit "$T/orig-src" b.txt one "Add b"
git clone -q --bare "$T/orig-src" "$T/orig.git"
git -C "$T/orig-src" remote add origin "$T/orig.git"
git clone -q --bare "$T/orig.git" "$T/fork.git"
mkdir -p "$WORK"
git clone -q "$T/fork.git" "$DEMO"

echo "1. wire: adds upstream with pushing disabled"
gu fork wire --url "$T/orig.git"
check "exit 0" "$RC" "($RC: $OUT $(cat "$T/err"))"
check "upstream remote added" "$([ "$(git -C "$DEMO" remote get-url upstream)" = "$T/orig.git" ] && echo 0 || echo 1)"
check "push to upstream disabled" "$(has "$(git -C "$DEMO" remote get-url --push upstream)" no_push)"
gu fork wire --url "$T/orig.git"
check "re-run is a no-op" "$([ "$RC" -eq 0 ] && [ "$(has "$OUT" added)" = 1 ] && echo 0 || echo 1)" "($OUT)"
git -C "$DEMO" fetch -q upstream
git -C "$DEMO" remote set-head upstream -a >/dev/null 2>&1
git -C "$DEMO" remote set-head origin -a >/dev/null 2>&1

echo "2. status: up to date"
gu fork status --no-gh
check "exit 0" "$RC" "($(cat "$T/err"))"
check "role fork" "$(has "$OUT" "role: fork")"
check "behind/ahead 0/0" "$(has "$OUT" "behind/ahead=0/0")"
gu fork pull
check "pull says up to date" "$(has "$OUT" UP_TO_DATE)" "($OUT)"

echo "3. clean pull: the original moves, the fork has nothing of its own -> fast-forward branch"
commit "$T/orig-src" c.txt one "Add c upstream"; git -C "$T/orig-src" push -q origin main
gu fork status --no-gh
check "1 incoming" "$(has "$OUT" "incoming: 1 commit")" "($OUT)"
gu fork pull --name sync/one
check "exit 0" "$RC" "($OUT $(cat "$T/err"))"
check "fast-forward" "$(has "$OUT" fast-forward)" "($OUT)"
WT="$DEMO/.claude/worktrees/sync/one"
check "worktree has the upstream commit" "$([ -f "$WT/c.txt" ] && echo 0 || echo 1)"
check "same SHA as upstream" "$([ "$(git -C "$WT" rev-parse HEAD)" = "$(git -C "$DEMO" rev-parse upstream/main)" ] && echo 0 || echo 1)"

echo "4. land: fast-forwards origin/main and keeps upstream's SHA"
gu fork land sync/one
check "exit 0" "$RC" "($OUT $(cat "$T/err"))"
check "origin main = upstream main" "$([ "$(git -C "$T/fork.git" rev-parse main)" = "$(git -C "$T/orig.git" rev-parse main)" ] && echo 0 || echo 1)"
git -C "$DEMO" pull -q --ff-only

echo "5. both sides move, no overlap -> merge commit"
commit "$T/orig-src" d.txt one "Add d upstream"; git -C "$T/orig-src" push -q origin main
commit "$DEMO" mine.txt mine "Add my file"; git -C "$DEMO" push -q origin main
gu fork status --no-gh
check "1 incoming, 1 outgoing" "$([ "$(has "$OUT" "incoming: 1")" = 0 ] && [ "$(has "$OUT" "outgoing: 1")" = 0 ] && echo 0 || echo 1)" "($OUT)"
check "outgoing lists my commit" "$(has "$OUT" "Add my file")"
gu fork pull --name sync/two
check "merge commit" "$(has "$OUT" "merge commit")" "($OUT)"
gu fork land sync/two
check "lands" "$RC" "($OUT)"
check "upstream commit reachable unchanged in the fork" "$(git -C "$T/fork.git" merge-base --is-ancestor "$(git -C "$T/orig.git" rev-parse main)" main && echo 0 || echo 1)"
git -C "$DEMO" pull -q --ff-only

echo "6. overlap -> CONFLICT reported with the file"
commit "$T/orig-src" a.txt upstream-edit "Edit a upstream"; git -C "$T/orig-src" push -q origin main
commit "$DEMO" a.txt fork-edit "Edit a in fork"; git -C "$DEMO" push -q origin main
gu fork status --no-gh
check "overlap lists a.txt" "$(has "$OUT" "  a.txt")" "($OUT)"
gu fork pull --name sync/three
check "exit non-zero" "$([ "$RC" -ne 0 ] && echo 0 || echo 1)"
check "CONFLICT a.txt" "$([ "$(has "$OUT" CONFLICT)" = 0 ] && [ "$(has "$OUT" "  a.txt")" = 0 ] && echo 0 || echo 1)" "($OUT)"
git -C "$DEMO/.claude/worktrees/sync/three" merge --abort

echo "6b. repo follow-ups: .gu/fork.yaml says which incoming files matter"
# State here: upstream has an unlanded edit to a.txt, so a.txt is the one incoming file.
gu fork status --no-gh
check "no .gu/fork.yaml: watch says none" "$(has "$OUT" "watch: none")" "($OUT)"
check "no env or wiring lines are printed" "$([ "$(has "$OUT" "env:")" = 1 ] && [ "$(has "$OUT" "wiring")" = 1 ] && echo 0 || echo 1)" "($OUT)"
mkdir -p "$DEMO/.gu"
cat > "$DEMO/.gu/fork.yaml" <<'YAML'
# what to tell me about when the original changes
watch:
  docs: '^a\.'
  unrelated: '^zzz/'
hint:
  docs: 'touch HINT-WAS-RUN'
YAML
gu fork status --no-gh
check "exit 0" "$RC" "($(cat "$T/err"))"
check "the matching watch counts its file" "$(has "$OUT" "watch.docs: 1 incoming file(s) match")" "($OUT)"
check "the matching file is listed" "$(has "$OUT" "  a.txt")"
check "the hint is printed" "$(has "$OUT" "hint.docs: touch HINT-WAS-RUN")" "($OUT)"
check "a watch with no match counts 0" "$(has "$OUT" "watch.unrelated: 0 incoming file(s) match")" "($OUT)"
check "a watch with no match prints no hint" "$([ "$(has "$OUT" "hint.unrelated")" = 1 ] && echo 0 || echo 1)"
check "a hint is text: gu never runs it" "$([ ! -e "$DEMO/HINT-WAS-RUN" ] && [ ! -e "$PWD/HINT-WAS-RUN" ] && echo 0 || echo 1)"
printf 'watch:\n  docs: "("\n' > "$DEMO/.gu/fork.yaml"
gu fork status --no-gh
check "a bad regex is reported, status still exits 0" "$([ "$RC" -eq 0 ] && [ "$(has "$OUT" "invalid regular expression")" = 0 ] && echo 0 || echo 1)" "($OUT)"
printf 'watch:\n  docs: "^a"\nextra:\n  x: y\n' > "$DEMO/.gu/fork.yaml"
gu fork status --no-gh
check "an unknown key invalidates the file, and the rest of status still prints" "$([ "$(has "$OUT" "unknown key extra.x")" = 0 ] && [ "$(has "$OUT" "incoming: 1 commit")" = 0 ] && echo 0 || echo 1)" "($OUT)"
check "nothing was checked when the file is invalid" "$([ "$(has "$OUT" "watch.docs")" = 1 ] && echo 0 || echo 1)" "($OUT)"
printf 'hint:\n  docs: "x"\n' > "$DEMO/.gu/fork.yaml"
gu fork status --no-gh
check "a hint with no watch is reported" "$(has "$OUT" "hint.docs has no watch.docs")" "($OUT)"
printf 'watch:\n  docs: "^a"\n  docs: "^b"\n' > "$DEMO/.gu/fork.yaml"
gu fork status --no-gh
check "a file outside the YAML subset names the offending line" "$([ "$(has "$OUT" "is invalid")" = 0 ] && [ "$(has "$OUT" "fork.yaml:")" = 0 ] && echo 0 || echo 1)" "($OUT)"
rm -rf "$DEMO/.gu"

echo "7. land refuses a branch that is not a fast-forward"
git -C "$DEMO" branch old-branch HEAD~1
gu fork land old-branch
check "REFUSED" "$(has "$OUT" REFUSED)" "($OUT)"

echo "8. send: cherry-picks a fork commit onto upstream/main"
sha=$(git -C "$DEMO" log --format=%h -1 --grep "Add my file")
gu fork send --name send/my-file "$sha"
check "exit 0" "$RC" "($OUT $(cat "$T/err"))"
WT="$DEMO/.claude/worktrees/send/my-file"
check "based on upstream/main" "$([ "$(git -C "$WT" rev-parse HEAD~1)" = "$(git -C "$DEMO" rev-parse upstream/main)" ] && echo 0 || echo 1)"
check "cherry-pick -x trailer" "$(has "$(git -C "$WT" log -1 --format=%B)" "cherry picked from")"
check "next names a PR on the original" "$(has "$OUT" "gh pr create --repo ${T}/orig ")" "($OUT)"

echo "9. take: the original's owner picks a fork commit"
DEMO="$T/orig-src"
git -C "$DEMO" fetch -q "$T/fork.git" "+refs/heads/main:refs/remotes/forks/someone/main"
git -C "$DEMO" fetch -q origin
sha=$(git -C "$DEMO" log --format=%h -1 --grep "Add my file" forks/someone/main)
gu fork status --no-gh
check "status says original" "$(has "$OUT" "role: original")" "($OUT)"
gu fork take --name take/my-file "$sha"
check "exit 0" "$RC" "($OUT $(cat "$T/err"))"
check "author kept" "$(has "$OUT" "authors: t")" "($OUT)"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ] || exit 1
