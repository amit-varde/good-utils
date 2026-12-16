#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: env/tests/test-gh-pr-template.sh
# Description: tools/gh_pr_template.sh installs the templates where GitHub
#              looks for them, and refuses rather than overwrite work.
# -----------------------------------------------------------------------------
# This script writes files into someone else's repo, commits and pushes. So
# every refusal is checked twice: that it says no, and that the repo did not
# change. Origin is a local bare repo, so the push is real without touching the
# network.
#
# The paths matter as much as the content. GitHub fills in a template
# automatically from .github/pull_request_template.md and from nowhere else; a
# run that put everything in the chooser directory would look like it worked
# and leave every pull request blank.
#
# Usage: tests/test-gh-pr-template.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016,SC2034  # check() evals the single-quoted conditions, which read these variables
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/gh-pr-template-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" SETUP_ENV_LOG="$T/setup-env.log"
mkdir -p "$HOME"

SH="$REPO/tools/gh_pr_template.sh"
CONF="$REPO/gh/pr_templates.yaml"

pass=0
fail=0
check() {
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else echo "  FAIL $1"; fail=$((fail + 1)); fi
}

# fresh_repo -> a repo on "main" with one commit and a local bare origin.
# mktemp, not a counter: this is called as "$(fresh_repo)", so a counter would
# only ever increment inside the command substitution and every call would get
# the same directory back.
fresh_repo() {
  local r
  r="$(mktemp -d "$T/repo-XXXXXX")" || { echo "cannot create a temp repo" >&2; exit 1; }
  git init -q -b main "$r" 2>/dev/null
  git -C "$r" config user.email tester@example.invalid   # env-scan:ignore - .invalid is reserved and unroutable
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  echo hello > "$r/README.md"
  git -C "$r" add README.md
  git -C "$r" commit -q -m "first"
  git init -q --bare "$r.origin"
  git -C "$r" remote add origin "$r.origin"
  git -C "$r" push -q -u origin main 2>/dev/null
  # origin/HEAD is what the script reads to learn the default branch.
  git -C "$r" remote set-head origin main >/dev/null 2>&1
  printf '%s' "$r"
}

DEFAULT_DEST=".github/pull_request_template.md"
FEATURE_DEST=".github/PULL_REQUEST_TEMPLATE/feature.md"
BUG_DEST=".github/PULL_REQUEST_TEMPLATE/bug.md"

echo "a clean install"
R="$(fresh_repo)"
"$SH" --repo "$R" -y >"$T/out" 2>"$T/err"; rc=$?
check "exit 0"                            '[ "$rc" -eq 0 ]'
check "the default template is where GitHub looks for it" '[ -f "$R/$DEFAULT_DEST" ]'
check "the feature template is in the chooser directory"  '[ -f "$R/$FEATURE_DEST" ]'
check "the bug template is in the chooser directory"      '[ -f "$R/$BUG_DEST" ]'
check "the default template is the file from gh/" \
      'cmp -s "$REPO/gh/pull_request_template.md" "$R/$DEFAULT_DEST"'
check "the bug template is the file from gh/" \
      'cmp -s "$REPO/gh/pull_request_bugs_template.md" "$R/$BUG_DEST"'
check "it left the default branch"        '[ "$(git -C "$R" rev-parse --abbrev-ref HEAD)" != main ]'
check "the branch is the one the config names" \
      '[ "$(git -C "$R" rev-parse --abbrev-ref HEAD)" = "$(cd "$REPO" && bash -c "source lib/common.bash; source lib/gh-conf.bash; gh_conf_require branch_prefix gh/pr_templates.yaml")" ]'
check "everything is committed, nothing left dirty" '[ -z "$(git -C "$R" status --porcelain)" ]'
check "the commit message is the one the config names" \
      '[ "$(git -C "$R" log -1 --format=%s)" = "$(cd "$REPO" && bash -c "source lib/common.bash; source lib/gh-conf.bash; gh_conf_require commit_message gh/pr_templates.yaml")" ]'
check "all three files are in that one commit" \
      '[ "$(git -C "$R" show --name-only --format= HEAD | grep -c .)" = 3 ]'
check "main is untouched"                 '[ "$(git -C "$R" log --oneline main | wc -l | tr -d " ")" = 1 ]'
check "the branch was pushed to origin"   'git -C "$R" rev-parse --verify --quiet "refs/remotes/origin/$(git -C "$R" rev-parse --abbrev-ref HEAD)" >/dev/null'

