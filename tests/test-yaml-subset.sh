#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-yaml-subset.sh
# Description: lib/yaml-subset.bash reads its two subsets exactly, and refuses
#              every line outside them instead of skipping it.
# -----------------------------------------------------------------------------
# One awk program serves both config readers, with ALLOW_LISTS as the only
# difference between them: lib/release-conf.bash passes 0 and
# lib/gh-conf.bash passes 1. So this checks both halves of that switch.
#
# The ALLOW_LISTS=0 half is a REGRESSION GUARD on the switch. release.yaml had no
# lists until release_backend, and lib/release-conf.bash now reads it with
# lists on; the switch itself must still refuse them when it is off, so a
# caller that asks for the narrow subset gets it: a list, a third nesting level and an indented
# valueless key are all still refused with lists off.
#
# The ALLOW_LISTS=1 half is the new form, and is checked the same way the rest
# of the subset is - every line outside it is a refusal, not an empty value. A
# ruleset built from a mistyped key would leave a public repo looking protected
# while it is not.
#
# The real gh/*.yaml and release.yaml are parsed too, so a change to one of
# them that leaves its subset fails here rather than at the next release or the
# next governance change.
#
# Runs in a throwaway folder with no network.
#
# Usage: tests/test-yaml-subset.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016,SC2034  # check() evals the single-quoted conditions, which read these variables
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/yaml-subset-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export HOME="$T/home"
mkdir -p "$HOME"

# shellcheck source=lib/common.bash
source "$REPO/lib/common.bash"
# shellcheck source=lib/yaml-subset.bash
source "$REPO/lib/yaml-subset.bash"
# shellcheck source=lib/gh-conf.bash
source "$REPO/lib/gh-conf.bash"

pass=0
fail=0
check() {
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else echo "  FAIL $1"; fail=$((fail + 1)); fi
}

# conf TEXT -> write TEXT to a fresh file and echo its path
n=0
conf() {
  n=$((n + 1))
  local f="$T/conf-$n.yaml"
  printf '%s\n' "$1" > "$f"
  printf '%s' "$f"
}

# with_lists / no_lists FILE -> the flattened file, or non-zero when refused.
with_lists() { yaml_subset_parse "$1" 1; }
no_lists()   { yaml_subset_parse "$1" 0; }

# refused FILE [ALLOW_LISTS]: true when the parser rejected the file rather
# than reading it. A parser that merely returned empty would leave status 0.
refused() { yaml_subset_parse "$1" "${2:-1}" >/dev/null 2>&1; [ $? -ne 0 ]; }

# flat KEY FILE -> the values of KEY, newline separated (a list gives several)
flat() { with_lists "$2" | awk -F'\t' -v k="$1" '$1 == k { print $2 }'; }

echo "lists off: the subset release.yaml had before release_backend"
# release.yaml reads with lists ON since release_backend (lib/release-conf.bash),
# so the real file is no longer expected to parse with them off. The lists-off
# half stays as the regression guard on the switch itself, over fixtures.
check "release.yaml parses with lists on" 'with_lists "$REPO/release.yaml" >/dev/null'
check "a file with no list parses with lists off" '[ "$(no_lists "$(conf "s:
  a: 1")" | cut -f2)" = 1 ]'
check "a list is still refused"         'refused "$(conf "s:
  - one")" 0'
check "a top-level list is still refused" 'refused "$(conf "s:
- one")" 0'
check "an indented valueless key is still refused" \
      'refused "$(conf "s:
  child:")" 0'
check "a second level of nesting is still refused" \
      'refused "$(conf "a:
  b:
    c: 1")" 0'
check "a tab is still refused"          'refused "$(conf "s:
'"$(printf '\t')"'x: 1")" 0'
check "a duplicate key is still refused" 'refused "$(conf "k: 1
k: 2")" 0'
check "an empty value is still refused"  'refused "$(conf "k: \"\"")" 0'
check "an anchor is still refused"       'refused "$(conf "k: &a 1")" 0'
check "a plain scalar still reads"       '[ "$(no_lists "$(conf "k: v")" | cut -f2)" = v ]'

echo "lists on: the new form"
f="$(conf 'top: one
section:
  scalar: two
  items:
    - first
    - second
    - third
  after: three
tail: four')"
check "a list keeps file order"          '[ "$(flat "section.items[]" "$f" | tr "\n" " ")" = "first second third " ]'
check "a scalar beside a list"           '[ "$(flat section.scalar "$f")" = two ]'
check "a key after a list closes it"     '[ "$(flat section.after "$f")" = three ]'
check "a left-margin key after a list"   '[ "$(flat tail "$f")" = four ]'
check "the list key itself holds no scalar" '[ -z "$(flat section.items "$f")" ]'

f="$(conf 'patterns:
  include:
    - ~DEFAULT_BRANCH
    - refs/tags/v*
    - '\''^(feat|fix)/.+'\''
    - "has # a hash"
    - bare   # a trailing comment')"
