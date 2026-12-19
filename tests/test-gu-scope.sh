#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: env/tests/test-gu-scope.sh
# Description: the gu-* scope and option convention, against a throwaway $WORK.
#              No network, no gh.
# -----------------------------------------------------------------------------
# One rule, checked three ways per command: no repo argument = the repo you are
# in, names = those repos, --all-repos = every repo under $WORK. Then: --all
# keeps its own per-command meaning (it is NOT the scope flag), every verb has a
# --flag spelling that reaches the same code as the positional one, and the
# skills and their -all twins exist and agree with the aliases.
#
# Usage: tests/test-gu-scope.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The scripts under test resolve the repo from $BU, which env.sh exports into
# every configured shell. Without this, running the tests from your own shell
# would silently test a DIFFERENT checkout.
export BU="$REPO"

U="$REPO/plugins/gu/bin/gu"
SK="$REPO/plugins/gu/skills"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/gu-scope-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$T" ] && [ -d "$T" ] || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
WORK="$T/work"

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

# gh is never reachable here: a stub that always fails keeps the PR columns empty
# instead of hitting the network, the way --no-gh does.
mkdir -p "$T/bin"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/gh"
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"

# Three repos under $WORK, each with one commit, so ws has something to print.
mkdir -p "$WORK"
for n in alpha beta gamma; do
  git init -q "$WORK/$n"
  git -C "$WORK/$n" config user.email t@t
  git -C "$WORK/$n" config user.name Test
  echo "$n" > "$WORK/$n/README.md"
  git -C "$WORK/$n" add README.md
  git -C "$WORK/$n" commit -qm "add $n"
done
# A directory under $WORK that is not a repo: it must never be counted.
mkdir -p "$WORK/not-a-repo"

gu() { WORK="$WORK" GU_COLOR=never bash "$U" "$@" 2>&1; }
# Count the repo rows of a ws table: the header and indented submodule rows don't count.
rows() { printf '%s\n' "$1" | awk 'NR>1 && $0 !~ /^  / && NF' | wc -l | tr -d ' '; }

echo "scope: no repo argument is the repo you are in"
out=$(cd "$WORK/beta" && gu ws)
check "ws names only that repo" "$(is "$(rows "$out")" 1)" "$out"
check "ws names beta"           "$(has "$out" "beta|")" "$out"
check "ws leaves alpha out"     "$(lacks "$out" "alpha|")" "$out"
out=$(cd "$WORK/beta" && gu locks)
check "locks is scoped too"     "$(is "$(rows "$out")" 1)" "$out"

echo "scope: names are those repos"
out=$(cd "$WORK/beta" && gu ws alpha gamma)
check "ws takes two names"      "$(is "$(rows "$out")" 2)" "$out"
check "  alpha in"              "$(has "$out" "alpha|")" "$out"
check "  gamma in"              "$(has "$out" "gamma|")" "$out"
check "  beta out"              "$(lacks "$out" "beta|")" "$out"
out=$(cd "$T" && gu ws alpha)
check "a name works from outside any repo" "$(has "$out" "alpha|")" "$out"

echo "scope: --all-repos is every repo under \$WORK"
out=$(cd "$WORK/beta" && gu ws --all-repos)
check "ws --all-repos finds all three" "$(is "$(rows "$out")" 3)" "$out"
check "  not-a-repo is not one"        "$(lacks "$out" "not-a-repo")" "$out"
out=$(cd "$T" && gu ws --all-repos)
check "--all-repos works from outside any repo" "$(is "$(rows "$out")" 3)" "$out"
out=$(gu ws --all-repos alpha)
check "--all-repos with a name is refused" "$(has "$out" "drop the names")" "$out"
out=$(cd "$T" && gu ws)
check "outside a repo with no name: it says what to pass" "$(has "$out" "--all-repos")" "$out"

