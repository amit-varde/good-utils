#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-create-release.sh
# Description: create_release.sh refuses what it should, works out the version,
#              and finishes a half-done release instead of starting another.
# -----------------------------------------------------------------------------
# A pushed tag cannot be taken back: a release is public, so the release flow is only as good as the things it refuses. Every refusal
# here is checked twice - that it says so, and that neither the checkout nor
# the remote changed - and the resume paths are checked by actually leaving a
# release half-finished and running the script again.
#
# Origin is a local bare repo, so the pushes and tag pushes are real without
# touching the network, and gh is a fake on PATH that logs every call. The
# fake filters CI runs by workflow and commit the way `gh run list --jq` does,
# so "green, but for a different commit" is a case this can actually test.
#
# Runs in a throwaway HOME. The gates that are slow and already covered
# elsewhere (shellcheck over the whole tree, `gu readme`) are skipped except
# in the one check that is about them.
#
# KNOWN FLAKE, unexplained: on a macos-latest runner this has once reported
# 11 failures - the tail of the version section and most of the resume
# section - on a tree byte-identical to one that passed on the same runner
# image, while ubuntu passed and 19 consecutive local runs passed. Both
# clusters begin with a refusal, so a gate refused rather than the logic
# under test being wrong, and $FAST leaves the scan and the gate-guard tests
# running on every one of ~45 invocations. check() therefore prints the run's
# own output on failure: that output names the gate and the reason, and
# without it a CI-only failure says nothing. Do not "fix" this by skipping
# the tests gate - there is no honest reason for a release to skip its
# guards, and a gate you can turn off is not a gate.
#
# Usage: tests/test-create-release.sh [1|2]
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016,SC2034  # check() evals the single-quoted conditions, which read these variables
set -uo pipefail

# What a release run hands the tests it starts. The harness has to drop it, and
# exporting a path that does not exist here makes every run of this file prove it.
export RELEASE_CONF=/nonexistent/release.yaml

# shellcheck source=fixtures/release-harness.bash
source "$(dirname "${BASH_SOURCE[0]}")/fixtures/release-harness.bash"


# The file can be run in two halves. Each half starts only where a fresh repo is
# built, so they share no state and can run at the same time. No argument runs
# both, which is what CI and the macOS checks of a release do.
HALF="${1:-}"
case "$HALF" in
  "") ;;
  1|2) ;;
  *)
    echo "usage: tests/test-create-release.sh [1|2]" >&2
    exit 2
    ;;
esac
run_half() { [ -z "$HALF" ] || [ "$HALF" = "$1" ]; }


