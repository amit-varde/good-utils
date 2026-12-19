#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: env/tests/test-blocklist-worktree.sh
# Description: one blocklist per repo, reachable from every worktree of it.
# -----------------------------------------------------------------------------
# .blocklist.local is git-ignored by necessity - a public repo cannot carry the
# list of names it must not mention - so it does not travel into a linked
# worktree. blocklist_file() therefore falls back to the list in the same
# repo's main working tree, because the working rules say to do all work in a
# worktree: without the fallback the blocklist category was silently skipped in
# the normal case, not an edge case.
#
# What these checks pin down:
#   - DIR's own list still wins when DIR has one.
#   - A linked worktree with no list of its own uses the main checkout's.
#   - The fallback reaches the SAME repo only. It is NOT the $BU fallback that
#     lib/scan-patterns.bash warns against, which could point anywhere.
#   - A skipped category is announced whether or not the run found anything.
#
# Usage: tests/test-blocklist-worktree.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

pass=0
fail=0
check() {
    if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
    else echo "  FAIL $1"; [ -n "${3:-}" ] && echo "       $3"; fail=$((fail + 1)); fi
}
contains() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/blocklist-worktree-test.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT

# A term that no other category can claim, so a finding can only be the
# blocklist. Not a name, not an address, not a path.
TERM=zzmarkerterm

# -----------------------------------------------------------------------------
# Unit checks against the library, with no repo of this project involved.
# -----------------------------------------------------------------------------
# shellcheck source=../lib/scan-patterns.bash
source "$REPO/lib/scan-patterns.bash"

check "sourcing scan-patterns.bash brings main_checkout_path with it" \
    'command -v main_checkout_path >/dev/null'
check "scan-patterns.bash sources the module instead of copying the logic" \
    "grep -q 'main-checkout.bash' '$REPO/lib/scan-patterns.bash'"
check "scan-patterns.bash does not keep its own copy of the git call" \
    "! grep -q 'worktree list' '$REPO/lib/scan-patterns.bash'"

# commit.gpgsign is true in this machine's global config, and signing a commit
# in a throwaway repo depends on an agent that is not always reachable - it
# failed mid-run once while building this test. A test must not ask the user's
# key for anything, so every repo here is explicitly unsigned.
init_repo() {  # init_repo DIR
    git -C "$(dirname "$1")" init -q "$(basename "$1")"
    git -C "$1" config user.email "$(printf '%s@%s' test invalid.example)"
    git -C "$1" config user.name test
    git -C "$1" config commit.gpgsign false
    git -C "$1" config tag.gpgsign false
}

seed_repo() {  # seed_repo DIR
    init_repo "$1"
    printf 'seed\n' > "$1/seed"
    git -C "$1" add seed
    git -C "$1" commit -q -m seed
}

seed_repo "$T/repo"
printf '.blocklist.local\n' > "$T/repo/.gitignore"
git -C "$T/repo" add .gitignore
git -C "$T/repo" commit -q -m ignore
git -C "$T/repo" worktree add -q "$T/wt" -b side

check "no list anywhere means no blocklist, and no error" \
    '[ -z "$(blocklist_file "$T/repo")" ] && [ -z "$(blocklist_file "$T/wt")" ]'
check "a directory that is not a repo is quiet too" \
    '[ -z "$(blocklist_file "$T")" ]'
check "an empty DIR is quiet" '[ -z "$(blocklist_file "")" ]'

printf '# a comment\n\n%s\n' "$TERM" > "$T/repo/.blocklist.local"

check "the main checkout finds its own list" \
    '[ "$(blocklist_file "$T/repo")" = "$T/repo/.blocklist.local" ]'
# Compared by inode, not by string: git prints the canonical path, and on
# macOS $TMPDIR is a symlink (/var/... -> /private/var/...), so the two
# spellings of the same file are not equal as text.
check "a linked worktree falls back to the main checkout's list" \
    '[ "$(blocklist_file "$T/wt")" -ef "$T/repo/.blocklist.local" ]' \
    "got: $(blocklist_file "$T/wt")"
check "the fallback strips comments and blank lines" \
    '[ "$(blocklist_pattern "$T/wt")" = "$TERM" ]'

# DIR's own list must win, or editing a worktree's list would do nothing.
printf 'ownterm\n' > "$T/wt/.blocklist.local"
check "a worktree's own list wins over the main checkout's" \
    '[ "$(blocklist_file "$T/wt")" = "$T/wt/.blocklist.local" ]'