echo "scope: a repo outside \$WORK is still a repo"
# No gu command needs $WORK: it only widens scope. A repo elsewhere must be
# reachable as the repo you are in and by path, and must NOT join a sweep.
git init -q "$T/outside"
git -C "$T/outside" config user.email t@t
git -C "$T/outside" config user.name Test
echo outside > "$T/outside/README.md"
git -C "$T/outside" add README.md
git -C "$T/outside" commit -qm "add outside"
out=$(cd "$T/outside" && gu ws)
check "ws reaches it as the current repo" "$(has "$out" "outside|")" "$out"
check "  and names only it"               "$(is "$(rows "$out")" 1)" "$out"
out=$(cd "$WORK/beta" && gu ws "$T/outside")
check "ws reaches it by path"             "$(has "$out" "outside|")" "$out"
out=$(cd "$T/outside" && gu locks)
check "locks reaches it too"              "$(has "$out" "unlocked")" "$out"
out=$(cd "$T/outside" && gu worktree --list --rows)
check "worktree --list reaches it too"    "$(has "$out" "outside|")" "$out"
out=$(cd "$T/outside" && gu ws --all-repos)
check "a sweep stays under \$WORK"        "$(is "$(rows "$out")" 3)" "$out"
check "  and leaves it out"               "$(lacks "$out" "outside|")" "$out"

echo "labels: one repo reads the same in every table (lib.sh repo_label)"
# Under $WORK the label is the bare name resolve_repo takes back; elsewhere the
# path stays, shortened to ~/... instead of leaking an absolute home path.
out=$(cd "$WORK/beta" && gu locks alpha)
check "a \$WORK repo is its bare name"    "$(has "$out" "alpha|unlocked")" "$out"
check "  not an absolute path"            "$(lacks "$out" "$WORK/alpha|")" "$out"
out=$(cd "$WORK/beta" && gu locks "$T/outside")
check "a repo elsewhere keeps its path"   "$(has "$out" "$T/outside|unlocked")" "$out"
# The throwaway home is /home/user, the placeholder spelling bin/env-scan allows:
# any other leaf would read as a real home path and fail the repo's own PII scan.
FAKE_HOME="$T/home/user"
mkdir -p "$FAKE_HOME"
git init -q "$FAKE_HOME/r"
git -C "$FAKE_HOME/r" config user.email t@t
git -C "$FAKE_HOME/r" config user.name Test
out=$(cd "$WORK/beta" && HOME="$FAKE_HOME" gu locks "$FAKE_HOME/r")
check "a repo under \$HOME shortens to ~" "$(has "$out" "~/r|unlocked")" "$out"

echo "--all is not the scope flag"
out=$(cd "$WORK/beta" && gu ws --all)
check "ws --all stays one repo (it is about submodules)" "$(is "$(rows "$out")" 1)" "$out"
out=$(cd "$WORK/beta" && gu ws --all-repos --all)
check "both together: every repo, submodules shown"      "$(is "$(rows "$out")" 3)" "$out"

echo "verbs: the --flag and the positional spelling are the same command"
# Rows carry a relative commit age ("3 seconds ago"), which can tick over between
# two runs, so compare the output with that one field neutralized.
norm() { printf '%s\n' "$1" | sed -E 's/[0-9]+ (second|minute|hour|day|week|month|year)s? ago/AGE/g'; }
for v in list; do
  a=$(cd "$WORK/beta" && gu br --$v --no-gh)
  b=$(cd "$WORK/beta" && gu br $v --no-gh)
  check "br --$v == br $v" "$(is "$(norm "$a")" "$(norm "$b")")" "$a / $b"
done
a=$(cd "$WORK/beta" && gu worktree --list --rows)
b=$(cd "$WORK/beta" && gu worktree list --rows)
check "worktree --list == worktree list" "$(is "$(norm "$a")" "$(norm "$b")")" "$a / $b"
a=$(cd "$WORK/beta" && gu lock --status)
b=$(cd "$WORK/beta" && gu locks)
check "lock --status == locks"            "$(is "$(norm "$a")" "$(norm "$b")")" "$a / $b"
out=$(cd "$WORK/beta" && gu worktree --list --remove)
check "two verbs at once is refused"      "$(has "$out" "pick one verb")" "$out"
out=$(cd "$WORK/beta" && gu worktree)
check "no verb for worktree says the flags" "$(has "$out" "--list")" "$out"
# A verb word in a value position stays a value: only argv[0] is read positionally.
out=$(cd "$WORK/beta" && gu br --create list --from HEAD)
check "a branch named like a verb is still the branch" "$(has "$out" "list")" "$out"
check "  and it was created" "$(is "$(git -C "$WORK/beta" rev-parse --verify -q refs/heads/list >/dev/null && echo 0 || echo 1)" 0)"