if run_half 1; then
  echo "the header prints as help"
  fresh || exit 1
  out="$(rel --help)"
  check "-h is not empty and names the options" \
        'contains "$out" "OPTIONS:" && contains "$out" "--allow-push" && contains "$out" "EXIT CODES:"'
  out="$(rel --list-gates)"
  check "--list-gates names every gate"  'contains "$out" "scan" && contains "$out" "ci" && contains "$out" "readme"'
  check "--list-gates says how long ci waits" 'contains "$out" "waits up to 30m"'
  out="$(rel --list-gates --no-wait-ci)"
  check "--no-wait-ci says so there"    'contains "$out" "does not wait"'
  out="$(rel --wait-ci --skip-ci)"; rc=$?
  check "--wait-ci with --skip-ci is bad usage (exit 2)" '[ "$rc" -eq 2 ] && contains "$out" "contradict"'
  out="$(rel --wait-ci=abc)"; rc=$?
  check "--wait-ci=abc is bad usage (exit 2)"  '[ "$rc" -eq 2 ]'
  out="$(rel --wait-ci=0)"; rc=$?
  check "--wait-ci=0 is bad usage (exit 2)"    '[ "$rc" -eq 2 ] && contains "$out" "--no-wait-ci"'
  out="$(rel --list-config)"
  check "--list-config prints release.yaml as parsed" 'contains "$out" "tag_prefix" && contains "$out" "release.workflow"'
  out="$(rel --bogus-flag)"; rc=$?
  check "an unknown flag is bad usage (exit 2)" '[ "$rc" -eq 2 ]'

  echo "the worktree gate"
  fresh || exit 1; green
  git -C "$WORK" checkout -q -b side
  out="$(rel $FAST)"; rc=$?
  check "off the default branch: refused" '[ "$rc" -ne 0 ] && contains "$out" "cut from main"'
  check "and nothing was tagged"          '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'
  git -C "$WORK" checkout -q main

  fresh || exit 1; green
  printf 'edit\n' >> "$WORK/README.md"
  out="$(rel $FAST)"; rc=$?
  check "a dirty tree: refused"           '[ "$rc" -ne 0 ] && contains "$out" "not clean"'
  check "and the edit is still there"     'grep -q "^edit$" "$WORK/README.md"'
  check "and nothing was tagged"          '[ -z "$(local_tags)" ]'

  fresh || exit 1; green
  : > "$WORK/stray-file"
  out="$(rel $FAST)"; rc=$?
  check "an untracked file: refused"      '[ "$rc" -ne 0 ] && contains "$out" "not clean"'
  rm -f "$WORK/stray-file"

  fresh || exit 1; green
  mkdir -p "$WORK/.local-tool/tool"
  printf 'skill\n' > "$WORK/.local-tool/tool/SKILL.md"
  printf '{}\n' > "$WORK/local-tool.lock"
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST -n)"; rc=$?
  check "a local tool install does not fail the worktree gate" \
        '[ "$rc" -eq 0 ] && ! contains "$out" "not clean"'
  check "and both paths are back afterwards" \
        '[ -f "$WORK/.local-tool/tool/SKILL.md" ] && [ -f "$WORK/local-tool.lock" ]'
  check "and they were not committed" \
        '[ -z "$(git -C "$WORK" ls-files -- .local-tool local-tool.lock)" ]'

  fresh || exit 1; green
  mkdir -p "$WORK/.local-tool"
  printf 'keep\n' > "$WORK/.local-tool/keep"
  : > "$WORK/stray-file"
  out="$(rel $FAST)"; rc=$?
  check "another untracked file is still refused" \
        '[ "$rc" -ne 0 ] && contains "$out" "not clean" && contains "$out" "stray-file"'
  check "and the local tool install is back after the refusal" \
        '[ -f "$WORK/.local-tool/keep" ] && ! contains "$out" ".local-tool"'

  fresh || exit 1
  git clone -q "$BARE" "$T/other"
  ( cd "$T/other" && printf 'later\n' >> README.md && git commit -q -am "moved on" && git push -q origin main )
  git -C "$WORK" fetch -q origin
  out="$(rel $FAST)"; rc=$?
  check "behind origin: refused"          '[ "$rc" -ne 0 ] && contains "$out" "is not origin/main"'
  check "and it says which way"           'contains "$out" "behind 1"'

  fresh || exit 1; green
  ( cd "$WORK" && printf 'mine\n' >> README.md && git commit -q -am "local only" )
  out="$(rel $FAST)"; rc=$?
  check "ahead of origin: refused"        '[ "$rc" -ne 0 ] && contains "$out" "is not origin/main"'
  check "and nothing was tagged"          '[ -z "$(local_tags)" ]'

  echo "the secret scan has no off switch"
  fresh || exit 1
  # AWS's own published example key, the same one ci.yml uses to prove the
  # pre-commit hook refuses a leak.
  printf 'AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE\n' > "$WORK/leak.env.example"   # env-scan:ignore - the planted leak this check is about
  push_here "plant a leak"
  green
  out="$(rel $FAST)"; rc=$?
  check "a leak is refused"               '[ "$rc" -ne 0 ] && contains "$out" "must not be published"'
  check "and nothing was tagged"          '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'

  echo "the CI gate binds the exact commit"
  fresh || exit 1
  : > "$T/gh/runs"
  out="$(rel $FAST)"; rc=$?
  check "no run for the commit: refused"  '[ "$rc" -ne 0 ] && contains "$out" "no \"ci\" run for"'
  printf 'ci\t%s\tin_progress\t\thttps://example.invalid/run/2\n' "$(git -C "$WORK" rev-parse HEAD)" > "$T/gh/runs"
  out="$(rel $FAST)"; rc=$?
  check "a run still going: refused"      '[ "$rc" -ne 0 ] && contains "$out" "is in_progress"'
  check "and it still gives the run url"  'contains "$out" "example.invalid/run/2"'
  printf 'ci\t%s\tcompleted\tfailure\thttps://example.invalid/run/3\n' "$(git -C "$WORK" rev-parse HEAD)" > "$T/gh/runs"
  out="$(rel $FAST)"; rc=$?
  check "a red run: refused"              '[ "$rc" -ne 0 ] && contains "$out" "concluded failure"'
  check "and it gives the run url"        'contains "$out" "example.invalid/run/3"'
  printf 'ci\t%s\tcompleted\tsuccess\thttps://example.invalid/run/4\n' "0000000000000000000000000000000000000000" > "$T/gh/runs"
  out="$(rel $FAST)"; rc=$?
  check "green for another commit: refused" '[ "$rc" -ne 0 ] && contains "$out" "no \"ci\" run for"'

  # "The list has no run" and "the list cannot see the run yet" are different
  # facts about the world and have to read differently. This is the bug that
  # refused a release with "push the commit and wait for it" about a commit that
  # was already pushed and already tested: `gh run list --branch` is served from
  # an index that lags, so the gate could not see a run that had finished minutes
  # before. The commit's check suites are not behind that index, so they are what
  # tells the two apart.
  echo "a run the list cannot see yet is not the same as no run"
  fresh || exit 1
  : > "$T/gh/runs"                        # the list, still catching up
  printf 'completed\n' > "$T/gh/suites"   # the commit itself has finished CI
  out="$(rel $FAST)"; rc=$?
  check "still refused"                   '[ "$rc" -ne 0 ]'
  check "it names the lagging index"      'contains "$out" "run index is behind"'
  check "it does not tell you to push"    '! contains "$out" "Push the commit"'
  check "and nothing was tagged"          '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'
  : > "$T/gh/suites"                      # no CI for this commit at all
  out="$(rel $FAST)"; rc=$?
  check "with no check suite: push and wait" \
        '[ "$rc" -ne 0 ] && contains "$out" "Push the commit and wait"'
  check "and nothing was tagged"          '[ -z "$(local_tags)" ]'
  green
  out="$(rel $FAST -n)"; rc=$?
  check "green for this commit: the gate passes" '[ "$rc" -eq 0 ] && contains "$out" "ci is green"'

  # CI is the one gate nobody can fix on the spot: it is only outlasted. A run
  # can sit in a runner queue for many minutes, so a release cut just after a
  # merge used to refuse and charge the next attempt for the local gates again. The gate now waits that out -- but only while the
  # run is UNFINISHED. The checks below pin both halves: what it waits for, and
  # what it still refuses on the first look, because a wait that could outlast a
  # red run would be --skip-ci wearing a different name.
  echo "the CI gate waits for a run that has not finished"
  fresh || exit 1
  SHA_NOW="$(git -C "$WORK" rev-parse HEAD)"
  pending_run() { printf 'ci\t%s\tin_progress\t\thttps://example.invalid/run/5\n' "$SHA_NOW" > "$T/gh/runs"; }
  green_next()  { printf 'ci\t%s\tcompleted\tsuccess\thttps://example.invalid/run/5\n' "$SHA_NOW" > "$T/gh/runs.next"; }

  pending_run; green_next; forget_calls
  out="$(rel_wait 60 1 -y --skip-lint --skip-readme -n)"; rc=$?
  check "by default it waits instead of refusing" '[ "$rc" -eq 0 ] && contains "$out" "ci is green"'
  check "and it says what it is waiting for"      'contains "$out" "waiting for ci" && contains "$out" "in_progress"'
  check "and it says how long it waited"          'contains "$out" "wait"'
  check "and it asked GitHub more than once"      '[ "$(call_count "run list")" -ge 2 ]'

  pending_run
  out="$(rel_wait 2 1 -y --skip-lint --skip-readme -n)"; rc=$?
  check "a run that never finishes: refused after the budget" \
        '[ "$rc" -ne 0 ] && contains "$out" "still in_progress after waiting"'
  check "the timeout names the run"       'contains "$out" "example.invalid/run/5"'
  check "and says how to watch it"        'contains "$out" "gh run watch"'
  check "and says the budget is a knob"   'contains "$out" "ci_wait_seconds"'
  check "and nothing was tagged"          '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'

  pending_run; forget_calls
  out="$(rel_wait 0 1 -y --skip-lint --skip-readme -n)"; rc=$?
  check "release.ci_wait_seconds: 0 does not wait" \
        '[ "$rc" -ne 0 ] && contains "$out" "is in_progress" && [ "$(call_count "run list")" -eq 1 ]'

  pending_run; forget_calls
  out="$(rel_wait 60 1 -y --skip-lint --skip-readme -n --no-wait-ci)"; rc=$?
  check "--no-wait-ci does not wait either" \
        '[ "$rc" -ne 0 ] && contains "$out" "is in_progress" && [ "$(call_count "run list")" -eq 1 ]'

  # A verdict is not something time can change, so neither of these may sleep.
  printf 'ci\t%s\tcompleted\tfailure\thttps://example.invalid/run/6\n' "$SHA_NOW" > "$T/gh/runs"
  rm -f "$T/gh/runs.next"; forget_calls
  out="$(rel_wait 60 1 -y --skip-lint --skip-readme -n)"; rc=$?
  check "a red run is refused at once, never waited out" \
        '[ "$rc" -ne 0 ] && contains "$out" "concluded failure" && [ "$(call_count "run list")" -eq 1 ]'
  check "and it points at the failing jobs" 'contains "$out" "--log-failed"'

  : > "$T/gh/runs"; : > "$T/gh/suites"; forget_calls
  out="$(rel_wait 60 1 -y --skip-lint --skip-readme -n)"; rc=$?
  check "a commit CI never saw is refused at once" \
        '[ "$rc" -ne 0 ] && contains "$out" "Push the commit and wait" && [ "$(call_count "run list")" -eq 1 ]'

  # The lagging-index case, now waited out instead of sent away: the commit has a
  # suite that has NOT finished, so CI is under way and the run will be listed.
  : > "$T/gh/runs"
  printf 'in_progress\n' > "$T/gh/suites"
  green_next
  out="$(rel_wait 60 1 -y --skip-lint --skip-readme -n)"; rc=$?
  check "a run not in the list yet is waited for, not refused" \
        '[ "$rc" -eq 0 ] && contains "$out" "ci is green"'
  check "and it never told you to push"   '! contains "$out" "Push the commit"'

  # One commit can carry several runs of one workflow: a re-run, or a dispatch
  # fired on top of the run the push made. Reading only the newest row refused a
  # commit the suite had already passed, because a cancelled dispatch landed
  # after a green push run. The question the gate asks is whether THIS commit
  # passed, so a green run answers it whatever came after -- and the refusals
  # below are what keeps that a preference between rows rather than a new way
  # past the gate.
  echo "a commit with more than one run"
  fresh || exit 1
  SHA_NOW="$(git -C "$WORK" rev-parse HEAD)"
  # runs_for STATUS:CONCLUSION ... -- the runs of this commit, newest first, the
  # order `gh run list` returns them in. An empty conclusion is a run still
  # going, which is how the real thing reports one.
  runs_for() {
    local a i=0 st co
    : > "$T/gh/runs"
    for a in "$@"; do
      i=$((i + 1)); st="${a%%:*}"; co="${a#*:}"
      printf 'ci\t%s\t%s\t%s\thttps://example.invalid/run/%s\n' "$SHA_NOW" "$st" "$co" "$i" >> "$T/gh/runs"
    done
  }

  runs_for completed:cancelled completed:success; forget_calls
  out="$(rel $FAST -n)"; rc=$?
  check "a cancelled run on top of a green one: the gate passes" \
        '[ "$rc" -eq 0 ] && contains "$out" "ci is green"'
  check "and it names every run for the commit" \
        'contains "$out" "2 \"ci\" runs for this commit" && contains "$out" "cancelled, success"'
  check "and it points at the green run, not the cancelled one" \
        'contains "$out" "example.invalid/run/2"'

  runs_for in_progress: completed:success; forget_calls
  out="$(rel $FAST -n)"; rc=$?
  check "a re-run still going on top of a green one: passes, and does not wait" \
        '[ "$rc" -eq 0 ] && contains "$out" "ci is green" && [ "$(call_count "run list")" -eq 1 ]'

  runs_for completed:success completed:failure; forget_calls
  out="$(rel $FAST -n)"; rc=$?
  check "a green re-run of a red run: passes" '[ "$rc" -eq 0 ] && contains "$out" "ci is green"'

  runs_for completed:failure completed:cancelled; forget_calls
  out="$(rel $FAST -n)"; rc=$?
  check "no green run among several: still refused" \
        '[ "$rc" -ne 0 ] && contains "$out" "concluded failure"'
  check "and nothing was tagged"          '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'

  runs_for in_progress: completed:failure; forget_calls
  out="$(rel $FAST -n)"; rc=$?
  check "a re-run of a red run, still going: the unfinished one is reported" \
        '[ "$rc" -ne 0 ] && contains "$out" "is in_progress"'



  echo "the version comes from what merged"
  fresh || exit 1; green
  : > "$T/gh/prs"
  printf '7|Add a thing|\n' > "$T/gh/prs"
  out="$(rel $FAST -n)"
  check "no tags yet, X 0: 0.1.0 (first release)" 'contains "$out" "version 0.1.0 (first release)"'
  out="$(rel $FAST -n $MAJOR1)"
  check "no tags yet, --major=1: 1.0.0 (first release)" 'contains "$out" "version 1.0.0 (first release)"'
  git -C "$WORK" tag -a v1.2.3 -m v1.2.3 && git -C "$WORK" push -q origin v1.2.3
  printf '8|fix: a bug|\n' > "$T/gh/prs"
  out="$(rel $FAST -n $MAJOR1)"
  check "a fix is a patch"                'contains "$out" "version 1.2.4 (patch)"'
  printf '9|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST -n $MAJOR1)"
  check "a feature is a minor"            'contains "$out" "version 1.3.0 (minor)"'
  printf '12|introduce a thing|\n' > "$T/gh/prs"
  out="$(rel $FAST -n $MAJOR1)"
  check "introduce is a feature, so a minor" 'contains "$out" "version 1.3.0 (minor)"'
  printf '10|feat!: a break|\n' > "$T/gh/prs"
  out="$(rel $FAST -n $MAJOR1)"
  check "a breaking feature is still only a minor" 'contains "$out" "version 1.3.0 (minor)" && ! contains "$out" "version 2.0.0"'
  printf '11|anything|breaking\n' > "$T/gh/prs"
  out="$(rel $FAST -n $MAJOR1)"
  check "a breaking label is only a patch" 'contains "$out" "version 1.2.4 (patch)" && ! contains "$out" "version 2.0.0"'
  out="$(rel $FAST -n --version 1.2.0 $MAJOR1)"; rc=$?
  check "a version that goes backwards is refused" '[ "$rc" -ne 0 ] && contains "$out" "not newer than"'
  printf 'v1.2.3\n' > "$T/gh/releases"
  out="$(rel $FAST --version v1.2.3 $MAJOR1)"; rc=$?
  check "a version already released is a no-op"    '[ "$rc" -eq 0 ] && contains "$out" "already released"'
  out="$(rel $FAST --version v1.2.3)"; rc=$?
  check "and resuming does not re-check the major against release.yaml" '[ "$rc" -eq 0 ] && contains "$out" "already released"'
  : > "$T/gh/releases"
  out="$(rel $FAST -n --version nonsense)"; rc=$?
  check "a malformed version is bad usage (exit 2)" '[ "$rc" -eq 2 ]'

  echo "the version schema: the examples in release.yaml"
  # From v0.2.0, with release.yaml's own X: 0, Y: auto, Z: auto.
  fresh || exit 1; green
  git -C "$WORK" tag -a v0.2.0 -m v0.2.0 && git -C "$WORK" push -q origin v0.2.0
  printf '%s\n' '1|fix: one|bug' '2|fix: two|' '3|docs: three|' > "$T/gh/prs"
  out="$(rel $FAST -n)"; rc=$?
  check "only fixes -> 0.2.1"             '[ "$rc" -eq 0 ] && contains "$out" "version 0.2.1 (patch)" && contains "$out" "schema: X=0"'
  check "  with no breaking warning"      '! contains "$out" "carry no major bump"'
  printf '%s\n' '1|fix: one|bug' '2|feat: a feature|' > "$T/gh/prs"
  out="$(rel $FAST -n)"
  check "fixes plus a feat -> 0.3.0"      'contains "$out" "version 0.3.0 (minor)"'
  printf '%s\n' '43|fix(gu br)!: refuse more|' > "$T/gh/prs"
  out="$(rel $FAST -n)"; rc=$?
  check "a lone breaking fix! -> 0.2.1"   '[ "$rc" -eq 0 ] && contains "$out" "version 0.2.1 (patch)" && ! contains "$out" "version 1.0.0"'
  check "  with a warning that names it"  'contains "$out" "carry no major bump" && contains "$out" "fix(gu br)!: refuse more (#43)"'
  check "  and it is listed under Breaking" 'contains "$out" "## Breaking"'
  x1="$(conf_edit x1 '{ sub(/^  X: 0/, "  X: 1"); print }')"
  printf '%s\n' '1|fix: one|bug' > "$T/gh/prs"
  out="$(relc "$x1" $FAST -n)"; rc=$?
  check "X changed to 1 -> 1.0.0"         '[ "$rc" -eq 0 ] && contains "$out" "version 1.0.0 (major)" && contains "$out" "schema: X=1"'
  x2="$(conf_edit x2 '{ sub(/^  X: 0/, "  X: 2"); print }')"
  out="$(relc "$x2" $FAST -n)"; rc=$?
  check "X two above the last tag is refused" '[ "$rc" -ne 0 ] && contains "$out" "rises one at a time"'
  check "  and nothing was tagged"        '[ "$(local_tags)" = "v0.2.0 " ]'
  # The dry runs above left notes for v1.0.0 in .git; with them, a v1.0.0 tag on
  # origin reads as an unfinished release and is resumed instead of compared.
  rm -f "$WORK"/.git/gu-release/notes-*.md
  git -C "$WORK" tag -d v0.2.0 >/dev/null; git -C "$WORK" tag -a v1.0.0 -m v1.0.0 && git -C "$WORK" push -q origin v1.0.0
  out="$(rel $FAST -n)"; rc=$?
  check "X below the last tag's major is refused" '[ "$rc" -ne 0 ] && contains "$out" "cannot go down"'

  echo "the version schema: missing X, Y and Z"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  noxyz="$(conf_edit noxyz '!/^  [XYZ]:/ { print }')"
  cp "$noxyz" "$T/noxyz.before"
  out="$(relc "$noxyz" $FAST -n)"; rc=$?
  check "no X, Y, Z and no flags: stops"  '[ "$rc" -ne 0 ] && contains "$out" "no complete release_schema"'
  check "  prints the lines to add"       'contains "$out" "X: 0" && contains "$out" "Y: auto" && contains "$out" "Z: auto"'
  check "  names the flags"               'contains "$out" "--major=N --minor=auto --patch=auto"'
  check "  edits nothing"                 'cmp -s "$noxyz" "$T/noxyz.before" && contains "$out" "Nothing was changed"'
  check "  before any gate or gh call"    '! contains "$out" "Worktree" && [ ! -s "$T/gh.calls" ]'
  check "  and nothing was tagged"        '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'
  partial="$(conf_edit partial '!/^  Z:/ { print }')"
  out="$(relc "$partial" $FAST -n)"; rc=$?
  check "X and Y without Z is also incomplete" '[ "$rc" -ne 0 ] && contains "$out" "no complete release_schema" && contains "$out" "Z: auto"'
  check "  and does not repeat X"         '! contains "$out" "    X: 0       # Major"'

  echo "the version schema: --major, --minor, --patch"
  out="$(relc "$noxyz" $FAST -n --major=0 --minor=auto --patch=auto)"; rc=$?
  check "the three flags stand in for a missing schema" '[ "$rc" -eq 0 ] && contains "$out" "version 0.1.0 (first release)" && contains "$out" "schema: X=0"'
  check "  and say they came from the flags" 'contains "$out" "--major=0"'
  out="$(relc "$noxyz" $FAST -n --major 0 --minor auto --patch auto)"; rc=$?
  check "the space-separated form works too" '[ "$rc" -eq 0 ] && contains "$out" "version 0.1.0 (first release)"'
  out="$(rel $FAST -n --major=0 --minor=auto)"; rc=$?
  check "--major and --minor without --patch: bad usage (exit 2)" '[ "$rc" -eq 2 ] && contains "$out" "go together"'
  out="$(rel $FAST -n --major=0)"; rc=$?
  check "--major alone: bad usage (exit 2)" '[ "$rc" -eq 2 ] && contains "$out" "go together"'
  out="$(rel $FAST -n --patch=auto)"; rc=$?
  check "--patch alone: bad usage (exit 2)" '[ "$rc" -eq 2 ]'
  out="$(rel $FAST -n --major=x --minor=auto --patch=auto)"; rc=$?
  check "--major=x: bad usage (exit 2)"   '[ "$rc" -eq 2 ] && contains "$out" "whole number"'
  out="$(rel $FAST -n --major=01 --minor=auto --patch=auto)"; rc=$?
  check "--major=01: bad usage (exit 2)"  '[ "$rc" -eq 2 ]'
  out="$(rel $FAST -n --major=0 --minor=3 --patch=auto)"; rc=$?
  check "--minor=3: bad usage, only auto (exit 2)" '[ "$rc" -eq 2 ] && contains "$out" "only auto"'
  out="$(rel $FAST -n --major=0 --minor=auto --patch=manual)"; rc=$?
  check "--patch=manual: bad usage (exit 2)" '[ "$rc" -eq 2 ]'
  out="$(rel $FAST -n --major)"; rc=$?
  check "--major with no value: bad usage (exit 2)" '[ "$rc" -eq 2 ]'
  git -C "$WORK" tag -a v0.2.0 -m v0.2.0 && git -C "$WORK" push -q origin v0.2.0
  out="$(rel $FAST -n --major=1 --minor=auto --patch=auto)"; rc=$?
  check "the flags win over the file: --major=1 on v0.2.0 -> 1.0.0" \
        '[ "$rc" -eq 0 ] && contains "$out" "version 1.0.0 (major)" && contains "$out" "schema: X=1"'
  out="$(rel $FAST -n --major=2 --minor=auto --patch=auto)"; rc=$?
  check "a wrong X in the flags is refused (two above the last tag)" \
        '[ "$rc" -ne 0 ] && contains "$out" "--major=2" && contains "$out" "rises one at a time"'
  check "  and nothing was tagged"        '[ "$(local_tags)" = "v0.2.0 " ] && [ "$(remote_tags)" = "v0.2.0 " ]'
  rm -f "$WORK"/.git/gu-release/notes-*.md
  git -C "$WORK" tag -d v0.2.0 >/dev/null; git -C "$WORK" push -q origin :refs/tags/v0.2.0
  git -C "$WORK" tag -a v1.0.0 -m v1.0.0 && git -C "$WORK" push -q origin v1.0.0
  out="$(rel $FAST -n --major=0 --minor=auto --patch=auto)"; rc=$?
  check "a wrong X in the flags is refused (below the last tag)" \
        '[ "$rc" -ne 0 ] && contains "$out" "cannot go down"'

  echo "--version and the major"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST -n --version 1.0.0)"; rc=$?
  check "--version with another major than X: refused (first release)" \
        '[ "$rc" -ne 0 ] && contains "$out" "has major 1, but the major is 0" && contains "$out" "release_schema.X"'
  check "  and it names the way through"  'contains "$out" "--major=1 --minor=auto --patch=auto"'
  out="$(rel $FAST -n --version 0.4.0)"; rc=$?
  check "--version with the right major is accepted" '[ "$rc" -eq 0 ] && contains "$out" "version 0.4.0 (you asked for it)"'
  out="$(rel $FAST -n --version 1.0.0 $MAJOR1)"; rc=$?
  check "--version 1.0.0 with --major=1 is accepted" '[ "$rc" -eq 0 ] && contains "$out" "version 1.0.0 (you asked for it)"'
  git -C "$WORK" tag -a v0.2.0 -m v0.2.0 && git -C "$WORK" push -q origin v0.2.0
  out="$(rel $FAST -n --version 1.0.0)"; rc=$?
  check "--version 1.0.0 on v0.2.0 with X 0: refused" '[ "$rc" -ne 0 ] && contains "$out" "has major 1, but the major is 0"'
  out="$(relc "$x1" $FAST -n --version 0.2.5)"; rc=$?
  check "--version 0.2.5 with X 1: refused" '[ "$rc" -ne 0 ] && contains "$out" "has major 0, but the major is 1"'
  out="$(relc "$x1" $FAST -n --version 1.0.0)"; rc=$?
  check "--version 1.0.0 with X 1 on v0.2.0 is accepted" '[ "$rc" -eq 0 ] && contains "$out" "version 1.0.0 (you asked for it)"'

  echo "release.yaml layout"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  nodirs="$(conf_edit nodirs '!/^release_dirs:/ { print }')"
  out="$(relc "$nodirs" $FAST -n)"; rc=$?
  check "a missing release_dirs is refused" '[ "$rc" -ne 0 ] && contains "$out" "has no release_dirs" && contains "$out" "release_dirs: \".\""'
  subdirs="$(conf_edit subdirs '/^release_dirs:/ { print "release_dirs: \"./scripts\""; next } { print }')"
  out="$(relc "$subdirs" $FAST -n)"; rc=$?
  check "release_dirs other than . is refused" '[ "$rc" -ne 0 ] && contains "$out" "sub-directory releases are not implemented yet"'
  oldprefix="$(conf_edit oldprefix '/^release_schema:/ { print "tag_prefix: v" } { print }')"
  out="$(relc "$oldprefix" $FAST -n)"; rc=$?
  check "a top-level tag_prefix is refused" '[ "$rc" -ne 0 ] && contains "$out" "moved to release_schema.tag_prefix"'
  check "  before any gate"               '[ ! -s "$T/gh.calls" ]'
  oldfirst="$(conf_edit oldfirst '/^release_schema:/ { print "first_version: 0.1.0" } { print }')"
  out="$(relc "$oldfirst" $FAST -n)"; rc=$?
  check "a leftover first_version only warns" '[ "$rc" -eq 0 ] && contains "$out" "first_version is ignored"'
  check "  and the release goes on, at 0.1.0 (X is 0)" 'contains "$out" "version 0.1.0 (first release)"'
  notag="$(conf_edit notag '!/^  tag_prefix:/ { print }')"
  out="$(relc "$notag" $FAST -n)"; rc=$?
  check "release_schema without tag_prefix is refused" '[ "$rc" -ne 0 ] && contains "$out" "release_schema.tag_prefix"'
  relprefix="$(conf_edit relprefix '/^  tag_prefix:/ { print "  tag_prefix: release-"; next } { print }')"
  out="$(relc "$relprefix" $FAST -n)"; rc=$?
  check "the prefix comes from release_schema.tag_prefix" '[ "$rc" -eq 0 ] && contains "$out" "release-0.1.0"'
  out="$(rel --list-config)"
  check "--list-config shows the schema"  'contains "$out" "release_schema.X" && contains "$out" "release_dirs"'

  echo "the notes are grouped"
  printf '%s\n' '1|feat!: break it|' '2|feat: add it|' '3|fix: mend it|' '4|chore: tidy|' > "$T/gh/prs"
  out="$(rel $FAST -n)"
  check "all four groups, in order"       '[ "$(printf "%s\n" "$out" | grep -oE "^## (Breaking|Features|Fixes|Other)$" | tr "\n" " ")" = "## Breaking ## Features ## Fixes ## Other " ]'
  check "a pull request number is carried" 'contains "$out" "(#1)"'
  : > "$T/gh/prs"
  out="$(rel $FAST -n)"
  check "with no pull requests it falls back to commit subjects" \
        'contains "$out" "falling back to commit subjects" && contains "$out" "## Other"'

  echo "a dry run changes nothing"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST -n)"; rc=$?
  check "exit 0"                          '[ "$rc" -eq 0 ]'
  check "it prints the git tag it would make" 'contains "$out" "[dry-run] git tag -a"'
  check "no tag here or on origin"        '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'
  check "no release was created"          '! called "release create"'

  echo "-y alone stops at the push; the tag is local and reversible"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST)"; rc=$?
  check "exit 0"                          '[ "$rc" -eq 0 ]'
  check "the annotated tag exists here"   '[ "$(local_tags)" = "v0.1.0 " ] && [ "$(git -C "$WORK" cat-file -t refs/tags/v0.1.0)" = tag ]'
  check "but not on origin"               '[ -z "$(remote_tags)" ]'
  check "and no release"                  '! called "release create"'
  check "it names the resume command"     'contains "$out" "./create_release.sh --version v0.1.0"'
  check "and how to abandon it"           'contains "$out" "git tag -d v0.1.0"'
  check "the notes are kept inside .git"  '[ -s "$WORK/.git/gu-release/notes-v0.1.0.md" ]'

  echo "re-running resumes at the push, and --allow-push finishes it"
  out="$(rel $FAST)"; rc=$?
  check "it notices the unfinished release" 'contains "$out" "stopped before the push"'
  check "and still does not push without --allow-push" '[ -z "$(remote_tags)" ]'
  out="$(rel $FAST --allow-push)"; rc=$?
  check "exit 0"                          '[ "$rc" -eq 0 ]'
  check "the tag is on origin"            '[ "$(remote_tags)" = "v0.1.0 " ]'
  check "the release was created"         'called "release create v0.1.0"'
  check "it prints where it was published" 'contains "$out" "https://github.com/fixture-owner/fixture-repo/releases/tag/v0.1.0"'
  check "and the release is in the release log" 'grep -q "RELEASE fixture-owner/fixture-repo v0.1.0" "$RELEASE_LOG"'

  echo "a second run is a no-op, not a second release"
  : > "$T/gh.calls"
  out="$(rel $FAST --version v0.1.0)"; rc=$?
  check "exit 0"                          '[ "$rc" -eq 0 ]'
  check "it says it is already released"  'contains "$out" "already released"'
  check "and created nothing"             '! called "release create"'

  echo "the tag is pushed but the release failed: only the release step re-runs"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  : > "$T/gh/releases"
  echo fail > "$T/gh/fail"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "the run fails at the release step" '[ "$rc" -ne 0 ] && contains "$out" "is pushed, but the release was not created"'
  check "the tag is on origin all the same" '[ "$(remote_tags)" = "v0.1.0 " ]'
  : > "$T/gh/fail"
  : > "$T/gh.calls"
  : > "$T/gh/runs"              # no CI answer at all: the gates must not run again
  out="$(rel $FAST)"; rc=$?
  check "the re-run finishes it"          '[ "$rc" -eq 0 ] && called "release create v0.1.0"'
  check "it says what it is resuming"     'contains "$out" "stopped before publishing"'
  check "the CI gate was not consulted"   '! called "run list"'
  check "and nothing re-tagged"           '[ "$(remote_tags)" = "v0.1.0 " ]'

  # The notes in .git are the only evidence that THIS machine left a release
  # unfinished, so removing them removes the auto-resume signal: a tag on origin
  # with no release is otherwise just a tag somebody made. Naming the version is
  # then how you say so, and the notes are rebuilt over what the TAG describes
  # rather than over everything merged up to the current tip.
  : > "$T/gh/releases"
  rm -f "$WORK/.git/gu-release/notes-v0.1.0.md"
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  : > "$T/gh.calls"
  out="$(rel $FAST)"; rc=$?
  check "with no notes there is nothing to resume automatically" \
        '[ "$rc" -ne 0 ] && ! contains "$out" "stopped before publishing"'
  check "and no release was created behind your back" '! called "release create"'
  : > "$T/gh.calls"
  out="$(rel $FAST --version v0.1.0)"; rc=$?
  check "naming the version resumes it and rebuilds the notes" \
        '[ "$rc" -eq 0 ] && [ -s "$WORK/.git/gu-release/notes-v0.1.0.md" ]'
  check "still only the release step"     'called "release create v0.1.0" && ! called "run list"'
  check "and nothing re-tagged"           '[ "$(remote_tags)" = "v0.1.0 " ]'

  echo "the release tarball"
  # The tarball is built from the tag after it is pushed, into dist/. It is local
  # only, the same tag always gives the same bytes, and a failure leaves no
  # partial file under the final name.
  SHA_CMD="shasum -a 256"; command -v shasum >/dev/null 2>&1 || SHA_CMD="sha256sum"
  # tar_files TARBALL -> its files, the top folder stripped, one per line, sorted
  # by byte: a UTF-8 locale would put docs/ before LICENSE, and the hand-written
  # lists below would then match on one machine and not on another.
  tar_files() { tar -tzf "$1" | sed 's|^[^/]*/||' | grep -v '^$' | grep -v '/$' | LC_ALL=C sort; }
  tree_files() { git -C "$WORK" ls-tree -r --name-only "$1" | LC_ALL=C sort; }
  # dist/ must be ignored: an unignored dist/ would make the clean-tree gate
  # refuse the NEXT release, long after the build that caused it.
  check "dist/ is git-ignored here"       '( cd "$REPO" && git check-ignore -q dist/x.tar.gz )'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST --allow-push)"; rc=$?
  TB="$WORK/dist/fixture-repo-0.1.0.tar.gz"
  check "a release builds the tarball"    '[ "$rc" -eq 0 ] && [ -s "$TB" ] && contains "$out" "built "'
  check "and its checksum file"           '[ -s "$TB.sha256" ]'
  check "the tarball is a step after the push and before the release" \
        'echo "$out" | awk '"'"'/pushed v0.1.0/ { p = NR } /Tarball/ { t = NR } /GitHub release/ { g = NR } END { exit !(p && t > p && g > t) }'"'"
  check "every entry sits under fixture-repo-0.1.0/" '! tar -tzf "$TB" | grep -v "^fixture-repo-0.1.0/"'
  check "its files are exactly the tag's tree" \
        '[ -n "$(tree_files v0.1.0)" ] && [ "$(tar_files "$TB")" = "$(tree_files v0.1.0)" ]'
  check "the checksum verifies"           '( cd "$WORK/dist" && $SHA_CMD -c fixture-repo-0.1.0.tar.gz.sha256 >/dev/null 2>&1 )'
  check "the checksum names the file, not a path or a temporary name" \
        '[ "$(awk "{ print \$2 }" "$TB.sha256")" = fixture-repo-0.1.0.tar.gz ]'
  check "no temporary file is left in dist/" '[ -z "$(ls -A "$WORK/dist" | grep "tmp")" ]'
  check "the GitHub release does not carry it" '! called "tar.gz" && called "release create v0.1.0"'
  check "the build left the tree clean (dist/ is ignored)" '[ -z "$(git -C "$WORK" status --porcelain)" ]'

  # Same tag, same bytes: rebuilt over the existing pair, and rebuilt from nothing.
  cp "$TB" "$T/first.tar.gz"; cp "$TB.sha256" "$T/first.sha256"
  sleep 1                    # a clock in the gzip header would show now
  ( cd "$WORK" && source "$REPO/lib/common.bash" && source "$REPO/lib/release-tarball.bash" && DRY=0 \
    release_tarball_build v0.1.0 fixture-repo-0.1.0 "$WORK/dist" . ) >/dev/null 2>&1; rc=$?
  check "a rebuild over the existing files succeeds" '[ "$rc" -eq 0 ]'
  check "and gives identical bytes"       'cmp -s "$TB" "$T/first.tar.gz" && cmp -s "$TB.sha256" "$T/first.sha256"'
  rm -rf "$WORK/dist"
  ( cd "$WORK" && source "$REPO/lib/common.bash" && source "$REPO/lib/release-tarball.bash" && DRY=0 \
    release_tarball_build v0.1.0 fixture-repo-0.1.0 "$WORK/dist" . ) >/dev/null 2>&1
  check "a rebuild from nothing gives identical bytes too" \
        'cmp -s "$TB" "$T/first.tar.gz" && cmp -s "$TB.sha256" "$T/first.sha256"'
  # A path list narrows the archive, which is what a manifest will use.
  ( cd "$WORK" && source "$REPO/lib/common.bash" && source "$REPO/lib/release-tarball.bash" && DRY=0 \
    release_tarball_build v0.1.0 narrow "$T/narrow" docs LICENSE ) >/dev/null 2>&1
  check "a path list holds only those paths" \
        '[ -n "$(tar_files "$T/narrow/narrow.tar.gz")" ] && ! tar_files "$T/narrow/narrow.tar.gz" | grep -vE "^(docs/|LICENSE$)"'
  ( cd "$WORK" && source "$REPO/lib/common.bash" && source "$REPO/lib/release-tarball.bash" && DRY=0 \
    release_tarball_build v9.9.9 nothing "$T/missing" . ) >/dev/null 2>&1; rc=$?
  check "an unknown tag fails and keeps nothing" \
        '[ "$rc" -ne 0 ] && [ ! -e "$T/missing/nothing.tar.gz" ] && [ ! -e "$T/missing/nothing.tar.gz.sha256" ] && [ -z "$(ls -A "$T/missing")" ]'

  echo "a dry run builds no tarball"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST -n)"; rc=$?
  check "it prints the archive command"   '[ "$rc" -eq 0 ] && contains "$out" "[dry-run] git archive --format=tar --prefix=fixture-repo-0.1.0/ v0.1.0"'
  check "and the checksum command"        'contains "$out" "tar.gz.sha256"'
  check "and creates no dist/"            '[ ! -e "$WORK/dist" ]'

  echo "the tarball fails after the push"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  # An unwritable dist/ directory (ignored, so the tree gate still passes; a plain
  # FILE named dist would not be: the ignore rule "dist/" matches directories).
  mkdir "$WORK/dist"; chmod 555 "$WORK/dist"
  if [ -w "$WORK/dist" ]; then
    echo "  skip  this user can write to a mode 555 directory (root?), so the failure cannot be staged"
  else
    out="$(rel $FAST --allow-push)"; rc=$?
    check "the run fails and says the tag is pushed" \
          '[ "$rc" -ne 0 ] && contains "$out" "is pushed, but the tarball was not built"'
    check "it names the re-run and the by-hand command" \
          'contains "$out" "./create_release.sh --version v0.1.0" && contains "$out" "git archive --format=tar --prefix=fixture-repo-0.1.0/ v0.1.0"'
    check "the tag is on origin all the same" '[ "$(remote_tags)" = "v0.1.0 " ]'
    check "no GitHub release was created"   '! called "release create"'
    check "no partial file is left under the final name" '[ -z "$(ls -A "$WORK/dist")" ]'
    chmod 755 "$WORK/dist"
    out="$(rel $FAST)"; rc=$?
    check "the re-run builds the tarball and creates the release" \
          '[ "$rc" -eq 0 ] && [ -s "$WORK/dist/fixture-repo-0.1.0.tar.gz" ] && called "release create v0.1.0"'
    check "and nothing re-tagged"           '[ "$(remote_tags)" = "v0.1.0 " ]'
  fi
  chmod 755 "$WORK/dist" 2>/dev/null

  echo "--tag-only still builds the tarball"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST --allow-push --tag-only)"; rc=$?
  check "the tarball is built"            '[ "$rc" -eq 0 ] && [ -s "$WORK/dist/fixture-repo-0.1.0.tar.gz" ]'
  check "and there is no GitHub release"  '! called "release create"'

  echo "a tarball manifest names the package and its files"
  # add_manifest LINE...: a manifest and the release.yaml key, committed and pushed
  add_manifest() {
    mkdir -p "$WORK/pack" && printf '%s\n' "$@" > "$WORK/pack/m.yaml" || return 1
    printf '  tarball_manifest: pack/m.yaml\n' >> "$WORK/release.yaml"
    push_here "a tarball manifest"
  }
  fresh || exit 1
  add_manifest 'name: kit' 'files:' '  - LICENSE' '  - docs/release.md'; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST -n)"; rc=$?
  check "a dry run shows the manifest's name and files" \
        '[ "$rc" -eq 0 ] && contains "$out" "--prefix=kit-0.1.0/ v0.1.0 -- LICENSE docs/release.md" && [ ! -e "$WORK/dist" ]'
  out="$(rel $FAST --allow-push)"; rc=$?
  check "the release builds the tarball under the manifest's name" \
        '[ "$rc" -eq 0 ] && [ -s "$WORK/dist/kit-0.1.0.tar.gz" ] && [ ! -e "$WORK/dist/fixture-repo-0.1.0.tar.gz" ]'
  check "with the listed files and no others" \
        '[ "$(tar_files "$WORK/dist/kit-0.1.0.tar.gz")" = "$(printf "LICENSE\ndocs/release.md")" ]'

  # A manifest that cannot be used is found before anything exists, not after the
  # tag is public.
  fresh || exit 1
  add_manifest 'name: kit' 'files:' '  - LICENSE' '  - not-there.txt'; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "a listed file that is missing stops the release" \
        '[ "$rc" -ne 0 ] && contains "$out" "\"not-there.txt\" is not a file in HEAD" && contains "$out" "Nothing was created"'
  check "with no tag, here or on origin" \
        '[ -z "$(git -C "$WORK" tag)" ] && [ -z "$(remote_tags)" ] && ! called "release create"'

  fresh || exit 1
  printf '  tarball_manifest: ../outside.yaml\n' >> "$WORK/release.yaml"
  push_here "a manifest outside the repo"; green
  out="$(rel $FAST -n)"; rc=$?
  check "a manifest path out of the repo is refused" \
        '[ "$rc" -ne 0 ] && contains "$out" "release.tarball_manifest" && contains "$out" "is not allowed"'

