#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: env/tests/test-env-scan-commits.sh
# Description: bin/env-scan-commits enforces the identity allow list on the
#              commits a range ADDS, fails closed on an unreadable allow list,
#              and never prints the address it is keeping out.
# -----------------------------------------------------------------------------
# bin/env-scan reads file CONTENT and cannot see who authored a commit, which
# is how an employer's work email address reached this public repo's history
# through the author and committer fields. This gate closes that hole, so the
# checks below are the properties that make it worth having:
#
#   * an ALLOW list, so an identity nobody listed in advance fails
#   * both author AND committer, because a web-UI merge sets them differently
#   * the RANGE only, never all of history: a gate that went red over commits
#     that are already published would be switched off within a day
#   * fails CLOSED - a missing, unparseable or empty allow list stops the scan
#     instead of reading as "allow everything"
#   * the offending value is NEVER printed. CI logs on a public repo are
#     public, so a gate that echoed the address would publish the string it
#     exists to keep out. This one is a REGRESSION GUARD: the gate stays
#     useless the day someone adds the value to a message to be helpful.
#
# Runs against a throwaway copy of this checkout, so it tests the working tree
# and never depends on this repo's real history, which changes under it.
#
# Usage: tests/test-env-scan-commits.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/env-scan-commits-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_NOSYSTEM=1 HOME="$T/home"
mkdir -p "$HOME"

pass=0
fail=0
check() {
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else echo "  FAIL $1"; fail=$((fail + 1)); fi
}
contains() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

# The working tree as it is now, committed into a fresh repo, so the code under
# test is this checkout's. Ignored files (.blocklist.local included) are left
# out by --exclude-standard, so every blocklist below is one this test wrote.
SRC="$T/src"
mkdir -p "$SRC"
( cd "$REPO" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf - ) | tar -xf - -C "$SRC"
git -C "$SRC" init -q -b main

ALLOWED_NAME="Amit Varde"
ALLOWED_MAIL="40674136+amit-varde@users.noreply.github.com"
# A stand-in for an employer-issued address. Never added to identities.yaml,
# and asserted below never to appear in the gate's output.
BAD_MAIL="someone@an-employer.example"  # env-scan:ignore - .example is an IANA-reserved TLD and cannot be a real address

# A counter, so every commit below changes a file for real. An empty commit
# would make the gate look like it passed when it had nothing to look at.
churn=0
churn() { churn=$((churn + 1)); printf 'change %d\n' "$churn" >> "$SRC/.test-churn"; }

commit_as() { # commit_as NAME EMAIL SUBJECT
  local n="$1" e="$2" s="$3"
  churn
  git -C "$SRC" add -A
  GIT_AUTHOR_NAME="$n" GIT_AUTHOR_EMAIL="$e" \
  GIT_COMMITTER_NAME="$n" GIT_COMMITTER_EMAIL="$e" \
    git -C "$SRC" commit -q -m "$s"
}
scan() { env BU="$SRC" bash "$SRC/bin/env-scan-commits" "$@" 2>&1; }

commit_as "$ALLOWED_NAME" "$ALLOWED_MAIL" "baseline"
BASE="$(git -C "$SRC" rev-parse HEAD)"

echo "an allowed identity"
commit_as "$ALLOWED_NAME" "$ALLOWED_MAIL" "a clean commit"
out="$(scan --range "$BASE..HEAD")"; rc=$?
check "passes"                  '[ "$rc" -eq 0 ]'
check "says it is clean"        'contains "$out" "clean"'

echo "an identity that is not listed"
GOOD="$(git -C "$SRC" rev-parse HEAD)"
commit_as "Someone Else" "$BAD_MAIL" "a commit from an employer machine"
out="$(scan --range "$GOOD..HEAD")"; rc=$?
check "fails"                   '[ "$rc" -eq 1 ]'
check "names the author"        'contains "$out" "author is not in"'
check "names the committer"     'contains "$out" "committer is not in"'
check "NEVER prints the address" '! contains "$out" "$BAD_MAIL"'
check "NEVER prints the domain"  '! contains "$out" "an-employer.example"'

echo "author allowed, committer not"
GOOD="$(git -C "$SRC" rev-parse HEAD~1)"
churn
git -C "$SRC" add -A
GIT_AUTHOR_NAME="$ALLOWED_NAME" GIT_AUTHOR_EMAIL="$ALLOWED_MAIL" \
GIT_COMMITTER_NAME="Build Bot" GIT_COMMITTER_EMAIL="$BAD_MAIL" \
  git -C "$SRC" commit -q -m "committed by something else"
out="$(scan --range "HEAD~1..HEAD")"; rc=$?
check "fails on the committer alone" '[ "$rc" -eq 1 ]'
check "does not blame the author"    '! contains "$out" "author is not in"'