echo "verbs: gu prs keeps --repo for owner/name, so its third mode is --here"
out=$(gu help)
check "help documents --here"       "$(has "$out" "--here")" "$out"
check "help documents the scope"    "$(has "$out" "--all-repos = every repo")" "$out"
check "help documents verb flags"   "$(has "$out" "gu br --switch main")" "$out"
check "help documents -f"          "$(has "$out" "--force-defaults")" "$out"

echo "every multi-repo command accepts --all-repos"
for c in "ws" "locks" "lock --status" "unlock --status" "worktree --list --rows" "worktree --cleanup -n" "worktree --reset"; do
  out=$(cd "$WORK/beta" && gu $c --all-repos)
  check "gu $c --all-repos" "$(lacks "$out" "unknown option")" "$out"
done

echo "-f is accepted by every command, so no invocation errors on it"
# bin/gu strips it before the command's own flag loop, which is what makes this true for
# the read-only commands that have nothing to force. Three failure modes are checked per
# command, one per layer that would otherwise eat it: the flag loop (unknown option), the
# scope parser (which would read -f as a repo name), and the dispatcher (as a command).
for c in "ws" "locks" "lock --status" "unlock --status" "ctx --no-fetch --no-gh" \
         "br --list --no-gh" "readme" "worktree --list --rows" "worktree --cleanup -n" \
         "worktree --reset" "release" "branches --no-gh"; do
  out=$(cd "$WORK/beta" && gu $c -f 2>&1)
  check "gu $c -f"             "$(lacks "$out" "unknown option")" "$out"
  check "  not read as a repo" "$(lacks "$out" "no such repo")" "$out"
  check "  not read as a command" "$(lacks "$out" "unknown command")" "$out"
done
out=$(cd "$WORK/beta" && gu push --all-repos --message m 2>&1)
check "gu push refuses --all-repos"  "$(has "$out" "one repo at a time")" "$out"
check "  and names the skill"        "$(has "$out" "/gu-git-push-all")" "$out"
out=$(cd "$WORK/beta" && gu ws --force-defaults 2>&1)
check "--force-defaults is the long spelling" "$(is "$(rows "$out")" 1)" "$out"
out=$(cd "$WORK/beta" && gu -f ws 2>&1)
check "-f before the command works too"       "$(is "$(rows "$out")" 1)" "$out"

echo "skills: every -all twin exists, and only where a sweep means something"
for s in git-status git-update git-lock git-unlock git-br git-worktree git-push gh-pr-status gh-fork-sync; do
  check "/gu-$s-all exists" "$([ -f "$SK/gu-$s-all/SKILL.md" ] && echo 0 || echo 1)"
done
# The skill itself must exist, or "no twin" would pass for a misspelled name.
for s in gh-merge gh-pr-create gh-pr-feedback gh-pr-review gh-actions gh-release gh-issues gh-repo gh-login git-dev git-pins; do
  check "/gu-$s exists and has no -all twin" "$([ -f "$SK/gu-$s/SKILL.md" ] && [ ! -e "$SK/gu-$s-all" ] && echo 0 || echo 1)"
done
for d in "$SK"/*/; do
  d="${d%/}"; n=$(basename "$d")
  [ -f "$d/SKILL.md" ] || continue
  fm=$(sed -n '2,/^---$/p' "$d/SKILL.md")
  check "$n: name matches its folder" "$(has "$fm" "name: $n")"
  check "$n: has an argument-hint"    "$(has "$fm" "argument-hint:")"
done

echo "CONVENTIONS.md states the rule the skills rely on"
conv=$(cat "$REPO/plugins/gu/libexec/CONVENTIONS.md")
check "it has a Scope section"   "$(has "$conv" '**Scope.**')"
check "it has an Options section" "$(has "$conv" '**Options.**')"
check "it names --all-repos"      "$(has "$conv" "--all-repos")"
check "it names -f"               "$(has "$conv" "--force-defaults")"
check "  with its hard stops"     "$(has "$conv" 'LOCKED')"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