fi

if run_half 2; then
  echo "a published tag is never moved"
  fresh || exit 1; green
  # Origin gets a v0.1.0 of its own, at a commit this clone does not have, and
  # the clone makes its own v0.1.0 at a different one. Pushed from a second
  # clone, never from the pristine origin: that one is the template every other
  # check is rebuilt from and nothing may write to it after the setup above.
  git clone -q "$BARE" "$T/other"
  (
    cd "$T/other" || exit 1
    printf 'x\n' >> README.md
    git commit -q -am "another commit"
    git tag -a v0.1.0 -m "origin's v0.1.0"
    git push -q origin v0.1.0
  )
  git -C "$WORK" tag -a v0.1.0 -m "a different v0.1.0"
  out="$(rel $FAST --version v0.1.0)"; rc=$?
  check "a local tag that disagrees with origin is refused" \
        '[ "$rc" -ne 0 ] && contains "$out" "A published tag is never moved"'
  check "and it gives the one safe fix"   'contains "$out" "git tag -d v0.1.0 && git fetch --tags origin"'
  check "the local tag was not touched"   '[ -n "$(git -C "$WORK" rev-parse -q --verify refs/tags/v0.1.0)" ]'

  echo "a release whose tag was deleted is a question for a person"
  fresh || exit 1; green
  printf 'v0.9.0\n' > "$T/gh/releases"
  out="$(rel $FAST --version v0.9.0)"; rc=$?
  check "refused"                         '[ "$rc" -ne 0 ] && contains "$out" "no such tag on origin"'
  check "and no tag was created to fit it" '[ -z "$(local_tags)" ]'
  : > "$T/gh/releases"

  echo "the tests gate names the check that failed"
  # This gate is what keeps the lint gate honest, and it is the gate that
  # actually refused a release in CI - so it needs a check of its own. The
  # planted guard test prints its FAIL line and then 25 passing ones, so a
  # `tail -20` of its output cannot show the failure: that is exactly how the
  # real refusal arrived, as "a test failed" with twenty ok lines under it.
  fresh || exit 1
  cat > "$WORK/tests/guard-planted.sh" <<'DRIFT'
