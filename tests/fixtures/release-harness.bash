# shellcheck shell=bash
# -----------------------------------------------------------------------------
# File: tests/fixtures/release-harness.bash
# Description: the fixture create_release.sh is tested against
# -----------------------------------------------------------------------------
# Sourced by tests/test-create-release.sh and tests/test-release-backends.sh, so
# both build the same world and cannot disagree about it: a throwaway HOME, a
# local bare origin with a clone of it, a fake gh on PATH (tests/fixtures/fake-gh)
# and check(), plus the helpers that drive and inspect a run. The caller sets
# `set -uo pipefail` and the shellcheck directive for check(), and ends with
# `echo "$pass passed, $fail failed"; [ "$fail" -eq 0 ]`.
#
# The fixture is this checkout committed into a repo whose origin is local, with
# release.yaml's release_backend block taken out: the shipped block names
# /opt/homebrew/bin/gh and the like, which on a developer's Mac would find the
# real gh in front of the fake. A release.yaml with no block behaves as a
# release did before backends existed, which is what the gate tests want.
# tests/test-release-backends.sh writes its own block.
# -----------------------------------------------------------------------------
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/create-release-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

# A release run exports RELEASE_CONF, and --local-tests starts the release tests
# from one. The fixture reads its own release.yaml, never the one being
# released. Checks that need another config set it per run (rel_wait, relc).
unset RELEASE_CONF

export HOME="$T/home"
export GIT_CONFIG_NOSYSTEM=1
export GIT_TERMINAL_PROMPT=0
export RELEASE_LOG="$T/release.log"
# The fixture origin is a local path, so the repo to release is named here.
export RELEASE_REPO="fixture-owner/fixture-repo"
mkdir -p "$HOME"
git config --global user.name  "release tests"
git config --global user.email "tests@release.invalid"   # env-scan:ignore - .invalid is reserved and unroutable
git config --global init.defaultBranch main
git config --global advice.detachedHead false

pass=0
fail=0
check() {
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else
    echo "  FAIL $1"; fail=$((fail + 1))
    # A bare FAIL name is not diagnosable. Every condition here reads $out,
    # the captured output of the run under test, and that output is the only
    # record of WHICH gate refused and why - so a failure that reproduces
    # only in CI used to cost a full round trip to learn nothing. Print it.
    if [ -n "${out:-}" ]; then
      echo "       --- the run said (rc=${rc:-n/a}), last 40 lines ---"
      printf '%s\n' "$out" | tail -40 | sed 's/^/       | /'
      echo "       --- end ---"
    fi
  fi
}
contains() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

# ---- the fake gh ------------------------------------------------------------
# It answers the four things create_release.sh asks of gh, logs every call to
# $T/gh.calls, and reads its answers from files the checks rewrite:
#   $T/gh/runs      workflow<TAB>sha<TAB>status<TAB>conclusion<TAB>url
#   $T/gh/runs.next one scripted transition: after a `run list` is answered it
#                   replaces $T/gh/runs, so a test can say "this run is going,
#                   and green the next time you look" and watch the gate wait
#   $T/gh/prs       number|title|labels    (what `gh pr list --jq` prints)
#   $T/gh/releases  one tag per line
#   $T/gh/drafts    the tags of those that are drafts
#   $T/gh/publish-run  what `gh run list --workflow` prints:
#                   status<TAB>conclusion<TAB>url<TAB>id
#   $T/gh/fail      non-empty: `release create` fails
mkdir -p "$T/bin" "$T/gh"
: > "$T/gh/runs"; : > "$T/gh/prs"; : > "$T/gh/releases"; : > "$T/gh/fail"; : > "$T/gh/suites"; : > "$T/gh.calls"
cp "$REPO/tests/fixtures/fake-gh" "$T/bin/gh"
chmod +x "$T/bin/gh"
export GH_HOME="$T/gh"
# The real git by absolute path, for the fake gh and for tests that put a git of
# their own in front of it on PATH.
REAL_GIT="$(command -v git)"; export REAL_GIT
export RELEASE_ORIGIN="$T/origin.git"
export PATH="$T/bin:$PATH"

