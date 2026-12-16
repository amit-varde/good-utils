#!/usr/bin/env bash
# =============================================================================
# File:        scripts/test-formula.sh
# =============================================================================
#
# DESCRIPTION: Test the Homebrew formula before any release exists. It builds the
#   command-line tarball of a commit, renders packaging/homebrew/gu.rb.tmpl with
#   a file:// address of that tarball into a temporary local tap, then runs
#     brew style, brew audit --strict
#     brew install --build-from-source
#     brew test
#   and runs gu and every linked tool through Homebrew's bin directory. What it
#   installed is uninstalled again, also when a step fails.
#
# USAGE:
#   scripts/test-formula.sh                       # test HEAD
#   scripts/test-formula.sh --ref v0.1.0
#   scripts/test-formula.sh --allow-upgrades
#   scripts/test-formula.sh -h | --help
#
# OPTIONS:
#   --ref REF          The tag or commit to package (default HEAD). Uncommitted
#                      changes to packaged files are not in the tarball.
#   --allow-upgrades   Go on when an installed dependency (git, gh or one of
#                      theirs) is outdated. Homebrew upgrades it during the
#                      install, and this script cannot undo that. For CI
#                      runners and other throwaway machines.
#
# REQUIRES: Homebrew (macOS or Linux), git.
#
# EXIT CODES:
#   0 - The formula passed and everything it installed was removed
#   1 - A check or a step failed, or the run was refused (the reason is printed)
#   2 - Bad usage
#
# WHAT IT CHANGES, AND PUTS BACK:
#   * a tap gu-local/formula-test, removed afterwards
#   * the formula gu from that tap, uninstalled afterwards
#   * dependencies that were not installed before, uninstalled afterwards.
#     Homebrew's autoremove is off, so nothing that was there before goes
#   * trust for that one formula, where Homebrew has `brew trust`, withdrawn
#     afterwards
#   It never touches a formula named gu that it did not install: with one
#   already installed it refuses before changing anything. Homebrew's developer
#   mode is not switched on. On a machine that has never run a developer
#   command, Homebrew installs its own style-checking gems first; they stay.
#
# FAILURE MODES:
#   A failed step, Ctrl-C and SIGTERM all run the cleanup. After a kill -9 or a
#   power cut the temporary tap is still there, holding the list of what was
#   installed before: the next run reads it and removes the leftovers first. By
#   hand:
#     brew uninstall --formula gu && brew untap gu-local/formula-test
#   Homebrew's own logs (brew --cache and its Logs directory) are left.
#
# OTHER:
#   State: the temporary tap (with its state file) and a temp directory.
#
# =============================================================================
set -uo pipefail

_SELF="${BASH_SOURCE[0]}"
REPO="$(cd "$(dirname "$_SELF")/.." && pwd)" || exit 1
# shellcheck source=../lib/common.bash
source "$REPO/lib/common.bash"
handle_help "$@"

usage_err() { err "$*"; printf 'Try: scripts/test-formula.sh --help\n' >&2; exit 2; }

REF=HEAD
ALLOW_UPGRADES=0
while [ $# -gt 0 ]; do
    case "$1" in
        --ref)            [ $# -gt 1 ] || usage_err "--ref needs a tag or a commit"; REF="$2"; shift ;;
        --ref=*)          REF="${1#--ref=}" ;;
        --allow-upgrades) ALLOW_UPGRADES=1 ;;
        -h|--help)        show_help; exit 0 ;;
        *)                usage_err "unknown argument: $1" ;;
    esac
    shift
done

command -v brew >/dev/null 2>&1 || die "Homebrew (brew) is not on PATH"