#!/usr/bin/env bash
# A guard test that fails on purpose. The filler pushes the FAIL line out of
# any tail window, so this proves the gate reports WHICH check failed.
set -uo pipefail
echo "  FAIL the planted check"
i=1
while [ "$i" -le 25 ]; do echo "  ok   filler $i"; i=$((i + 1)); done
echo "passed: 25   failed: 1"
exit 1
DRIFT
  chmod +x "$WORK/tests/guard-planted.sh"
  # release.guards names the script; release.yaml's last section is release:
  printf '  guards:\n    - tests/guard-planted.sh\n' >> "$WORK/release.yaml"
  push_here "a guard test that fails on purpose"
  green
  out="$(rel $FAST)"; rc=$?
  check "a failing guard test refuses the release" \
        '[ "$rc" -ne 0 ] && contains "$out" "guard-planted.sh failed"'
  check "the error names the failing check, not just that one failed" \
        'contains "$out" "the planted check"'
  check "and it says the gate refused"    'contains "$out" "fix it before tagging"'
  check "and nothing was tagged"          '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'

  # A release exports RELEASE_CONF for its own config reader, and the tests gate
  # must not hand it on: the release tests would then read the config being
  # released, whose absolute gh paths bypass the fake gh. BU is handed on, on
  # purpose: it pins the tests to the checkout under release.
  echo "the tests gate keeps the release's config to itself"
  fresh || exit 1
  cat > "$WORK/tests/guard-env.sh" <<'PROBE'