echo "re-running changes nothing"
"$SH" --repo "$R" -y >"$T/out2" 2>&1; rc=$?
check "exit 0"                            '[ "$rc" -eq 0 ]'
check "it says they are up to date"       'grep -q "up to date" "$T/out2"'
check "no second commit"                  '[ "$(git -C "$R" log --oneline | wc -l | tr -d " ")" = 2 ]'
check "nothing is left dirty"             '[ -z "$(git -C "$R" status --porcelain)" ]'

echo "--list reports without changing anything"
R="$(fresh_repo)"
"$SH" --repo "$R" --list >"$T/list" 2>&1
check "it names every template"           'for t in default feature bug; do grep -q "$t" "$T/list" || exit 1; done'
check "it says they are absent"           'grep -q absent "$T/list"'
check "it wrote nothing"                  '[ ! -d "$R/.github" ]'
check "it committed nothing"              '[ "$(git -C "$R" log --oneline | wc -l | tr -d " ")" = 1 ]'

echo "--dry-run changes nothing"
R="$(fresh_repo)"
"$SH" --repo "$R" -y --dry-run >"$T/dry" 2>&1; rc=$?
check "exit 0"                            '[ "$rc" -eq 0 ]'
check "it says what it would do"          'grep -q "dry-run" "$T/dry"'
check "no file was written"               '[ ! -f "$R/$DEFAULT_DEST" ]'
check "no branch was created"             '[ "$(git -C "$R" rev-parse --abbrev-ref HEAD)" = main ]'
check "no commit was made"                '[ "$(git -C "$R" log --oneline | wc -l | tr -d " ")" = 1 ]'
check "it does not claim to have committed" '! grep -q "^committed" "$T/dry"'

echo "--no-commit writes and stops"
R="$(fresh_repo)"
"$SH" --repo "$R" -y --no-commit >/dev/null 2>&1; rc=$?
check "exit 0"                            '[ "$rc" -eq 0 ]'
check "the files are there"               '[ -f "$R/$DEFAULT_DEST" ]'
check "still on the default branch"       '[ "$(git -C "$R" rev-parse --abbrev-ref HEAD)" = main ]'
check "nothing was committed"             '[ "$(git -C "$R" log --oneline | wc -l | tr -d " ")" = 1 ]'

echo "--no-push commits but does not push"
R="$(fresh_repo)"
"$SH" --repo "$R" -y --no-push >/dev/null 2>&1; rc=$?
check "exit 0"                            '[ "$rc" -eq 0 ]'
check "a commit was made"                 '[ "$(git -C "$R" log --oneline | wc -l | tr -d " ")" = 2 ]'
check "the branch is not on origin"       '! git -C "$R" rev-parse --verify --quiet "refs/remotes/origin/$(git -C "$R" rev-parse --abbrev-ref HEAD)" >/dev/null'

echo "--template installs just the one named"
R="$(fresh_repo)"
"$SH" --repo "$R" -y --template bug --no-push >/dev/null 2>&1
check "the bug template is installed"     '[ -f "$R/$BUG_DEST" ]'
check "the default template is not"       '[ ! -f "$R/$DEFAULT_DEST" ]'
check "the feature template is not"       '[ ! -f "$R/$FEATURE_DEST" ]'
check "an unknown template name is exit 2" \
      '( "$SH" --repo "$R" --template nope ) >/dev/null 2>&1; [ $? -eq 2 ]'

echo "it refuses the default branch, and changes nothing"
R="$(fresh_repo)"
( "$SH" --repo "$R" -y --branch main ) >/dev/null 2>&1; rc=$?
check "exit 1"                            '[ "$rc" -eq 1 ]'
check "no file was written"               '[ ! -f "$R/$DEFAULT_DEST" ]'
check "no commit was made"                '[ "$(git -C "$R" log --oneline | wc -l | tr -d " ")" = 1 ]'

echo "it refuses uncommitted work in a path it would write"
R="$(fresh_repo)"
mkdir -p "$R/.github"
printf 'my own draft\n' > "$R/$DEFAULT_DEST"
git -C "$R" add "$DEFAULT_DEST"
( "$SH" --repo "$R" -y ) >/dev/null 2>&1; rc=$?
check "exit 1"                            '[ "$rc" -eq 1 ]'
check "the uncommitted file is untouched" '[ "$(cat "$R/$DEFAULT_DEST")" = "my own draft" ]'
check "no commit was made"                '[ "$(git -C "$R" log --oneline | wc -l | tr -d " ")" = 1 ]'
check "no other template was written"     '[ ! -f "$R/$BUG_DEST" ]'

