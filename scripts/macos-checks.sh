#!/usr/bin/env bash
# =============================================================================
# File:        scripts/macos-checks.sh
# =============================================================================
#
# DESCRIPTION: Run the macOS checks on this Mac. CI runs on Linux only, so these
#   are the only macOS tests there are. create_release.sh runs this before it
#   releases; a maintainer can run it at any time, for example to check that a
#   new machine is set up. The list is release.macos_checks in release.yaml.
#
# USAGE:
#   scripts/macos-checks.sh             # run what has not passed for this tree
#   scripts/macos-checks.sh --fresh     # run every check again
#   scripts/macos-checks.sh --list      # print the checks, run nothing
#   scripts/macos-checks.sh -h | --help
#
# REQUIRES: macOS, git, and what the listed checks need. For this repo:
#   shellcheck, zsh, jq, Homebrew, the claude CLI, and python3 3.11+ with
#   pyyaml, pytest and ruff.
#
# EXIT CODES:
#   0 - Every check passed, or there is no list
#   1 - A check failed, or the run was refused (the reason is printed)
#   2 - Bad usage
#
# STATE: <git common dir>/gu-release/macos-passed holds one "TREE<TAB>CHECK"
#   line per check that passed on a clean tree, and macos-<n>.log beside it the
#   output of each check. Only this script writes them. To roll back, delete
#   the file, or pass --fresh.
#
# FAILURE MODES: every check runs even after one fails, so one run reports them
#   all. After Ctrl-C, a kill or a power cut, a re-run skips what already passed
#   for the same tree and runs the rest. With uncommitted changes to tracked
#   files nothing is skipped or recorded, because no tree names what was tested.
#   The checks themselves clean up after themselves; see
#   scripts/test-formula.sh for what an interrupted formula test leaves.
#
# =============================================================================
set -uo pipefail

_SELF="${BASH_SOURCE[0]}"
REPO="$(cd "$(dirname "$_SELF")/.." && pwd)" || exit 1
# shellcheck source=../lib/common.bash
source "$REPO/lib/common.bash"
# shellcheck source=../lib/release-conf.bash
source "$REPO/lib/release-conf.bash"
handle_help "$@"

FRESH=0
LIST=0
while [ $# -gt 0 ]; do
    case "$1" in
        --fresh)   FRESH=1 ;;
        --list)    LIST=1 ;;
        -h|--help) show_help; exit 0 ;;
        *)         err "unknown argument: $1"; printf 'Try: scripts/macos-checks.sh --help\n' >&2; exit 2 ;;
    esac
    shift
done

CHECKS="$(release_conf_macos_checks)" || exit 1
if [ -z "$CHECKS" ]; then
    info "release.macos_checks is empty: there is nothing to run"
    exit 0
fi
if [ "$LIST" -eq 1 ]; then
    printf '%s\n' "$CHECKS"
    exit 0
fi
[ "$(uname -s)" = Darwin ] \
    || die "the macOS checks need macOS, and this is $(uname -s). Release from a Mac."

cd "$REPO" || die "cannot enter $REPO"
STATE="$(git rev-parse --git-common-dir)" || die "$REPO is not a git checkout"
STATE="$(cd "$STATE" && pwd)/gu-release"
mkdir -p "$STATE" || die "cannot create $STATE"
PASSED="$STATE/macos-passed"

TREE=""
dirty="$(git status --porcelain --untracked-files=no)" || die "git status failed"
if [ -z "$dirty" ]; then
    TREE="$(git rev-parse 'HEAD^{tree}')" || die "cannot read the tree of HEAD"
else
    warn "tracked files have uncommitted changes: every check runs, and no pass is recorded"
fi

n=0
failed=""
while IFS= read -r line; do
    n=$((n + 1))
    if [ "$FRESH" -eq 0 ] && [ -n "$TREE" ] && grep -qxF "$TREE	$line" "$PASSED" 2>/dev/null; then
        ok "$line (passed earlier for this tree)"
        continue
    fi
    read -r -a cmd <<< "$line"
    if [ ! -x "$REPO/${cmd[0]}" ]; then
        err "$line: ${cmd[0]} is missing or not executable"
        failed="$failed
  $line"
        continue
    fi
    log="$STATE/macos-$n.log"
    info "running $line"
    # The checks make throwaway commits and tags. A signing setting in this
    # user's git config must not apply to them: it can prompt or fail. It is
    # turned off through the environment, for the checks only, with the variable
    # `git -c` itself uses: a test that sets GIT_CONFIG_COUNT keeps it off.
    # CI=true, as on a runner: a test that would skip for a missing tool fails
    # instead. The release settings of this run are not handed on, so a release
    # test reads its own fixture. stdin is closed so no check eats the caller's.
    if env -u RELEASE_CONF -u RELEASE_REPO -u RELEASE_BRANCH -u ASSUME_YES \
            CI=true BU="$REPO" \
            GIT_CONFIG_PARAMETERS="'commit.gpgsign=false' 'tag.gpgsign=false'" \
            "$REPO/${cmd[0]}" "${cmd[@]:1}" </dev/null >"$log" 2>&1; then
        ok "$line"
        if [ -n "$TREE" ]; then
            printf '%s\t%s\n' "$TREE" "$line" >> "$PASSED" || warn "could not record the pass in $PASSED"
        fi
    else
        err "$line failed. The whole output: $log"
        grep -nE 'FAIL|FAILED' "$log" | awk 'NR <= 10' | sed 's/^/       /' >&2
        tail -20 "$log" | sed 's/^/       /' >&2
        failed="$failed
  $line"
    fi
done <<< "$CHECKS"

if [ -n "$failed" ]; then
    die "macOS checks failed:$failed
Fix them and run this again; what passed for this tree is not run twice."
fi
ok "all $n macOS checks passed"