echo "history outside the range is not scanned"
# HEAD~1..HEAD covers only the last commit; the bad ones above are older.
commit_as "$ALLOWED_NAME" "$ALLOWED_MAIL" "a clean commit after bad ones"
out="$(scan --range "HEAD~1..HEAD")"; rc=$?
check "passes despite bad history" '[ "$rc" -eq 0 ]'

echo "a blocklist term in the message"
printf 'an-employer\n' > "$SRC/.blocklist.local"
GOOD="$(git -C "$SRC" rev-parse HEAD)"
commit_as "$ALLOWED_NAME" "$ALLOWED_MAIL" "work for an-employer, cleared"
out="$(scan --range "$GOOD..HEAD")"; rc=$?
check "fails"                      '[ "$rc" -eq 1 ]'
check "names the message"          'contains "$out" "message matches a blocklist term"'
check "NEVER prints the term"      '! contains "$out" "an-employer,"'

echo "a blocklist term in a trailer, not the subject"
GOOD="$(git -C "$SRC" rev-parse HEAD)"
churn
git -C "$SRC" add -A
GIT_AUTHOR_NAME="$ALLOWED_NAME" GIT_AUTHOR_EMAIL="$ALLOWED_MAIL" \
GIT_COMMITTER_NAME="$ALLOWED_NAME" GIT_COMMITTER_EMAIL="$ALLOWED_MAIL" \
  git -C "$SRC" commit -q -m "a clean subject" -m "Co-Authored-By: X <x@an-employer.example>"  # env-scan:ignore - .example is IANA-reserved; this trailer is the thing under test
out="$(scan --range "$GOOD..HEAD")"; rc=$?
check "fails on the body too"      '[ "$rc" -eq 1 ]'

echo "a blocklist term at the top of a long message"
# The message is far larger than a pipe buffer, with the term first. A check
# that stops reading at the first match, under pipefail, can report this clean.
GOOD="$(git -C "$SRC" rev-parse HEAD)"
churn
git -C "$SRC" add -A
{ printf 'work for an-employer\n\n'
  i=0; while [ "$i" -lt 5000 ]; do printf 'an ordinary line of a long commit message, number %d\n' "$i"; i=$((i + 1)); done
} > "$T/long-message"
GIT_AUTHOR_NAME="$ALLOWED_NAME" GIT_AUTHOR_EMAIL="$ALLOWED_MAIL" \
GIT_COMMITTER_NAME="$ALLOWED_NAME" GIT_COMMITTER_EMAIL="$ALLOWED_MAIL" \
  git -C "$SRC" commit -q -F "$T/long-message"
out="$(scan --range "$GOOD..HEAD")"; rc=$?
check "a long message is still caught" '[ "$rc" -eq 1 ] && contains "$out" "message matches a blocklist term"'

BLOCKED_SHA="$(git -C "$SRC" rev-parse HEAD)"
commit_as "$ALLOWED_NAME" "$ALLOWED_MAIL" "a clean commit on top"
out="$(scan --range "$GOOD..HEAD")"
check "names the commit on the finding's line, when it is not the newest" \
  'contains "$out" "[message] ${BLOCKED_SHA:0:8} message matches"'

echo "no blocklist available, as on a pull request from a fork"
rm -f "$SRC/.blocklist.local"
out="$(scan --range "HEAD~1..HEAD")"; rc=$?
check "passes"                     '[ "$rc" -eq 0 ]'
check "says the blocklist is absent" 'contains "$out" "no blocklist available"'
# The identity half must keep working without the secret: that is the only
# check a fork pull request gets.
GOOD="$(git -C "$SRC" rev-parse HEAD)"
commit_as "Someone Else" "$BAD_MAIL" "from a fork"
out="$(scan --range "$GOOD..HEAD")"; rc=$?
check "still enforces identity"    '[ "$rc" -eq 1 ]'

echo "fails closed on a blocklist term that is not a valid regex"
printf 'zzgoodterm\n(zzbadterm\n' > "$SRC/.blocklist.local"
commit_as "$ALLOWED_NAME" "$ALLOWED_MAIL" "a message holding zzgoodterm"
out="$(scan --range "HEAD~1..HEAD")"; rc=$?
check "a range is exit 2, not clean" '[ "$rc" -eq 2 ] && ! contains "$out" "clean"'
check "names the line"               'contains "$out" "on line(s): 2"'
check "never prints a term"          '! contains "$out" "zzbadterm" && ! contains "$out" "zzgoodterm"'
printf '%s\037%s\037%s\037%s\037\036' 3333333 "a <a>" "a <a>" "zzgoodterm" > "$T/rec-bad-list"
out="$(scan --records "$T/rec-bad-list")"; rc=$?
check "--records is exit 2 too"      '[ "$rc" -eq 2 ]'
rm "$SRC/.blocklist.local"