# ---- the fixture repo -------------------------------------------------------
# This checkout, tracked and untracked-but-not-ignored, committed into a repo
# with a local bare origin. The script under test is the copy in there, so
# `cd "$_REL_DIR"` lands in the fixture and not in the real repo.
PRISTINE="$T/pristine.git"
BARE="$T/origin.git"
git init -q --bare "$PRISTINE"
# SEED exists only to build the pristine origin below, and is not used again.
SEED="$T/seed"
mkdir -p "$SEED"
( cd "$REPO" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf - ) \
    | tar -xf - -C "$SEED" || { echo "could not copy the checkout into the fixture" >&2; exit 1; }
# The fixture starts with no releases of its own. This repo's CHANGELOG.md gains
# a "## vX.Y.Z" section with each release, and a fixture release of that version
# would find its section already written.
printf '# Changelog\n' > "$SEED/CHANGELOG.md" || { echo "could not reset the fixture changelog" >&2; exit 1; }
# Without the release_backend block (see the header), without the version file
# keys, the version_json_extra list with its items, and the tarball manifest key
# (a check that wants them adds them), without
# the maintainers and macos_checks lists (a check that wants them adds them;
# the real macOS checks would run this suite inside itself), without
# publish_workflow (so the script creates the release unless a check says a
# workflow does), without changelog_descriptions (so the changelog has the
# default form), and with the aside list the aside checks use. The release: section is the last in the file.
awk '/^release_backend:/ { skip = 1; next } skip && /^release:/ { skip = 0 } !skip' "$SEED/release.yaml" \
    | awk '/^  (version_json_extra|maintainers|macos_checks):/ { drop = 1; next } drop && /^    - / { next } { drop = 0; print }' \
    | grep -v -E '^  (version_file|version_json|tarball_manifest|publish_workflow|changelog_descriptions):' > "$SEED/release.yaml.tmp" \
    && printf '  aside:\n    - .local-tool\n    - local-tool.lock\n' >> "$SEED/release.yaml.tmp" \
    && sed 's/^  ci_reuse_pr_run: .*/  ci_reuse_pr_run: true/' "$SEED/release.yaml.tmp" > "$SEED/release.yaml" || { echo "could not prepare release.yaml for the fixture" >&2; exit 1; }
(
  cd "$SEED" || exit 1
  git init -q .
  git add -A && git commit -q -m "the fixture repo"
  git remote add origin "$PRISTINE"
  git push -q origin main
) || { echo "could not build the fixture origin" >&2; exit 1; }