# Nothing but what the test asks for: no self-update, no cleanup of other kegs,
# no upgrade of other formulae that depend on a dependency, no analytics.
export HOMEBREW_NO_ANALYTICS=1
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1
# Without this, `brew uninstall` also removes every other unused dependency on
# the machine, including ones that were there long before this test.
export HOMEBREW_NO_AUTOREMOVE=1
export HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1
export HOMEBREW_NO_ENV_HINTS=1
# tap-new, style, audit and test are developer commands. The first one run
# without this turns Homebrew's developer mode on for good, which also moves
# `brew update` to the main branch. Set here, it lasts for this run only.
export HOMEBREW_DEVELOPER=1

TAP=gu-local/formula-test
FORMULA="$TAP/gu"
BREW_REPO="$(brew --repository)" || die "brew --repository failed"
BREW_PREFIX="$(brew --prefix)" || die "brew --prefix failed"
CELLAR="$(brew --cellar)" || die "brew --cellar failed"
TAP_DIR="$BREW_REPO/Library/Taps/gu-local/homebrew-formula-test"
# Written once the guard below has passed: the formulae installed before the run.
STATE="$TAP_DIR/installed-before.txt"
WORK_DIR=""

installed_formulae() { brew list --formula -1 2>/dev/null | LC_ALL=C sort; }