echo "fails closed on an unreadable allow list"
out="$(scan --conf "$T/absent.yaml" --range "HEAD~1..HEAD")"; rc=$?
check "missing file is exit 2"      '[ "$rc" -eq 2 ]'
printf 'allow:\n\t- tabbed\n' > "$T/tabs.yaml"
out="$(scan --conf "$T/tabs.yaml" --range "HEAD~1..HEAD")"; rc=$?
check "unparseable file is exit 2"  '[ "$rc" -eq 2 ]'
printf 'something: else\n' > "$T/none.yaml"
out="$(scan --conf "$T/none.yaml" --range "HEAD~1..HEAD")"; rc=$?
check "no allow list is exit 2"     '[ "$rc" -eq 2 ]'
check "and says so"                 'contains "$out" "lists no identities"'

echo "--records: commits that exist only on GitHub, with the same rules"
# A record is sha, author, committer, message, each ended by 0x1f, and the
# record by 0x1e: the form create_release.sh's gh backend reads back from the API.
rec() { printf '%s\037%s\037%s\037%s\037\036' "$1" "$2" "$3" "$4"; }
ALLOWED_ID="$ALLOWED_NAME <$ALLOWED_MAIL>"
rec 1111111 "$ALLOWED_ID" "$ALLOWED_ID" "Release v1.0.0" > "$T/rec-good"
# GitHub itself is an allowed committer (merge commits made in the web UI, and
# a commit made through the API), so a record of one passes too.
rec 4444444 "$ALLOWED_ID" "GitHub <noreply@github.com>" "Release v1.0.0" > "$T/rec-github"
out="$(scan --records "$T/rec-good")"; rc=$?
check "an allowed identity passes"           '[ "$rc" -eq 0 ] && contains "$out" "clean"'
out="$(scan --records "$T/rec-github")"; rc=$?
check "GitHub as the committer passes"       '[ "$rc" -eq 0 ]'
rec 2222222 "Someone Else <$BAD_MAIL>" "$ALLOWED_ID" "Release v1.0.0" > "$T/rec-bad"
out="$(scan --records "$T/rec-bad")"; rc=$?
check "an unlisted author fails"             '[ "$rc" -eq 1 ] && contains "$out" "author is not in"'
check "and the committer, who is listed, is not blamed" '! contains "$out" "committer is not in"'
check "NEVER prints the address (records too)" '! contains "$out" "$BAD_MAIL"'
rec 3333333 "$ALLOWED_ID" "Build Bot <$BAD_MAIL>" "Release v1.0.0" > "$T/rec-committer"
out="$(scan --records "$T/rec-committer")"; rc=$?
check "an unlisted committer fails"          '[ "$rc" -eq 1 ] && contains "$out" "committer is not in"'
{ rec 1111111 "$ALLOWED_ID" "$ALLOWED_ID" "one"; rec 2222222 "Someone Else <$BAD_MAIL>" "$ALLOWED_ID" "two"; } > "$T/rec-two"
out="$(scan --records "$T/rec-two")"; rc=$?
check "one bad record among two fails, and names its sha" '[ "$rc" -eq 1 ] && contains "$out" "2222222" && ! contains "$out" "1111111"'
out="$(cat "$T/rec-good" | env BU="$SRC" bash "$SRC/bin/env-scan-commits" --records - 2>&1)"; rc=$?
check "- reads the records from stdin"       '[ "$rc" -eq 0 ]'
: > "$T/rec-empty"
out="$(scan --records "$T/rec-empty")"; rc=$?
check "an empty file is exit 2, not clean"   '[ "$rc" -eq 2 ] && contains "$out" "no commit records"'
out="$(scan --records "$T/rec-absent")"; rc=$?
check "a missing file is exit 2"             '[ "$rc" -eq 2 ] && contains "$out" "not found"'
out="$(scan --records)"; rc=$?
check "--records with no value is exit 2"    '[ "$rc" -eq 2 ]'
printf 'Name <e@x>\037\n' > "$T/rec-junk"
out="$(scan --records "$T/rec-junk")"; rc=$?
check "text that is not a record is exit 2"  '[ "$rc" -eq 2 ]'

echo "usage"
out="$(scan --range "HEAD..HEAD")"; rc=$?
check "an empty range is clean"     '[ "$rc" -eq 0 ]'
out="$(scan --range "no..such..range")"; rc=$?
check "a bad range is exit 2"       '[ "$rc" -eq 2 ]'
out="$(scan --nope)"; rc=$?
check "a bad flag is exit 2"        '[ "$rc" -eq 2 ]'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