#!/usr/bin/env bash
printf 'RELEASE_CONF=%s\nBU=%s\n' "${RELEASE_CONF-unset}" "${BU-unset}" > "$GH_HOME/guard.env"
PROBE
  chmod +x "$WORK/tests/guard-env.sh"
  printf '  guards:\n    - tests/guard-env.sh\n' >> "$WORK/release.yaml"
  push_here "a guard that records what it was handed"
  green
  out="$(rel $FAST -n)"; rc=$?
  check "the gate passes"                 '[ "$rc" -eq 0 ]'
  check "a test does not inherit RELEASE_CONF" 'grep -qx "RELEASE_CONF=unset" "$T/gh/guard.env"'
  check "and BU names the checkout under release" 'grep -qx "BU=$WORK" "$T/gh/guard.env"'

  echo "release.maintainers: only a listed login may release"
  fresh || exit 1
  printf '  maintainers:\n    - Release-Maintainer\n' >> "$WORK/release.yaml"
  push_here "a maintainer list"
  green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST -n)"; rc=$?
  check "a listed login passes, whatever its case" '[ "$rc" -eq 0 ] && contains "$out" "is a release maintainer"'
  printf 'someone-else\n' > "$T/gh/login"
  out="$(rel $FAST)"; rc=$?
  check "another login is refused"       '[ "$rc" -ne 0 ] && contains "$out" "may not release"'
  check "and nothing was created"        '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ] && ! called "pr create"'
  printf 'user\n' > "$T/gh/api-fail"
  out="$(rel $FAST)"; rc=$?
  check "a login gh cannot tell is refused" '[ "$rc" -ne 0 ] && contains "$out" "cannot ask GitHub who you are"'

  echo "release.macos_checks: the release waits for them on this machine"
  fresh || exit 1
  printf '#!/bin/sh\n[ ! -e "$GH_HOME/mac-fails" ]\n' > "$WORK/scripts/stub-mac-check.sh"
  chmod +x "$WORK/scripts/stub-mac-check.sh"
  printf '  macos_checks:\n    - scripts/stub-mac-check.sh\n' >> "$WORK/release.yaml"
  push_here "a macOS check"
  green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  printf '#!/bin/sh\necho Darwin\n' > "$T/bin/uname"; chmod +x "$T/bin/uname"
  : > "$T/gh/mac-fails"
  out="$(rel $FAST)"; rc=$?
  check "a failing macOS check refuses the release" '[ "$rc" -ne 0 ] && contains "$out" "macOS checks did not pass"'
  check "and nothing was created"        '[ -z "$(local_tags)" ] && ! called "pr create"'
  out="$(rel $FAST -n)"; rc=$?
  check "a dry run lists them and runs none" '[ "$rc" -eq 0 ] && contains "$out" "[dry-run] macOS check: scripts/stub-mac-check.sh"'
  rm "$T/gh/mac-fails"
  printf '#!/bin/sh\necho Linux\n' > "$T/bin/uname"
  out="$(rel $FAST)"; rc=$?
  check "releasing from Linux is refused" '[ "$rc" -ne 0 ] && contains "$out" "need macOS"'
  printf '#!/bin/sh\necho Darwin\n' > "$T/bin/uname"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "passing checks let the release through" '[ "$rc" -eq 0 ] && contains "$(remote_tags)" "v"'
  check "and the merge commit needs no second run" 'contains "$out" "carried over from"'
  rm -f "$T/bin/uname" "$T/gh/mac-fails"

  echo "the lint gate is real"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  # Two things about this check, both learned from it failing on CI's macOS leg
  # while passing on Ubuntu and on a developer's Mac.
  #
  # First, what gate_lint actually does without shellcheck: it refuses to run at
  # all ("shellcheck is not installed"). shellcheck ships in the Ubuntu runner
  # image and not in the macOS one, and the test job installs it for neither, so
  # on macOS the gate never reached this file and the assertion below -- that the
  # refusal NAMES the file -- could not hold. ci.yml now installs shellcheck in
  # the test job too; this check still states both outcomes, so it stays honest
  # on a machine that has no shellcheck instead of failing there.
  #
  # Second, the planted error has to be one EVERY bash refuses. The first version
  # was `if [ -z "$x" ; then :; fi`, which bash 4+ rejects and the bash 3.2 that
  # macOS ships parses quite happily, so `bash -n` alone would not have caught it
  # there. An unterminated `if` is refused by bash 3.2, by bash 5 and by the
  # linter alike, so whichever half of the gate does the work, it fails.
  printf '#!/usr/bin/env bash\nif [ -z "$x" ]; then :\n' > "$WORK/scripts/broken-on-purpose.sh"
  chmod +x "$WORK/scripts/broken-on-purpose.sh"
  push_here "a file that cannot parse"
  green
  out="$(rel -y --skip-readme --skip-ci)"; rc=$?
  if command -v shellcheck >/dev/null 2>&1; then
      check "a file bash cannot parse is refused" \
            '[ "$rc" -ne 0 ] && contains "$out" "broken-on-purpose.sh"'
  else
      check "with no shellcheck, the lint gate refuses to run rather than half-run" \
            '[ "$rc" -ne 0 ] && contains "$out" "shellcheck is not installed"'
  fi
  check "and nothing was tagged"          '[ -z "$(local_tags)" ]'

  echo "the pull request record query"
  if ! command -v jq >/dev/null 2>&1; then
      echo "  skip  jq is not installed"
  else
      sample='{"number":27,"title":"feat: open a release pull request","state":"MERGED","baseRefName":"main","url":"https://example.invalid/pull/27","mergedAt":"2026-01-02T00:00:00Z","labels":[{"name":"feature"}],"body":"hello\nworld"}'
      got="$(
          # shellcheck source=../lib/release-pr.bash
          source "$REPO/lib/release-pr.bash"
          printf '%s\n' "$sample" | jq -er "$(release_pr_record_jq)" 2>&1
      )"
      rc=$?
      out="$got"
      num="${got%%$'\037'*}"
      check "the record starts with the number, not an index of it" \
            '[ "$rc" -eq 0 ] && [ "$num" = 27 ]'
      check "and the title is read off the object" \
            'contains "$got" "feat: open a release pull request"'
  fi

  echo "the release pull request"
  fresh || exit 1; green
  mkdir -p "$T/gh/body"
  printf '%s\n' '## Summary' '- Add the installer.' > "$T/gh/body/26"
  printf '26|feat: install the skills|\n' > "$T/gh/prs"
  out="$(rel $FAST -n)"; rc=$?
  check "dry-run exits 0"                 '[ "$rc" -eq 0 ]'
  check "the changelog names the pull request, its link and its date" \
        'contains "$out" "feat: install the skills #26 https://example.invalid/pull/26 2026-01-02"'
  check "and copies the Summary"         'contains "$out" "Add the installer."'
  check "under Features"                  'contains "$out" "### Features"'

  printf '  changelog_descriptions: false\n' >> "$WORK/release.yaml"
  push_here "titles only"; green
  out="$(rel $FAST -n)"; rc=$?
  check "changelog_descriptions: false keeps the titles" \
        '[ "$rc" -eq 0 ] && contains "$out" "feat: install the skills #26 https://example.invalid/pull/26 2026-01-02"'
  check "and leaves the description out"  '! contains "$out" "Add the installer."'
  sed 's/changelog_descriptions: false/changelog_descriptions: maybe/' "$WORK/release.yaml" > "$T/release.yaml" \
      && cp "$T/release.yaml" "$WORK/release.yaml"
  push_here "bad setting"; green
  out="$(rel $FAST -n)"; rc=$?
  check "a value that is not true or false is refused" \
        '[ "$rc" -ne 0 ] && contains "$out" "release.changelog_descriptions must be true or false"'
  check "dry-run does not open a pull request" '! called "pr create"'
  check "and does not push a release branch" \
        '! git ls-remote --heads "$BARE" | grep "refs/heads/release/" >/dev/null'

  fresh || exit 1; green
  git -C "$WORK" tag -a v1.2.3 -m v1.2.3 && git -C "$WORK" push -q origin v1.2.3
  printf '%s\n' '31|feat: later|' '8|fix: chosen|' > "$T/gh/prs"
  out="$(rel $FAST -n --pr 8 $MAJOR1)"
  check "--pr uses only the named pull request" 'contains "$out" "version 1.2.4 (patch)"'
  out="$(rel $FAST -n --pr 99 $MAJOR1)"; rc=$?
  check "an unknown pull request is refused" '[ "$rc" -ne 0 ] && contains "$out" "cannot read pull request #99"'
  check "and nothing was tagged for it"    '[ "$(local_tags)" = "v1.2.3 " ]'

  fresh || exit 1; green
  git -C "$WORK" tag -a v1.2.3 -m v1.2.3 && git -C "$WORK" push -q origin v1.2.3
  printf '%s\n' '31|fix: later|' '30|Release v1.2.3|' '9|feat: earlier|' > "$T/gh/prs"
  out="$(rel $FAST -n $MAJOR1)"
  check "pull requests before the last release pull request are not in this one" \
        'contains "$out" "version 1.2.4 (patch)"'
  printf '%s\n' '31|fix: later|' '30|Release v9.9.9|' > "$T/gh/prs"
  out="$(rel $FAST -n $MAJOR1)"; rc=$?
  check "a release pull request that disagrees with the tag is refused" \
        '[ "$rc" -ne 0 ] && contains "$out" "name different versions"'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  printf '%s\t%s\t%s\n' \
    "secret and PII scan" "COMPLETED" "SUCCESS" \
    "shell syntax and shellcheck" "COMPLETED" "SUCCESS" \
    "tests (ubuntu-latest)" "COMPLETED" "SUCCESS" \
    "cli package (ubuntu-latest)" "COMPLETED" "SUCCESS" > "$T/gh/checks.next"
  printf '%s\t%s\t%s\n' \
    "secret and PII scan" "IN_PROGRESS" "-" \
    "shell syntax and shellcheck" "COMPLETED" "SUCCESS" \
    "tests (ubuntu-latest)" "COMPLETED" "SUCCESS" \
    "cli package (ubuntu-latest)" "COMPLETED" "SUCCESS" > "$T/gh/checks"
  forget_calls
  out="$(rel_wait 60 1 -y --skip-lint --skip-readme)"; rc=$?
  check "it waits until the checks finish" \
        '[ "$rc" -eq 0 ] && contains "$out" "waiting for checks" && [ "$(call_count "statusCheckRollup")" -ge 2 ]'
  check "and then merges"                 'called "pr merge"'
  check "one pull request, titled Release v0.1.0" \
        'contains "$out" "PR #101: Release v0.1.0" && [ "$(call_count "pr create")" -eq 1 ]'
  check "the merge commit carries the changelog" \
        'git -C "$WORK" grep -q "^## v0.1.0$" v0.1.0 -- CHANGELOG.md'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  printf '%s\t%s\t%s\n' \
    "secret and PII scan" "COMPLETED" "FAILURE" \
    "shell syntax and shellcheck" "COMPLETED" "SUCCESS" \
    "tests (ubuntu-latest)" "COMPLETED" "SUCCESS" \
    "cli package (ubuntu-latest)" "COMPLETED" "SUCCESS" > "$T/gh/checks"
  out="$(rel $FAST)"; rc=$?
  check "a failed check stops the release" \
        '[ "$rc" -ne 0 ] && contains "$out" "concluded FAILURE"'
  check "and does not merge or tag"      '! called "pr merge" && [ -z "$(local_tags)" ]'
  forget_calls
  printf '%s\t%s\t%s\n' \
    "secret and PII scan" "COMPLETED" "SUCCESS" \
    "shell syntax and shellcheck" "COMPLETED" "SUCCESS" \
    "tests (ubuntu-latest)" "COMPLETED" "SUCCESS" \
    "cli package (ubuntu-latest)" "COMPLETED" "SUCCESS" > "$T/gh/checks"
  out="$(rel $FAST)"; rc=$?
  check "a re-run merges the open pull request instead of opening another" \
        '[ "$rc" -eq 0 ] && ! called "pr create" && called "pr merge"'

  echo "the checks the merge waits for are the ones the default branch requires"
  # checks_file FILE ROW...: "name<TAB>status<TAB>conclusion" rows from triples.
  checks_file() { local f="$1"; shift; printf '%s\t%s\t%s\n' "$@" > "$f"; }
  four_green=(
    "secret and PII scan" "COMPLETED" "SUCCESS"
    "shell syntax and shellcheck" "COMPLETED" "SUCCESS"
    "tests (ubuntu-latest)" "COMPLETED" "SUCCESS"
    "cli package (ubuntu-latest)" "COMPLETED" "SUCCESS" )

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  printf 'plugin install (ubuntu-latest)\n' >> "$T/gh/required"
  checks_file "$T/gh/checks" "${four_green[@]}"
  checks_file "$T/gh/checks.next" "${four_green[@]}" "plugin install (ubuntu-latest)" "COMPLETED" "SUCCESS"
  out="$(rel_wait 60 1 -y --skip-lint --skip-readme)"; rc=$?
  check "a required check that is not reported yet is waited for" \
        '[ "$rc" -eq 0 ] && contains "$out" "waiting for checks" && called "pr merge"'
  check "the required list is asked of GitHub for the default branch" \
        'called "rules/branches/main"'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  printf 'plugin install (ubuntu-latest)\n' >> "$T/gh/required"
  checks_file "$T/gh/checks" "${four_green[@]}" "plugin install (ubuntu-latest)" "COMPLETED" "FAILURE"
  out="$(rel $FAST)"; rc=$?
  check "a failed required check beyond the first four stops the release" \
        '[ "$rc" -ne 0 ] && contains "$out" "plugin install (ubuntu-latest) concluded FAILURE" && ! called "pr merge"'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  : > "$T/gh/required"
  checks_file "$T/gh/checks" "build" "IN_PROGRESS" "-" "docs" "COMPLETED" "SKIPPED"
  checks_file "$T/gh/checks.next" "build" "COMPLETED" "SUCCESS" "docs" "COMPLETED" "SKIPPED"
  out="$(rel_wait 60 1 -y --skip-lint --skip-readme)"; rc=$?
  check "with no required check, every reported check is waited for" \
        '[ "$rc" -eq 0 ] && contains "$out" "no ruleset on main requires a check" && contains "$out" "waiting for checks" && called "pr merge"'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  : > "$T/gh/required"
  checks_file "$T/gh/checks" "build" "COMPLETED" "FAILURE"
  out="$(rel $FAST)"; rc=$?
  check "and a failed one stops the release" \
        '[ "$rc" -ne 0 ] && contains "$out" "build concluded FAILURE" && ! called "pr merge"'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  printf 'rules/branches' > "$T/gh/api-fail"
  out="$(rel $FAST)"; rc=$?
  check "when GitHub cannot say what is required, nothing is merged or tagged" \
        '[ "$rc" -ne 0 ] && contains "$out" "cannot read which checks" && ! called "pr merge" && [ -z "$(local_tags)" ]'
  rm -f "$T/gh/api-fail"
  out="$(rel $FAST)"; rc=$?
  check "and a re-run finishes the same pull request" \
        '[ "$rc" -eq 0 ] && called "pr merge"'

  if command -v jq >/dev/null 2>&1; then
    # shellcheck source=../lib/release-pr.bash
    out="$(. "$REPO/lib/release-pr.bash" && printf '%s' '{"statusCheckRollup":[
        {"name":"build","status":"IN_PROGRESS","conclusion":""},
        {"context":"ci/external","state":"SUCCESS"},
        {"context":"ci/slow","state":"PENDING"}]}' | jq -r "$(release_pr_rollup_jq)")"
    check "a commit status is read by its context and state" \
          '[ "$out" = "$(printf "build\tIN_PROGRESS\t\nci/external\tCOMPLETED\tSUCCESS\nci/slow\tIN_PROGRESS\tPENDING")" ]'
  fi

  echo "a git that will not run stops the release early, and a merged release resumes"
  # On macOS /usr/bin/git is a stub, and after an Xcode update it exits 69 until
  # the license is accepted. `have git` still finds it, so the script used to get
  # as far as merging the pull request before the first git call failed, leaving
  # the pull request merged and nothing tagged.
  #
  # STUBGIT is a wrapper on PATH in front of the real git. It passes everything
  # through except what the environment tells it to break:
  #   STUB_GIT_FAIL_VERSION_FROM=N   `git --version` fails (exit 69, the Xcode
  #                                  message) from its Nth call on; 1 = always
  #   STUB_GIT_FAIL_AFTER_MERGE=1    `git checkout` fails once the fake gh has
  #                                  logged a `pr merge`
  # Only `git --version` is counted, and only the script's own git check asks it.
  STUBGIT="$T/stubgit"
  REAL_GIT="$(command -v git)"
  mkdir -p "$STUBGIT"
  cat > "$STUBGIT/git" <<STUB_EOF