WORK=""
# fresh: a brand-new origin copied from the pristine one, and a clone of it on
# main, in sync, with origin/HEAD set so the script can work out the default
# branch. The origin is rebuilt every time on purpose: a tag pushed by one
# check would otherwise still be there for the next one, and most of these
# checks are about what the script does when a tag does or does not exist.
fresh() {
  rm -rf "$BARE" "$T/work" "$T/other"
  cp -R "$PRISTINE" "$BARE" || return 1
  git clone -q "$BARE" "$T/work" || return 1
  WORK="$T/work"
  git -C "$WORK" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  : > "$T/gh.calls"; : > "$T/gh/runs"; : > "$T/gh/releases"; : > "$T/gh/fail"; : > "$T/gh/suites"
  rm -f "$T/gh/runs.next"      # no scripted transition unless a check queues one
  rm -f "$T/gh/no-merge-run" "$T/gh/pr-run" "$T/gh/main-moves"
  rm -f "$T/gh/publish-run" "$T/gh/drafts"
  : > "$T/gh/prs"      # reset like the rest: a section must say what merged
  : > "$T/gh/open"; : > "$T/gh/created"
  rm -rf "$T/gh/body"; mkdir -p "$T/gh/body"
  rm -f "$T/gh/checks.next" "$T/gh/api-fail" "$T/gh/login"
  printf '%s\n' \
    "secret and PII scan" \
    "shell syntax and shellcheck" \
    "tests (ubuntu-latest)" \
    "cli package (ubuntu-latest)" > "$T/gh/required"
  printf '%s\n' \
    "secret and PII scan	COMPLETED	SUCCESS" \
    "shell syntax and shellcheck	COMPLETED	SUCCESS" \
    "tests (ubuntu-latest)	COMPLETED	SUCCESS" \
    "cli package (ubuntu-latest)	COMPLETED	SUCCESS" > "$T/gh/checks"
}
# push_here: commit everything in the clone and push, so it stays in sync
push_here() { ( cd "$WORK" && git add -A && git commit -q -m "$1" && git push -q origin main ); }
# green: tell the fake that CI passed for whatever main is at now
green() {
  printf 'ci\t%s\tcompleted\tsuccess\thttps://example.invalid/run/1\n' \
      "$(git -C "$WORK" rev-parse HEAD)" > "$T/gh/runs"
}
rel() { ( cd "$WORK" && ./create_release.sh "$@" ) 2>&1; }
# rel_wait: the same run, but reading a release.yaml whose ci wait budget is
# seconds instead of half an hour. The waiting checks below are about the loop,
# not about the shipped budget, and a suite must not sleep for minutes.
#   $1 ci_wait_seconds, $2 ci_poll_seconds, then the flags
rel_wait() {
  local w="$1" p="$2"; shift 2
  sed -e "s/^  ci_wait_seconds: .*/  ci_wait_seconds: $w/" \
      -e "s/^  ci_poll_seconds: .*/  ci_poll_seconds: $p/" \
      "$WORK/release.yaml" > "$T/wait.yaml" || return 1
  ( cd "$WORK" && RELEASE_CONF="$T/wait.yaml" ./create_release.sh "$@" ) 2>&1
}
# relc FILE ARGS...: the same run, reading the release.yaml at FILE instead of
# the committed one. How the schema checks below change ONE thing in the real
# file without a commit, which the worktree gate would refuse.
relc() {
  local c="$1"; shift
  ( cd "$WORK" && RELEASE_CONF="$c" ./create_release.sh "$@" ) 2>&1
}
# conf_edit NAME AWK_PROGRAM: write $T/NAME.yaml, the committed release.yaml
# passed through AWK_PROGRAM; echo the path.
conf_edit() {
  awk "$2" "$WORK/release.yaml" > "$T/$1.yaml" && printf '%s' "$T/$1.yaml"
}
# Whole-schema flags for a repo whose last tag is v1.x: X is the major of the
# last tag, and release.yaml says 0.
MAJOR1="--major=1 --minor=auto --patch=auto"
# The two gates this test is not about: shellcheck over ~180 files is slow and
# the lint job already runs it, and `gu readme` is a docs heuristic. --no-wait-ci
# keeps every check that hands the gate an unfinished run honest about what it
# is testing: the refusal, not the half-hour wait that now precedes it.
FAST="-y --skip-lint --skip-readme --no-wait-ci"
local_tags()  { git -C "$WORK" tag --list | tr '\n' ' '; }
remote_tags() { git ls-remote --tags "$BARE" | awk '{print $2}' | sed 's|refs/tags/||' | grep -v '\^{}' | tr '\n' ' '; }
called() { grep -q -- "$1" "$T/gh.calls"; }
call_count() { grep -c -- "$1" "$T/gh.calls" | tr -d ' '; }
# forget_calls: empty the gh log without rebuilding the fixture, so a check can
# count what ONE run asked of gh. A check that counts and forgets nothing
# counts every earlier run in the section too.
forget_calls() { : > "$T/gh.calls"; }