echo "unrelated uncommitted work is not its business"
R="$(fresh_repo)"
printf 'work in progress\n' > "$R/something-else.txt"
"$SH" --repo "$R" -y --no-push >/dev/null 2>&1; rc=$?
check "exit 0"                            '[ "$rc" -eq 0 ]'
check "the templates were installed"      '[ -f "$R/$DEFAULT_DEST" ]'
check "the unrelated file is untouched"   '[ "$(cat "$R/something-else.txt")" = "work in progress" ]'
check "and was not committed"             '! git -C "$R" show --name-only --format= HEAD | grep something-else >/dev/null'

echo "an existing committed template is backed up, not lost"
R="$(fresh_repo)"
mkdir -p "$R/.github"
printf 'the previous template\n' > "$R/$DEFAULT_DEST"
git -C "$R" add "$DEFAULT_DEST"
git -C "$R" commit -q -m "our own template"
"$SH" --repo "$R" -y --no-push >/dev/null 2>&1
check "the new template is in place"      'cmp -s "$REPO/gh/pull_request_template.md" "$R/$DEFAULT_DEST"'
check "the old one survives beside it"    'grep -qx "the previous template" "$R/$DEFAULT_DEST".bak-*'
check "the backup name carries a timestamp" 'ls "$R/$DEFAULT_DEST".bak-* | grep -E "\.bak-[0-9]{8}-[0-9]{6}$" >/dev/null'

echo "it refuses a repo that is mid-merge"
R="$(fresh_repo)"
: > "$(git -C "$R" rev-parse --absolute-git-dir)/MERGE_HEAD"
( "$SH" --repo "$R" -y ) >/dev/null 2>&1; rc=$?
check "exit 1"                            '[ "$rc" -eq 1 ]'
check "no file was written"               '[ ! -f "$R/$DEFAULT_DEST" ]'

echo "it refuses a dest that escapes the repo"
R="$(fresh_repo)"
printf 'branch_prefix: x\ncommit_message: x\nescape:\n  source: pull_request_template.md\n  dest: ../../outside.md\n' > "$T/escape.yaml"
cp "$REPO/gh/pull_request_template.md" "$T/"
( "$SH" --repo "$R" -y --conf "$T/escape.yaml" ) >/dev/null 2>&1; rc=$?
check "exit 1"                            '[ "$rc" -eq 1 ]'
check "nothing was written outside the repo" '[ ! -f "$T/outside.md" ] && [ ! -f "$R/../../outside.md" ]'

echo "bad usage and bad config"
R="$(fresh_repo)"
check "an unknown option is exit 2"       '( "$SH" --nope ) >/dev/null 2>&1; [ $? -eq 2 ]'
check "--repo with no value is exit 2"    '( "$SH" --repo ) >/dev/null 2>&1; [ $? -eq 2 ]'
check "a missing config is exit 1"        '( "$SH" --repo "$R" --conf "$T/nope.yaml" ) >/dev/null 2>&1; [ $? -eq 1 ]'
check "a directory that is not a repo is refused" \
      '( "$SH" --repo "$T" -y ) >/dev/null 2>&1; [ $? -ne 0 ]'
printf 'branch_prefix: x\ncommit_message: x\nbroken:\n  source: no-such-file.md\n  dest: .github/x.md\n' > "$T/missing.yaml"
check "a template whose source is missing is refused" \
      '( "$SH" --repo "$R" -y --conf "$T/missing.yaml" ) >/dev/null 2>&1; [ $? -eq 1 ]'
check "and nothing was written"           '[ ! -f "$R/.github/x.md" ]'

echo "a repo with no origin still gets the commit"
R="$(fresh_repo)"
git -C "$R" remote remove origin
git -C "$R" checkout -q -b work
"$SH" --repo "$R" -y >"$T/noremote" 2>&1; rc=$?
check "exit 0"                            '[ "$rc" -eq 0 ]'
check "it says there is nowhere to push"  'grep -q "nowhere to push" "$T/noremote"'
check "the commit is there"               '[ "$(git -C "$R" log --oneline | wc -l | tr -d " ")" = 2 ]'

echo "it uses the branch you are already on when it is not the default"
R="$(fresh_repo)"
git -C "$R" checkout -q -b my-work
"$SH" --repo "$R" -y --no-push >/dev/null 2>&1
check "it stayed on that branch"          '[ "$(git -C "$R" rev-parse --abbrev-ref HEAD)" = my-work ]'
check "and committed there"               '[ "$(git -C "$R" log --oneline my-work | wc -l | tr -d " ")" = 2 ]'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