check "a wildcard list item"             '[ "$(flat "patterns.include[]" "$f" | sed -n 2p)" = "refs/tags/v*" ]'
check "a single-quoted regex item"       '[ "$(flat "patterns.include[]" "$f" | sed -n 3p)" = "^(feat|fix)/.+" ]'
check "a hash inside quotes is kept"     '[ "$(flat "patterns.include[]" "$f" | sed -n 4p)" = "has # a hash" ]'
check "a trailing comment is stripped"   '[ "$(flat "patterns.include[]" "$f" | sed -n 5p)" = bare ]'

f="$(conf 'a:
  empty:
b:
  k: 1')"
check "a list with no items parses"      'with_lists "$f" >/dev/null'
check "a list with no items is empty"    '[ -z "$(flat "a.empty[]" "$f")" ]'
check "a section after an empty list"    '[ "$(flat b.k "$f")" = 1 ]'

f="$(conf 'items:
  - one
  - two')"
check "a left-margin key can open a list" '[ "$(flat "items[]" "$f" | tr "\n" " ")" = "one two " ]'

echo "lists on: everything outside the subset is still refused"
check "a list item with no key above it" 'refused "$(conf "- one")"'
check "a list item after a scalar"       'refused "$(conf "s:
  k: 1
  - one")"'
check "a list item indented too far"     'refused "$(conf "s:
  k:
      - one")"'
check "a list item indented too little"  'refused "$(conf "s:
  k:
  - one")"'
check "an empty list item"               'refused "$(conf "s:
  k:
    -")"'
check "an explicitly empty list item"    'refused "$(conf "s:
  k:
    - \"\"")"'
check "a key used as both scalar and list" \
      'refused "$(conf "s:
  k: 1
  k:
    - one")"'
check "a list key declared twice"        'refused "$(conf "s:
  k:
  k:")"'
check "a scalar after the same name held a list" \
      'refused "$(conf "items:
  - one
items: two")"'
check "a third level of nesting"         'refused "$(conf "a:
  b:
    c: 1")"'
check "a tab"                            'refused "$(conf "s:
'"$(printf '\t')"'x: 1")"'
check "a reopened section"               'refused "$(conf "s:
  a: 1
s:
  b: 2")"'
check "a flow collection"                'refused "$(conf "k: [one, two]")"'
check "an anchor in a list item"         'refused "$(conf "k:
  - &a one")"'
check "an unterminated quote in a list item" \
      'refused "$(conf "k:
  - \"open")"'

echo "a refusal names the file and the line"
f="$(conf 'good: 1
bad:
    - too far')"
msg="$(with_lists "$f" 2>&1 >/dev/null)"
check "the message carries the file and line 3" 'case "$msg" in *"$f:3:"*) true ;; *) false ;; esac'

echo "the repo's own gh/ configs, through lib/gh-conf.bash"
for g in branchset_rules pr_templates; do
  f="$REPO/gh/$g.yaml"
  check "gh/$g.yaml parses"              'gh_conf_flat "$f" >/dev/null 2>&1'
done

f="$REPO/gh/branchset_rules.yaml"
check "it names at least one ruleset"    '[ -n "$(gh_conf_sections "$f")" ]'
check "default_branch covers the default branch" \
      '[ "$(gh_conf_list default_branch.include "$f")" = "~DEFAULT_BRANCH" ]'
# The pull_request rule must stay ON - that is what forces every change to the
# trunk through a PR with CI green. The approval COUNT is deliberately 0: this
# repo has one maintainer, and GitHub does not let an author approve their own
# pull request, so requiring 1 would lock the trunk rather than buy review.
# Both halves are pinned, because dropping the key entirely would silently
# remove PR enforcement and still leave "no approvals required" true.
check "default_branch declares the pull request rule" \
      '[ -n "$(gh_conf_get default_branch.pr_required_approvals "$f")" ]'

# The required status checks are locked through the ruleset payload
# (tests/test-gh-ruleset.sh, --show), not through these dotted keys. A payload
# that dropped a check would still pass a test of the yaml.
check "default_branch requires no approvals, on purpose" \
      '[ "$(gh_conf_get default_branch.pr_required_approvals "$f")" -eq 0 ]'
check "every ruleset names a target"     'for r in $(gh_conf_sections "$f"); do [ -n "$(gh_conf_get "$r.target" "$f")" ] || exit 1; done'
check "every ruleset names an enforcement" 'for r in $(gh_conf_sections "$f"); do [ -n "$(gh_conf_get "$r.enforcement" "$f")" ] || exit 1; done'
# "status_checks names a real workflow" used to live here. It grepped the
# workflow files for "name: <value>" and passed - because the value was "ci"
# and ci.yml's first line is "name: ci". It was not checking what it claimed:
# a required status check names a JOB, never a workflow, so the check confirmed
# the very mistake that left PR #21 permanently BLOCKED. It is replaced by
# "every required status check is a real ci.yml job" above, which expands the
# matrix and compares the whole set. A check that can only pass is worse than
# no check, because it reads like cover.
#
# A bypass list is the hole in the fence. It starts shut, and a change that
# opens one should have to come past this line.
check "no ruleset ships with a bypass actor" \
      'for r in $(gh_conf_sections "$f"); do [ -z "$(gh_conf_list "$r.bypass_actors" "$f")" ] || exit 1; done'