# gu_keg_is_ours -> 0 when no receipt says the installed gu came from elsewhere.
# Only asked when $STATE exists, so no gu was installed when the run began; a
# keg without a receipt is a half-finished install of that run.
gu_keg_is_ours() {
    local receipt
    for receipt in "$CELLAR"/gu/*/INSTALL_RECEIPT.json; do
        [ -f "$receipt" ] || continue
        grep -E "\"tap\": *\"$TAP\"" "$receipt" >/dev/null || return 1
    done
    return 0
}

# Remove what a run added. Safe to call twice, and on a half-finished run.
cleanup() {
    local rc=0 dep deps="" added cached
    [ -d "$TAP_DIR" ] || return 0
    if [ -f "$STATE" ]; then
        if [ -f "$TAP_DIR/Formula/gu.rb" ]; then
            deps="$(brew deps --formula "$FORMULA" 2>/dev/null)"
            cached="$(brew --cache --build-from-source "$FORMULA" 2>/dev/null)"
            [ -z "${cached:-}" ] || rm -f "$cached"
        fi
        if [ -d "$CELLAR/gu" ]; then
            if gu_keg_is_ours; then
                info "uninstalling gu"
                brew uninstall --formula --force gu || { err "could not uninstall gu"; rc=1; }
            else
                warn "a gu that this test did not install is present; it is left alone"
            fi
        fi
        # Only dependencies of gu that were not there before the run, in one
        # command so that they can depend on each other.
        added=""
        for dep in $deps; do
            grep -Fx "$dep" "$STATE" >/dev/null && continue
            [ -d "$CELLAR/$dep" ] && added="$added $dep"
        done
        if [ -n "$added" ]; then
            info "uninstalling what this test installed:$added"
            # shellcheck disable=SC2086  # formula names, one word each
            brew uninstall --formula $added || warn "left some of them installed (see above)"
        fi
        # Anything else that appeared may be yours (another terminal), so it is
        # named and left.
        added="$(installed_formulae | LC_ALL=C comm -13 "$STATE" - | tr '\n' ' ')"
        [ -z "$added" ] || warn "installed during this run and left in place: $added"
    fi
    if [ "$rc" -ne 0 ]; then
        err "the tap $TAP is kept so that the next run can finish the cleanup"
        return 1
    fi
    ! brew command untrust >/dev/null 2>&1 || brew untrust --formula "$FORMULA" >/dev/null 2>&1
    brew untap --force "$TAP" >/dev/null || { err "could not remove the tap $TAP"; return 1; }
    rmdir "$BREW_REPO/Library/Taps/gu-local" 2>/dev/null
    return 0
}

on_exit() {
    local rc=$?
    trap - EXIT
    trap '' INT TERM
    cleanup || rc=1
    [ -z "$WORK_DIR" ] || rm -rf "$WORK_DIR"
    exit "$rc"
}

if [ -d "$TAP_DIR" ]; then
    warn "an earlier run did not finish; removing what it left"
    cleanup || die "clean up by hand (see --help), then run again"
fi
if [ -d "$CELLAR/gu" ]; then
    die "a formula named gu is already installed ($CELLAR/gu). Uninstall it first: this test will not touch it"
fi

trap on_exit EXIT
trap 'exit 1' INT TERM

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gu-formula.XXXXXX")" || die "cannot create a scratch directory"
WORK_DIR="$(cd "$WORK_DIR" && pwd -P)" || die "cannot enter the scratch directory"

"$REPO/scripts/build-tarball.sh" --ref "$REF" --out "$WORK_DIR" || die "the tarball was not built"
set -- "$WORK_DIR"/gu-*.tar.gz
[ $# -eq 1 ] && [ -f "$1" ] || die "expected one tarball in $WORK_DIR"
TARBALL="$1"
SHA="$(awk '{ print $1; exit }' "$TARBALL.sha256")" || die "cannot read $TARBALL.sha256"

brew tap-new --no-git "$TAP" >/dev/null || die "cannot create the tap $TAP"
installed_formulae > "$STATE" || die "cannot write $STATE"
rm -rf "$TAP_DIR/.github"
"$REPO/scripts/render-formula.sh" --url "file://$TARBALL" --sha256 "$SHA" \
    --out "$TAP_DIR/Formula/gu.rb" || die "the formula was not rendered"
# Homebrew loads a formula of a third-party tap only once it is trusted.
if brew command trust >/dev/null 2>&1; then
    brew trust --formula "$FORMULA" >/dev/null || die "cannot trust $FORMULA"
fi

info "brew style and brew audit"
brew style "$FORMULA" || die "brew style failed"
brew audit --strict --formula "$FORMULA" || die "brew audit failed"

# brew install upgrades an outdated dependency, which cannot be undone.
DEPS="$(brew deps --formula "$FORMULA")" || die "cannot list the dependencies of $FORMULA"
OUTDATED=""
for dep in $DEPS; do
    [ -d "$CELLAR/$dep" ] || continue
    [ -z "$(brew outdated --formula --quiet "$dep" 2>/dev/null)" ] || OUTDATED="$OUTDATED $dep"
done
if [ -n "$OUTDATED" ] && [ "$ALLOW_UPGRADES" -ne 1 ]; then
    die "outdated dependencies would be upgraded:$OUTDATED. Upgrade them yourself, or pass --allow-upgrades"
fi

info "brew install --build-from-source"
brew install --build-from-source --formula "$FORMULA" || die "brew install failed"
info "brew test"
brew test "$FORMULA" || die "brew test failed"

# What a user runs: the links in Homebrew's bin directory, by full path so that
# another gu on PATH cannot answer, with $BU pointing somewhere wrong.
info "running the linked commands"
VERSION="${TARBALL##*/gu-}"
VERSION="${VERSION%.tar.gz}"
failed=0
got="$(BU="$WORK_DIR/no-such-dir" "$BREW_PREFIX/bin/gu" --version)"
[ "$got" = "good-utils $VERSION" ] || { err "gu --version said \"$got\", not \"good-utils $VERSION\""; failed=1; }
BU="$WORK_DIR/no-such-dir" "$BREW_PREFIX/bin/gu" help >/dev/null || { err "gu help failed"; failed=1; }
n=0
for tool in "$CELLAR/gu"/*/libexec/bin/*; do
    name="${tool##*/}"
    n=$((n + 1))
    BU="$WORK_DIR/no-such-dir" "$BREW_PREFIX/bin/$name" -h >/dev/null 2>&1 \
        || { err "$BREW_PREFIX/bin/$name -h failed"; failed=1; }
done
[ "$n" -gt 1 ] || { err "no tools found in the installed package"; failed=1; }
[ "$failed" -eq 0 ] || exit 1
ok "the formula installs, passes brew test, and gu and $n tools run"
exit 0