#!/usr/bin/env bash
xcode_says() {
  printf '%s\n' 'Agreeing to the Xcode license requires admin privileges, please run "sudo xcodebuild -license" and then retry this command.' >&2
  exit 69
}
if [ "\${1:-}" = --version ]; then
  n=\$(( \$(cat "\$STUB_GIT_COUNT" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "\$STUB_GIT_COUNT"
  [ -n "\${STUB_GIT_FAIL_VERSION_FROM:-}" ] && [ "\$n" -ge "\$STUB_GIT_FAIL_VERSION_FROM" ] && xcode_says
fi
if [ "\${STUB_GIT_FAIL_AFTER_MERGE:-}" = 1 ] && [ "\${1:-}" = checkout ] && grep -q 'pr merge' "\$GH_HOME/../gh.calls" 2>/dev/null; then
  xcode_says
fi
exec "$REAL_GIT" "\$@"
STUB_EOF
  chmod +x "$STUBGIT/git"
  export STUB_GIT_COUNT="$T/stubgit.count"
  # rel_stub "VAR=value ..." flags...: one run with the stub git in front
  rel_stub() {
    local e="$1"; shift
    : > "$STUB_GIT_COUNT"
    # shellcheck disable=SC2086  # $e is a list of VAR=value words on purpose
    ( cd "$WORK" && env $e PATH="$STUBGIT:$PATH" ./create_release.sh "$@" ) 2>&1
  }

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel_stub STUB_GIT_FAIL_VERSION_FROM=1 $FAST)"; rc=$?
  check "git that cannot run stops at the preflight" '[ "$rc" -ne 0 ] && contains "$out" "no release backend can run"'
  check "with git's own message, not a guess"     'contains "$out" "Agreeing to the Xcode license" && contains "$out" "exit 69"'
  check "and it does not call this a missing repository" '! contains "$out" "not a git repository"'
  check "it points at Homebrew git and the license" 'contains "$out" "brew install git" && contains "$out" "xcodebuild -license accept"'
  check "it names the line that called die, not the helper" '! contains "$out" "common.bash"'
  check "it said nothing was changed"            'contains "$out" "Nothing was created, changed or merged"'
  check "it never logged in to GitHub or touched a pull request" '! called "auth" && ! called "pr "'
  check "and nothing was branched or tagged"     '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ] && [ -z "$(git -C "$WORK" branch --list "release/*")" ]'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel_stub STUB_GIT_FAIL_VERSION_FROM=2 $FAST)"; rc=$?
  check "git that breaks while the script waits stops before the merge" \
        '[ "$rc" -ne 0 ] && contains "$out" "no release backend can run" && contains "$out" "PR #101 is open and was NOT merged"'
  check "the pull request was opened and is still open" 'called "pr create" && ! called "pr merge"'
  check "nothing was tagged"                      '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'
  check "and re-running with a working git merges it" \
        'out="$(rel $FAST)"; rc=$?; [ "$rc" -eq 0 ] && called "pr merge" && [ "$(call_count "pr create")" -eq 1 ]'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel_stub STUB_GIT_FAIL_AFTER_MERGE=1 $FAST)"; rc=$?
  check "git that breaks after the merge stops there"  '[ "$rc" -ne 0 ] && called "pr merge" && contains "$out" "cannot switch back to main"'
  check "and says the pull request IS merged"     'contains "$out" "PR #101 IS MERGED" && contains "$out" "Nothing is tagged"'
  check "and how to resume"                       'contains "$out" "./create_release.sh --version v0.1.0"'
  check "nothing is tagged anywhere"              '[ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'
  check "the checkout is left on the release branch" '[ "$(git -C "$WORK" rev-parse --abbrev-ref HEAD)" = release/v0.1.0 ]'

  echo "RESUME=merged goes back to the default branch itself"
  printf 'edit\n' >> "$WORK/README.md"
  out="$(rel $FAST)"; rc=$?
  check "a dirty tree is refused"                 '[ "$rc" -ne 0 ] && contains "$out" "the working tree is not clean" && contains "$out" "README.md"'
  check "and nothing was switched, tagged or lost" \
        '[ "$(git -C "$WORK" rev-parse --abbrev-ref HEAD)" = release/v0.1.0 ] && grep -q "^edit$" "$WORK/README.md" && [ -z "$(local_tags)" ]'
  git -C "$WORK" checkout -q -- README.md
  out="$(rel $FAST)"; rc=$?
  check "from the release branch it switches to main, tags, and stops at the push" \
        '[ "$rc" -eq 0 ] && contains "$out" "is merged, but nothing is tagged" && [ "$(git -C "$WORK" rev-parse --abbrev-ref HEAD)" = main ] && [ "$(local_tags)" = "v0.1.0 " ]'
  check "the tag is the merge commit"             '[ "$(git -C "$WORK" rev-parse "v0.1.0^{commit}")" = "$(git -C "$WORK" rev-parse origin/main)" ]'
  check "it did not open another pull request or merge again" '[ "$(call_count "pr create")" -eq 1 ] && [ "$(call_count "pr merge")" -eq 1 ]'
  out="$(rel $FAST --allow-push)"; rc=$?
  check "and --allow-push finishes it"            '[ "$rc" -eq 0 ] && [ "$(remote_tags)" = "v0.1.0 " ] && called "release create v0.1.0"'

  echo "the script never forces anything"
  # Comment lines are excluded: the header explains what the script will not do,
  # and naming those flags there is the documentation, not a use of them.
  code_of() { grep -vE '^[[:space:]]*#' "$1"; }
  check "no --force, --admin, --no-verify, reset --hard, tag -f or push -f" \
        '! code_of "$REPO/create_release.sh" | grep -nE -- "--force|--admin|--no-verify|reset --hard|tag -f|push -f|push --delete"'

  # The regression guard for the gate above. A fake gh answers whatever it is
  # asked, so no amount of fixture can catch the gate asking GitHub a question
  # whose answer is stale -- only the shape of the call can be checked here.
  check "the CI lookup is not branch-filtered" \
        '[ "$(code_of "$REPO/create_release.sh" | grep -cE -- "run list.*--branch")" -eq 0 ]'
  check "it matches the branch in the filter instead" \
        '[ "$(code_of "$REPO/create_release.sh" | grep -c -- "headBranch")" -gt 0 ]'
  check "and it asks the commit when the list is empty" \
        '[ "$(code_of "$REPO/create_release.sh" | grep -c -- "check-suites")" -gt 0 ]'
  check "and no flag can turn the secret scan off" \
        '! code_of "$REPO/create_release.sh" | grep -nE -- "--skip-scan|skip_scan|SKIP_SCAN"'

  echo "the version files are written into the release commit"
  # The fixture's release.yaml names no version files. Here it names both, and the
  # files hold an older version than the one about to be released.
  set_versions() { # set_versions VERSION: both files at VERSION, plus the keys in release.yaml
    printf '%s\n' "$1" > "$WORK/plugins/gu/VERSION"
    sed -E "s/^([[:space:]]*\"version\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")/\1$1\2/" \
        "$WORK/plugins/gu/.claude-plugin/plugin.json" > "$T/plugin.json.new" && cat "$T/plugin.json.new" > "$WORK/plugins/gu/.claude-plugin/plugin.json"
    printf '  version_file: plugins/gu/VERSION\n  version_json: plugins/gu/.claude-plugin/plugin.json\n' >> "$WORK/release.yaml"
  }
  origin_file() { git --git-dir="$BARE" show "$1:$2" 2>/dev/null; }
  fresh || exit 1; green
  set_versions 0.0.9
  push_here "versions at 0.0.9"; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST -n)"; rc=$?
  check "a dry run says which files it would write" \
        '[ "$rc" -eq 0 ] && contains "$out" "write 0.1.0 into: plugins/gu/VERSION plugins/gu/.claude-plugin/plugin.json"'
  check "and writes nothing"              '[ "$(cat "$WORK/plugins/gu/VERSION")" = 0.0.9 ] && [ -z "$(git -C "$WORK" status --porcelain)" ]'
  out="$(rel $FAST --allow-push)"; rc=$?
  check "the release succeeds"            '[ "$rc" -eq 0 ] && [ "$(remote_tags)" = "v0.1.0 " ]'
  check "the release branch commit holds the new VERSION" '[ "$(origin_file release/v0.1.0 plugins/gu/VERSION)" = 0.1.0 ]'
  check "and the new plugin.json version" 'origin_file release/v0.1.0 plugins/gu/.claude-plugin/plugin.json | grep "\"version\": \"0.1.0\"" >/dev/null'
  check "and only the version line of plugin.json changed" \
        '[ "$(git --git-dir="$BARE" diff --numstat release/v0.1.0^ release/v0.1.0 -- plugins/gu/.claude-plugin/plugin.json | cut -f1,2)" = "$(printf "1\t1")" ]'
  check "and the changelog, in the same commit" \
        '[ "$(git --git-dir="$BARE" rev-list --count release/v0.1.0^..release/v0.1.0)" = 1 ] && origin_file release/v0.1.0 CHANGELOG.md | grep "^## v0.1.0$" >/dev/null'

  echo "a version file already at the new version is left alone"
  fresh || exit 1
  set_versions 0.1.0
  push_here "versions already at 0.1.0"; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "the release succeeds"            '[ "$rc" -eq 0 ] && [ "$(remote_tags)" = "v0.1.0 " ]'
  check "it says the file is already at the version" 'contains "$out" "plugins/gu/VERSION is already at 0.1.0"'
  check "only the changelog changed"      '[ "$(git --git-dir="$BARE" diff --name-only release/v0.1.0^ release/v0.1.0 | tr "\n" " ")" = "CHANGELOG.md " ]'

  echo "a bad version file stops the release before anything is created"
  fresh || exit 1
  printf '  version_file: plugins/gu/NOT-THERE\n' >> "$WORK/release.yaml"
  push_here "a version file that does not exist"; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "refused, naming the file"        '[ "$rc" -ne 0 ] && contains "$out" "plugins/gu/NOT-THERE, which is not a file"'
  check "nothing was tagged"              '[ -z "$(remote_tags)" ] && [ -z "$(local_tags)" ]'
  fresh || exit 1
  printf '  version_file: ../outside\n' >> "$WORK/release.yaml"
  push_here "a version file outside the repo"; green
  out="$(rel $FAST --allow-push)"; rc=$?
  check "a path outside the repo is refused at once" '[ "$rc" -ne 0 ] && contains "$out" "is not allowed" && ! contains "$out" "Secret and PII scan"'
  fresh || exit 1
  printf '  version_json: plugins/gu/VERSION\n' >> "$WORK/release.yaml"
  push_here "a json file with no version line"; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "a json file without exactly one version line is refused" '[ "$rc" -ne 0 ] && contains "$out" "needs exactly one" && [ -z "$(remote_tags)" ]'

  echo "release.version_json_extra: more JSON files, bumped in the same commit"
  # The fixture drops the shipped list (see tests/fixtures/release-harness.bash),
  # so every check above ran with the key absent, as releases did before it.
  check "the fixture's release.yaml has no version_json_extra list" \
        '! grep -E "^[[:space:]]*version_json_extra:" "$WORK/release.yaml" >/dev/null && ! grep -F -- "- plugins/gu-wtf/" "$WORK/release.yaml" >/dev/null'
  SECOND="plugins/second/.claude-plugin/plugin.json"
  # set_extra VERSION: a second plugin's JSON at VERSION, listed under the key.
  set_extra() {
    mkdir -p "$WORK/${SECOND%/*}"
    printf '{\n  "name": "second",\n  "version": "%s",\n  "description": "a second plugin"\n}\n' "$1" > "$WORK/$SECOND"
    printf '  version_json_extra:\n    - %s\n' "$SECOND" >> "$WORK/release.yaml"
  }
  fresh || exit 1; green
  set_versions 0.0.9
  set_extra 0.0.9
  push_here "three version files at 0.0.9"; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST -n)"; rc=$?
  check "a dry run names the extra file too" \
        '[ "$rc" -eq 0 ] && contains "$out" "write 0.1.0 into: plugins/gu/VERSION plugins/gu/.claude-plugin/plugin.json $SECOND"'
  out="$(rel $FAST --allow-push)"; rc=$?
  check "the release succeeds"            '[ "$rc" -eq 0 ] && [ "$(remote_tags)" = "v0.1.0 " ]'
  check "both JSON files hold the new version" \
        'origin_file release/v0.1.0 plugins/gu/.claude-plugin/plugin.json | grep "\"version\": \"0.1.0\"" >/dev/null && origin_file release/v0.1.0 "$SECOND" | grep "\"version\": \"0.1.0\"" >/dev/null'
  check "and VERSION"                     '[ "$(origin_file release/v0.1.0 plugins/gu/VERSION)" = 0.1.0 ]'
  check "only the version line of the extra file changed" \
        '[ "$(git --git-dir="$BARE" diff --numstat release/v0.1.0^ release/v0.1.0 -- "$SECOND" | cut -f1,2)" = "$(printf "1\t1")" ]'
  check "all of it in the one changelog commit" \
        '[ "$(git --git-dir="$BARE" rev-list --count release/v0.1.0^..release/v0.1.0)" = 1 ] && [ "$(git --git-dir="$BARE" diff --name-only release/v0.1.0^ release/v0.1.0 | LC_ALL=C sort | tr "\n" " ")" = "CHANGELOG.md plugins/gu/.claude-plugin/plugin.json plugins/gu/VERSION $SECOND " ]'

  echo "a bad release.version_json_extra stops the release before anything is created"
  fresh || exit 1
  printf '  version_json_extra:\n    - plugins/second/NOT-THERE.json\n' >> "$WORK/release.yaml"
  push_here "an extra version file that does not exist"; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "a missing extra file is refused, naming the key and the file" \
        '[ "$rc" -ne 0 ] && contains "$out" "release.version_json_extra names plugins/second/NOT-THERE.json, which is not a file"'
  check "nothing was tagged"              '[ -z "$(remote_tags)" ] && [ -z "$(local_tags)" ]'
  fresh || exit 1
  printf '  version_json_extra:\n    - plugins/../../outside.json\n' >> "$WORK/release.yaml"
  push_here "an extra version file outside the repo"; green
  out="$(rel $FAST --allow-push)"; rc=$?
  check "a path with .. is refused at once" \
        '[ "$rc" -ne 0 ] && contains "$out" "release.version_json_extra: \"plugins/../../outside.json\" is not allowed" && ! contains "$out" "Secret and PII scan"'
  fresh || exit 1
  printf '  version_json_extra:\n    - plugins/gu/VERSION\n' >> "$WORK/release.yaml"
  push_here "an extra json file with no version line"; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "an extra file without exactly one version line is refused" \
        '[ "$rc" -ne 0 ] && contains "$out" "release.version_json_extra needs exactly one" && [ -z "$(remote_tags)" ]'

  echo "the repo comes from origin or the settings, never a copy"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(env -u RELEASE_REPO bash -c 'cd "$1" && ./create_release.sh -y --skip-lint --skip-readme --no-wait-ci -n' _ "$WORK" 2>&1)"; rc=$?
  check "an origin that is not a GitHub URL is refused with the way out" \
        '[ "$rc" -ne 0 ] && contains "$out" "cannot tell which GitHub repo" && contains "$out" "RELEASE_REPO"'
  out="$(RELEASE_REPO=not-a-slug rel $FAST -n)"; rc=$?
  check "RELEASE_REPO must be OWNER/NAME" '[ "$rc" -ne 0 ] && contains "$out" "is not OWNER/NAME"'
  printf '  repo: set-owner/set-repo\n' >> "$WORK/release.yaml"
  push_here "release.repo"; green
  out="$(env -u RELEASE_REPO bash -c 'cd "$1" && ./create_release.sh -y --skip-lint --skip-readme --no-wait-ci -n' _ "$WORK" 2>&1)"; rc=$?
  check "release.repo in release.yaml names it" '[ "$rc" -eq 0 ] && contains "$out" "set-owner/set-repo, releasing from main"'
  out="$(RELEASE_REPO=env-owner/env-repo rel $FAST -n)"; rc=$?
  check "RELEASE_REPO wins over release.repo" '[ "$rc" -eq 0 ] && contains "$out" "env-owner/env-repo, releasing from main"'

  echo "release.publish_workflow: the workflow creates the release, not the script"
  with_workflow() { # WORKFLOW-FILE-NAME
    printf '  publish_workflow: %s\n' "$1" >> "$WORK/release.yaml"
    push_here "publish_workflow"; green
    printf '2|feat: a feature|\n' > "$T/gh/prs"
  }
  fresh || exit 1
  with_workflow release.yml
  out="$(rel $FAST -n)"; rc=$?
  check "a dry run says the push starts it" '[ "$rc" -eq 0 ] && contains "$out" "the pushed tag starts release.yml" && ! contains "$out" "[dry-run] gh release create"'
  out="$(rel $FAST --allow-push)"; rc=$?
  check "the tag is pushed"                '[ "$rc" -eq 0 ] && [ "$(remote_tags)" = "v0.1.0 " ]'
  check "and the script creates no release" '! called "release create"'
  check "it says who publishes, and how to watch" 'contains "$out" "release.yml publishes it" && contains "$out" "gh run list --repo"'
  check "and does not claim it is released" '! contains "$out" "pushed and released"'
  printf 'in_progress\t-\thttps://example.invalid/run/9\t9\n' > "$T/gh/publish-run"
  out="$(rel $FAST)"; rc=$?
  check "a re-run finds the run and leaves it to it" '[ "$rc" -eq 0 ] && contains "$out" "has not published it" && contains "$out" "gh run watch 9" && ! called "release create"'
  printf 'completed\tfailure\thttps://example.invalid/run/9\t9\n' > "$T/gh/publish-run"
  out="$(rel $FAST)"; rc=$?
  check "a failed run fails the script, with the way to re-run it" '[ "$rc" -eq 1 ] && contains "$out" "gh run rerun 9 --failed" && ! called "release create"'
  printf 'v0.1.0\n' > "$T/gh/releases"; printf 'v0.1.0\n' > "$T/gh/drafts"
  out="$(rel $FAST --version v0.1.0)"; rc=$?
  check "a draft the run left behind is not a release" '[ "$rc" -eq 1 ] && ! contains "$out" "already released"'
  rm -f "$T/gh/drafts"
  out="$(rel $FAST --version v0.1.0)"; rc=$?
  check "a published one is"               '[ "$rc" -eq 0 ] && contains "$out" "already released"'

  fresh || exit 1
  with_workflow release.yml
  out="$(rel $FAST --tag-only --allow-push)"; rc=$?
  check "--tag-only is refused, because the tag would be released anyway" \
        '[ "$rc" -eq 2 ] && contains "$out" "--tag-only cannot stop" && [ -z "$(remote_tags)$(local_tags)" ]'
  fresh || exit 1
  with_workflow not-there.yml
  out="$(rel $FAST --allow-push)"; rc=$?
  check "a workflow that is not there is refused before anything" \
        '[ "$rc" -ne 0 ] && contains "$out" "not-there.yml, which is not in this checkout" && [ -z "$(remote_tags)$(local_tags)" ] && ! called "pr create"'
  fresh || exit 1
  with_workflow ../ci.yml
  out="$(rel $FAST --allow-push)"; rc=$?
  check "and a path is not a workflow name" '[ "$rc" -ne 0 ] && contains "$out" "file name in .github/workflows/" && [ -z "$(remote_tags)$(local_tags)" ]'

  echo "ci_reuse_pr_run: the release pull request run can gate the merge commit"
  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  : > "$T/gh/no-merge-run"
  printf 'success\n' > "$T/gh/pr-run"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "identical trees and a green PR run: the release proceeds" \
        '[ "$rc" -eq 0 ] && contains "$out" "same tree as" && [ "$(remote_tags)" = "v0.1.0 " ]'
  check "and the accepted run is in the release log" \
        'grep -q "CI reuse PR #" "$RELEASE_LOG"'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  : > "$T/gh/no-merge-run"
  printf 'success\n' > "$T/gh/pr-run"
  : > "$T/gh/main-moves"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "a different tree does not take the PR run" \
        '[ "$rc" -ne 0 ] && ! contains "$out" "same tree as" && [ -z "$(remote_tags)" ]'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  : > "$T/gh/no-merge-run"
  printf 'failure\n' > "$T/gh/pr-run"
  out="$(rel $FAST --allow-push)"; rc=$?
  check "a red PR run does not gate the merge" \
        '[ "$rc" -ne 0 ] && ! contains "$out" "same tree as" && [ -z "$(remote_tags)" ]'

  fresh || exit 1; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  : > "$T/gh/no-merge-run"
  printf 'success\n' > "$T/gh/pr-run"
  off="$(conf_edit reuse_off '/^  ci_reuse_pr_run:/ { print "  ci_reuse_pr_run: false"; next } { print }')"
  out="$(relc "$off" $FAST --allow-push)"; rc=$?
  check "the key off still waits for the run on main" \
        '[ "$rc" -ne 0 ] && ! contains "$out" "same tree as" && [ -z "$(remote_tags)" ]'
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