# The metadata patterns once rejected every branch and every commit the repo
# actually had: branches are named by the tool that made them (claude/*,
# send/*), and pull requests land as merge commits whose subject no
# conventional prefix can match. A pattern that fights the tooling is a rule
# that gets switched off, so the shapes it has to accept are pinned here
# rather than left to a reading of the regex.
#
# naming_conventions ships COMMENTED OUT: GitHub refuses metadata rules on
# this repo (422, they need an organization or a paid plan). The patterns are
# still read and still pinned, by stripping the comment prefix back into a
# config - which also proves the commented block is real config and not text
# that rotted the moment it was commented out.
nc="$T/naming-conventions.yaml"
sed -n '/^# naming_conventions:/,/^#   bypass_actors:/p' "$f" | sed 's/^# \{0,1\}//' > "$nc"
check "the commented naming_conventions block is still valid config" \
      'gh_conf_flat "$nc" >/dev/null 2>&1'
bp="$(gh_conf_get naming_conventions.branch_name_pattern "$nc")"
cp="$(gh_conf_get naming_conventions.commit_message_pattern "$nc")"
accepts()  { printf '%s' "$2" | grep -E "$1" >/dev/null; }
check "the branch pattern is set"        '[ -n "$bp" ]'
check "it accepts a Claude Code branch"  'accepts "$bp" claude/blissful-ishizaka-d08e9f'
check "it accepts a Cursor branch"       'accepts "$bp" cursor/some-change'
check "it accepts a gu-fork-sync branch" 'accepts "$bp" send/upstream-fix'
check "it accepts a conventional branch" 'accepts "$bp" feat/add-a-thing'
# The one thing this rule is actually for.
check "it rejects a bare branch name"    '! accepts "$bp" worktree-ci-gate-waits'
check "it rejects a trailing slash"      '! accepts "$bp" claude/'

check "the commit pattern is set"        '[ -n "$cp" ]'
check "it accepts a conventional subject" 'accepts "$cp" "feat: add a thing"'
check "it accepts a scoped subject"      'accepts "$cp" "fix(parser): handle lists"'
# Without this arm the rule flags every merge GitHub itself creates.
check "it accepts a PR merge commit"     'accepts "$cp" "Merge pull request #18 from owner/claude/x"'
check "it accepts a branch merge commit" 'accepts "$cp" "Merge remote-tracking branch origin/main into x"'
check "it rejects a bare wip subject"    '! accepts "$cp" wip'
# The commit message this repo's own PR-template installer writes has to pass
# the rule that same change installs.
check "the pr_templates commit message passes it" \
      'accepts "$cp" "$(gh_conf_require commit_message "$REPO/gh/pr_templates.yaml")"'

f="$REPO/gh/pr_templates.yaml"
check "every template source exists"     'for t in $(gh_conf_sections "$f"); do [ -f "$REPO/gh/$(gh_conf_get "$t.source" "$f")" ] || exit 1; done'
check "every template dest is inside .github" \
      'for t in $(gh_conf_sections "$f"); do case "$(gh_conf_get "$t.dest" "$f")" in .github/*) ;; *) exit 1 ;; esac; done'
# GitHub only applies a template automatically from this exact path; a config
# with only a chooser directory means no template is ever filled in.
check "one template installs as the repo default" \
      'gh_conf_flat "$f" | grep -x "default.dest'"$(printf '\t')"'.github/pull_request_template.md" >/dev/null'

echo "gh-conf refusals"
check "a non-boolean is refused, not read as off" \
      '( gh_conf_bool default_branch.target "$REPO/gh/branchset_rules.yaml" ) >/dev/null 2>&1; [ $? -ne 0 ]'
check "require dies on a missing key"    '( gh_conf_require nope.nope "$REPO/gh/branchset_rules.yaml" ) >/dev/null 2>&1; [ $? -ne 0 ]'
check "a missing file is refused"        '( gh_conf_flat "$T/no-such-file.yaml" ) >/dev/null 2>&1; [ $? -ne 0 ]'
check "an absent key is empty, not an error" \
      '[ -z "$(gh_conf_get default_branch.nope "$REPO/gh/branchset_rules.yaml")" ]'
check "gh_conf_keys strips the [] of a list" \
      'gh_conf_keys default_branch "$REPO/gh/branchset_rules.yaml" | grep -x include >/dev/null'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