check "and its terms are the ones used" \
    '[ "$(blocklist_pattern "$T/wt")" = ownterm ]'
rm "$T/wt/.blocklist.local"

# CRLF endings must not become part of a term; the last line may have no LF.
printf '# c\r\n\r\none\r\ntwo\r' > "$T/wt/.blocklist.local"
check "CRLF line endings are dropped from the terms" \
    '[ "$(blocklist_pattern "$T/wt")" = "one|two" ]'
rm "$T/wt/.blocklist.local"

# A list that cannot be applied is a failure the caller can see, never "no terms".
printf '%s\n(zzbadterm\n' "$TERM" > "$T/wt/.blocklist.local"
bad_out="$(blocklist_pattern "$T/wt" 2>/dev/null)"; bad_rc=$?
bad_err="$(blocklist_pattern "$T/wt" 2>&1 >/dev/null)"
check "a term that is not a valid regex returns 2 and no pattern" \
    '[ "$bad_rc" -eq 2 ] && [ -z "$bad_out" ]'
check "the message names the line and no term" \
    'contains "$bad_err" "on line(s): 2" && ! contains "$bad_err" "zzbadterm" && ! contains "$bad_err" "$TERM"'
rm "$T/wt/.blocklist.local"

# The hazard lib/scan-patterns.bash warns about: a list belonging to a
# DIFFERENT checkout must never be reached. git resolves the main working tree
# from DIR, so a second repo cannot borrow the first one's list.
seed_repo "$T/other"
check "a different repo does not borrow this one's list" \
    '[ -z "$(blocklist_file "$T/other")" ]'

# -----------------------------------------------------------------------------
# End to end: bin/env-scan inside a linked worktree, with the list only in the
# main checkout. This is the regression that matters - every unit check above
# can pass while the scanner still skips the category.
# -----------------------------------------------------------------------------
SRC="$T/env-main"
mkdir -p "$SRC"
git -C "$REPO" ls-files -co --exclude-standard -z \
    | ( cd "$REPO" && xargs -0 tar -cf - ) | ( cd "$SRC" && tar -xf - )
init_repo "$SRC"
git -C "$SRC" add -A
git -C "$SRC" commit -q -m import
git -C "$SRC" worktree add -q "$T/env-wt" -b side

# Fail loudly here rather than letting every end-to-end check below report
# "No such file or directory" and read like four separate bugs.
if [ ! -x "$T/env-wt/bin/env-scan" ]; then
    echo "  FAIL could not build a worktree of this repo to scan"
    echo "       $T/env-wt/bin/env-scan is missing; the checks below cannot run"
    echo
    echo "$((fail + 1)) failed, $pass passed"
    exit 1
fi

printf '%s\n' "$TERM" > "$SRC/.blocklist.local"
printf 'a line mentioning %s here\n' "$TERM" > "$T/env-wt/probe.txt"

out_wt="$(cd "$T/env-wt" && env BU="$PWD" bash bin/env-scan 2>&1)"
check "a term from the main checkout's list is flagged inside a worktree" \
    'contains "$out_wt" "[blocklist] probe.txt"' "$out_wt"
check "and the run does not claim the category was skipped" \
    '! contains "$out_wt" "no .blocklist.local"' "$out_wt"

# The same worktree, with the list removed from the main checkout: the term
# must stop being flagged AND the skip must be stated, on the findings path.
rm "$SRC/.blocklist.local"
printf 'someone@an-employer.example\n' >> "$T/env-wt/probe.txt"  # env-scan:ignore - .example is an IANA-reserved TLD and cannot be a real address
out_none="$(cd "$T/env-wt" && env BU="$PWD" bash bin/env-scan 2>&1)"
check "with no list anywhere the term is not flagged" \
    '! contains "$out_none" "[blocklist] probe.txt"' "$out_none"
check "a run WITH findings still says the blocklist was skipped" \
    'contains "$out_none" "no .blocklist.local so no blocklist check"' "$out_none"

rm "$T/env-wt/probe.txt"
out_clean="$(cd "$T/env-wt" && env BU="$PWD" bash bin/env-scan 2>&1)"
check "a clean run says it too" \
    'contains "$out_clean" "no .blocklist.local so no blocklist check"' "$out_clean"

if [ "$fail" -eq 0 ]; then echo; echo "$pass checks passed"; exit 0; fi
echo; echo "$fail failed, $pass passed"
exit 1
