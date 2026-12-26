#!/usr/bin/env bash
# =============================================================================
# File:        create_release.sh
# Description: Cut an annotated release tag for this repo, with every gate first
# =============================================================================
#
# DESCRIPTION: Tag a release of this repo and publish it on GitHub.
#   The version is the annotated tag. Cutting a release
#   also writes CHANGELOG.md, on its own branch, and opens one pull request
#   titled "Release vX.Y.Z". The script waits until the required checks have
#   finished, merges that pull request, and only then tags the merge commit.
#   A re-run finishes the same pull request instead of opening another.
#
#   WHO CREATES THE GITHUB RELEASE. With release.publish_workflow set, pushing
#   the tag starts that workflow and it creates the release; this script stops
#   after the push and says where the run is. Without the key, this script
#   creates the release itself.
#
#   See docs/release.md.
#
#   Nothing happens until the repo is releasable: on the default branch, clean,
#   exactly in sync with origin, the secret scan clean, the lint gates clean,
#   and CI green on the commit the release is cut from. Then it asks before the
#   pull request, before the merge, before the tag, before the tag push, and
#   before the GitHub release.
#
#   VERSION RULE. The major comes only from release_schema.X in release.yaml
#   (or --major=N --minor=auto --patch=auto for one run): X must equal the
#   last tag's major or be one higher. Pull requests choose the rest: any
#   feature (feat, add, new, introduce, or a feature/enhancement label) is a
#   minor, everything else is a patch. A breaking change that is not a feature
#   is a patch, listed under "Breaking", with a warning. With X, Y and Z
#   missing from release.yaml and no flags, the run stops before any gate and
#   prints the lines to add; nothing is edited.
#
#   git must run, not merely exist: the preflight and the step just before the
#   merge both run `git --version`, because on macOS /usr/bin/git can be an
#   Xcode stub that refuses to run after an update. A run that stops after the
#   merge says the pull request is merged and nothing is tagged; re-running it
#   goes back to the default branch, fast-forwards it and tags. See Requirements
#   in docs/release.md.
#
#   Untracked .agents/ and skills-lock.json (a local AI Hero install) are set
#   aside for the worktree gate and put back before the release pull request,
#   and also if the run stops earlier. Every other change still has to be
#   committed or set aside by you. The script does not stash.
#
#   After the push it builds dist/<name>-<version>.tar.gz and its .sha256 from
#   the tag (lib/release-tarball.bash): the files of release.tarball_manifest
#   under that manifest's name, or the whole tag under the repo's name. They are
#   local only: this script attaches nothing to the GitHub release (the
#   publishing workflow builds its own from the same tag). Needs shasum or
#   sha256sum.
#
#   Pushing a tag is hard to undo, so the push is the point of no return and
#   the one step -y cannot answer: an unattended run has to say --allow-push.
#   Everything before it is reversible, and a re-run is idempotent - it works
#   out which steps already happened and offers to finish only the rest. The
#   recovery table is in docs/release.md.
#
# OPTIONS:
#   -v, --version TAG   Release this version (1.2.0 or v1.2.0). Its major
#                       must be release_schema.X (or --major). Default: worked
#                       out from the last tag and the pull requests in this
#                       release (see VERSION RULE), or 0.1.0 (X.0.0 when X is
#                       1 or more) when there is no previous release
#       --major=N --minor=auto --patch=auto
#                       State the version schema for this run, instead of
#                       release_schema in release.yaml, which they win over.
#                       All three together, or none. N follows the rule for
#                       X: the last tag's major, or one higher
#       --pr N...       Include these pull requests (1, 2, 3 or 1 2 3).
#                       Default: every pull request merged after the last
#                       merged pull request titled "Release vX.Y.Z". With no
#                       such pull request yet, the ones merged since the last
#                       tag, which is all of them when there is no tag
#   -y, --yes           Accept every default without prompting. Stops before
#                       the push unless --allow-push is given as well
#       --allow-push    Let a -y run push the tag and create the release
#   -n, --dry-run       Run every gate and print what would be done; change
#                       nothing locally and nothing on GitHub
#       --notes-file F  Use these release notes instead of generating them
#       --local-tests   Also run tests/*.sh here. CI is the gate by default:
#                       it ran them on Linux for this exact commit. macOS
#                       is tested here, by release.macos_checks
#       --skip-ci       Do not require a green CI run for the commit. For a
#                       fork with Actions turned off
#       --wait-ci[=SEC] Wait for a CI run that is queued or still going
#                       instead of refusing. ON by default, for
#                       release.ci_wait_seconds (30 minutes); =SEC overrides
#                       the budget for this run. Waits under -y and -n too.
#                       Refused together with --skip-ci
#       --no-wait-ci    Refuse at once while CI is still going, as a run
#                       before the wait existed did. For a wrapper whose own
#                       timeout is shorter than the budget. Same as
#                       release.ci_wait_seconds: 0
#       --skip-lint     Do not run bash -n and shellcheck. Honest only on a
#                       machine without it
#       --skip-readme   Do not run `gu readme` over the release range
#       --tag-only      Create and push the tag; no GitHub release. The
#                       tarball is still built. Refused with
#                       release.publish_workflow, which releases every tag
#       --list-gates    Print the gate names and whether each will run
#       --list-config   Print release.yaml as it was parsed, and exit
#       --backend NAME  Use only this backend: git_homebrew, gh or git_local.
#                       Without it, release.yaml's release_backend.order is
#                       tried in order and a backend that cannot run is passed
#                       over. --backend gh is the explicit yes to the gh
#                       backend, which skips checks (see docs/release.md)
#       --list-backends Print the backend order and what each program path says
#                       (runs, not found, exit 69 ...), and exit
#   -h, --help          Show this help
#
#   There is no flag that skips the secret scan. This repo is public.
#   There is none that skips the macOS checks either: CI does not run on macOS.
#
# WHO MAY RELEASE. With release.maintainers set, the GitHub login gh is using
#   must be in that list, for every run that could create something, dry runs
#   included. This stops a mistake, not a determined person: anyone who can
#   edit a checkout can edit the list. release.yml checks the same list against
#   whoever pushed the tag, and gh/release_tag_rules.yaml is the ruleset that
#   stops the push itself.
#
# CONFIG:
#   release.yaml beside this script: release_dirs, release_schema.tag_prefix,
#   release_schema.X, .Y and .Z, release_backend (order and the paths of
#   git_homebrew, gh and git_local), release.workflow,
#   release.ci_wait_seconds, release.ci_poll_seconds, release.draft,
#   release.prerelease, release.notes_from, release.changelog_descriptions
#   (false lists only titles in CHANGELOG.md). Key names are lower_snake_case,
#   except the uppercase X, Y and Z. A release.yaml in the old layout (a
#   top-level tag_prefix, no release_dirs) is refused; a leftover first_version
#   is ignored, with a warning.
#   release.version_file and release.version_json, when set, name the files
#   that hold the version (a plain file, and a JSON file with a top-level
#   "version"), and the release.version_json_extra list names more JSON files
#   of that form; the release pull request rewrites them to the new version in
#   the same commit as the changelog, so the tag, the files and the changelog
#   agree. release.tarball_manifest, when set, names the file list and the
#   package name of the tarball; the gh backend refuses to run while it is set.
#   release.publish_workflow, when set, is the file in .github/workflows/ that
#   creates the GitHub release for a pushed tag, so this script does not.
#   release.aside lists untracked local paths to move out of the way.
#   release.maintainers lists the GitHub logins that may release.
#   release.macos_checks lists the commands that must pass on this Mac before
#   the release (scripts/macos-checks.sh runs them).
#   The repo slug comes from origin (github.com URL), and the release branch
#   is origin's default branch: neither is written in release.yaml.
#
# ENVIRONMENT:
#   RELEASE_REPO           OWNER/NAME of the GitHub repo, for a run whose origin
#                          is not a github.com URL (or release.repo in release.yaml)
#   RELEASE_BRANCH         The release branch, used only when origin names none
#   RELEASE_CONF           Path of release.yaml. The tests gate does not pass it
#                          on to the tests it runs.
#   RELEASE_LOG            Where each release is recorded (default
#                          .git/gu-release/release.log)
#
# EXIT CODES:
#   0 - Released, or there was nothing left to do
#   1 - A gate refused, or a step failed
#   2 - Bad usage
#
# USAGE:
#   ./create_release.sh -n                   # every gate, change nothing
#   ./create_release.sh                      # ask at each step
#   ./create_release.sh --version v0.2.0
#   ./create_release.sh -y --allow-push      # unattended
#   ./create_release.sh -h | --help
#
# OTHER:
#   Everything it writes goes in <git-common-dir>/gu-release/: the generated
#   notes as notes-<tag>.md, the tag message, and the captured output of the
#   gates. Inside .git on purpose - none of it can be committed by accident,
#   the scan can never see it, and a re-run after a half-finished release
#   finds the same notes instead of asking GitHub again. The presence of
#   notes-<tag>.md is also how a re-run knows THIS machine left a release
#   unfinished.
#
#   dist/ holds the release tarball and its checksum. It is derived data, git-
#   ignored, and safe to delete: a re-run of an unfinished release rebuilds it
#   from the tag. A finished release is not rebuilt; docs/release.md has the
#   by-hand command.
#
#   Never uses --force, --admin, --no-verify or reset --hard, never deletes a
#   tag, and never moves a tag that is already on origin: per the release
#   skill, "deleting or moving a published tag breaks anyone who has pulled
#   it". A mistake after the push is fixed with the next patch release.
#
# =============================================================================
set -uo pipefail

_REL_SELF="${BASH_SOURCE[0]:-$0}"
if [ ! -f "$_REL_SELF" ]; then
    printf 'ERROR: create_release.sh must be run from a clone (bash path/to/create_release.sh).\n' >&2
    exit 1
fi
_REL_DIR="$(cd "$(dirname "$_REL_SELF")" && pwd)" || exit 1
if [ ! -f "$_REL_DIR/lib/common.bash" ]; then
    printf 'ERROR: %s/lib/common.bash not found. Run this from a clone of the repo.\n' "$_REL_DIR" >&2
    exit 1
fi
# shellcheck source=lib/common.bash
source "$_REL_DIR/lib/common.bash"
# shellcheck source=lib/scan-patterns.bash
source "$_REL_DIR/lib/scan-patterns.bash"
# shellcheck source=lib/release-conf.bash
source "$_REL_DIR/lib/release-conf.bash"
# shellcheck source=plugins/gu/libexec/release-notes.bash
source "$_REL_DIR/plugins/gu/libexec/release-notes.bash"
# shellcheck source=lib/release-tag.bash
source "$_REL_DIR/lib/release-tag.bash"
# shellcheck source=lib/release-backend.bash
source "$_REL_DIR/lib/release-backend.bash"
# shellcheck source=lib/release-git.bash
source "$_REL_DIR/lib/release-git.bash"
# shellcheck source=lib/release-gh.bash
source "$_REL_DIR/lib/release-gh.bash"
# shellcheck source=lib/release-pr.bash
source "$_REL_DIR/lib/release-pr.bash"
# shellcheck source=lib/release-tarball.bash
source "$_REL_DIR/lib/release-tarball.bash"
handle_help "$@"

# confirm() and ask() read these with no default.
ASSUME_YES=0
HAVE_TTY=0
if [ -r /dev/tty ] && { : </dev/tty; } 2>/dev/null; then HAVE_TTY=1; fi
STEP_N=0
if [ -t 1 ]; then C_B=$'\033[1m'; C_0=$'\033[0m'; else C_B=""; C_0=""; fi
# Numbered step heading.
step() { STEP_N=$((STEP_N + 1)); printf '\n%s==> %s. %s%s\n' "$C_B" "$STEP_N" "$*" "$C_0"; }

# bin/env-scan and scripts/shell-files.sh locate the repo from $BU, and the
# user's login shell exports a $BU that may name a different checkout. Pin it
# to this one, the same reason CI sets BU="$PWD".
export BU="$_REL_DIR"
export RELEASE_CONF="${RELEASE_CONF:-$_REL_DIR/release.yaml}"

cd "$_REL_DIR" || die "cannot enter $_REL_DIR"

usage_err() { err "$*"; printf 'Try: ./create_release.sh --help\n' >&2; exit 2; }

# ---- arguments --------------------------------------------------------------
WANT_VERSION=""
ALLOW_PUSH=0
DRY=0
NOTES_IN=""
LOCAL_TESTS=0
TAG_ONLY=0
LIST_GATES=0
LIST_CONFIG=0
LIST_BACKENDS=0
SKIP_CI=0
# "" means no flag said: release.ci_wait_seconds decides. The flags resolve to
# a number of seconds once the config is read, so the two cannot disagree.
WAIT_CI=""
SKIP_LINT=0
SKIP_README=0
WANT_PRS=""
PR_NUM=""
# --major/--minor/--patch: "" until a flag says. All three or none, checked
# once the arguments are read.
FLAG_MAJOR=""
FLAG_MINOR=""
FLAG_PATCH=""

while [ $# -gt 0 ]; do
    case "$1" in
        -v|--version)  [ $# -ge 2 ] || usage_err "--version needs a version (1.2.0 or v1.2.0)"; WANT_VERSION="$2"; shift ;;
        --major|--minor|--patch)
                       [ $# -ge 2 ] || usage_err "$1 needs a value ($1=VALUE)"
                       case "$1" in
                           --major) FLAG_MAJOR="$2" ;;
                           --minor) FLAG_MINOR="$2" ;;
                           --patch) FLAG_PATCH="$2" ;;
                       esac
                       shift ;;
        --major=*)     FLAG_MAJOR="${1#--major=}" ;;
        --minor=*)     FLAG_MINOR="${1#--minor=}" ;;
        --patch=*)     FLAG_PATCH="${1#--patch=}" ;;
        --notes-file)  [ $# -ge 2 ] || usage_err "--notes-file needs a path"; NOTES_IN="$2"; shift ;;
        -y|--yes)      ASSUME_YES=1 ;;
        --allow-push)  ALLOW_PUSH=1 ;;
        -n|--dry-run)  DRY=1 ;;
        --local-tests) LOCAL_TESTS=1 ;;
        --skip-ci)     SKIP_CI=1 ;;
        --wait-ci)     WAIT_CI=conf ;;
        --wait-ci=*)   WAIT_CI="${1#--wait-ci=}"
                       case "$WAIT_CI" in
                           ''|*[!0-9]*) usage_err "--wait-ci=SECONDS needs whole seconds, not \"$WAIT_CI\"" ;;
                       esac
                       [ "$WAIT_CI" -ge 1 ] \
                           || usage_err "--wait-ci=SECONDS needs at least 1 second; to not wait at all, pass --no-wait-ci" ;;
        --no-wait-ci)  WAIT_CI=0 ;;
        --skip-lint)   SKIP_LINT=1 ;;
        --skip-readme) SKIP_README=1 ;;
        --pr)
            shift
            [ $# -ge 1 ] || usage_err "--pr needs pull request numbers (1, 2, 3)"
            while [ $# -gt 0 ]; do
                case "$1" in
                    -*) break ;;
                esac
                release_pr_take "$1" || usage_err "--pr needs pull request numbers, not \"$1\""
                shift
            done
            [ -n "$WANT_PRS" ] || usage_err "--pr needs pull request numbers (1, 2, 3)"
            continue
            ;;
        --tag-only)    TAG_ONLY=1 ;;
        --list-gates)  LIST_GATES=1 ;;
        --list-config) LIST_CONFIG=1 ;;
        --list-backends) LIST_BACKENDS=1 ;;
        --backend)     [ $# -ge 2 ] || usage_err "--backend needs a name (git_homebrew, gh or git_local)"; RELEASE_BACKEND_FLAG="$2"; shift ;;
        -h|--help)     show_help "$_REL_SELF"; exit 0 ;;
        *) usage_err "Unknown option: $1" ;;
    esac
    shift
done

# ---- config -----------------------------------------------------------------
if [ "$LIST_CONFIG" -eq 1 ]; then
    printf '%s\n' "$(release_conf_file)"
    release_conf_flat | sed 's/^/  /'
    exit 0
fi

release_conf_validate || exit 1
TAG_PREFIX="$(release_conf_tag_prefix)" || exit 1

# The version schema. --major, --minor and --patch state it for one run and win
# over release_schema in the file; with none of them, the file has to hold X, Y
# and Z. Nothing has been created yet when this stops the run.
if [ -n "$FLAG_MAJOR$FLAG_MINOR$FLAG_PATCH" ]; then
    [ -n "$FLAG_MAJOR" ] && [ -n "$FLAG_MINOR" ] && [ -n "$FLAG_PATCH" ] \
        || usage_err "--major, --minor and --patch go together: --major=N --minor=auto --patch=auto"
    case "$FLAG_MAJOR" in
        0|[1-9]*) case "$FLAG_MAJOR" in *[!0-9]*) usage_err "--major needs a whole number, not \"$FLAG_MAJOR\"" ;; esac ;;
        *) usage_err "--major needs a whole number with no leading zero, not \"$FLAG_MAJOR\"" ;;
    esac
    [ "$FLAG_MINOR" = auto ] || usage_err "--minor takes only auto, not \"$FLAG_MINOR\": the pull requests choose the minor"
    [ "$FLAG_PATCH" = auto ] || usage_err "--patch takes only auto, not \"$FLAG_PATCH\": the pull requests choose the patch"
    # Validates what the file does say, but a missing schema is what the flags are for.
    release_conf_schema_x >/dev/null; rc=$?
    case "$rc" in 0|3) ;; *) exit 1 ;; esac
    SCHEMA_X="$FLAG_MAJOR"
    SCHEMA_SRC="--major=$FLAG_MAJOR"
else
    SCHEMA_X="$(release_conf_schema_x)"; rc=$?
    case "$rc" in
        0) ;;
        3) err "$(release_conf_file) has no complete release_schema (X, Y and Z), so no version can be chosen."
           release_conf_schema_hint "$(release_conf_file)" 0 >&2
           printf 'Or release once without editing it: --major=N --minor=auto --patch=auto\n' >&2
           printf 'Nothing was changed.\n' >&2
           exit 1 ;;
        *) exit 1 ;;
    esac
    SCHEMA_SRC="release_schema.X in release.yaml"
fi
WORKFLOW="$(release_conf_require release.workflow)" || exit 1
NOTES_FROM="$(release_conf_require release.notes_from)" || exit 1
case "$NOTES_FROM" in pr|commits) ;; *) die "release.notes_from must be pr or commits, not \"$NOTES_FROM\"" ;; esac
CI_WAIT_CONF="$(release_conf_require release.ci_wait_seconds)" || exit 1
CI_POLL="$(release_conf_require release.ci_poll_seconds)" || exit 1
case "$CI_WAIT_CONF" in *[!0-9]*) die "release.ci_wait_seconds must be whole seconds, not \"$CI_WAIT_CONF\"" ;; esac
case "$CI_POLL"      in *[!0-9]*) die "release.ci_poll_seconds must be whole seconds, not \"$CI_POLL\"" ;; esac
[ "$CI_POLL" -ge 1 ] || die "release.ci_poll_seconds must be at least 1; the gate would otherwise ask GitHub in a tight loop"
# A budget shorter than one interval would sleep past its own deadline and
# look like a wait that never happened. 0 is the deliberate "do not wait".
[ "$CI_WAIT_CONF" -eq 0 ] || [ "$CI_WAIT_CONF" -ge "$CI_POLL" ] \
    || die "release.ci_wait_seconds ($CI_WAIT_CONF) must be 0 or at least release.ci_poll_seconds ($CI_POLL)"

# The flags decide over the config, and --skip-ci means there is no run to wait
# for, so asking for both is a contradiction rather than a precedence puzzle.
[ "$SKIP_CI" -eq 0 ] || [ "$WAIT_CI" = 0 ] || [ -z "$WAIT_CI" ] \
    || usage_err "--wait-ci and --skip-ci contradict: one waits for the CI verdict, the other does not ask for it"
case "$WAIT_CI" in
    '' | conf) CI_WAIT="$CI_WAIT_CONF" ;;
    *)         CI_WAIT="$WAIT_CI" ;;
esac
[ "$SKIP_CI" -eq 0 ] || CI_WAIT=0
RELEASE_DRAFT=0;      release_conf_bool release.draft      && RELEASE_DRAFT=1
RELEASE_PRERELEASE=0; release_conf_bool release.prerelease && RELEASE_PRERELEASE=1

# release.changelog_descriptions: false lists only the pull request titles in
# CHANGELOG.md, and so in the release notes read from it. Left out, it is true.
CHANGELOG_DESCRIPTIONS="$(release_conf_get release.changelog_descriptions)" || exit 1
case "$CHANGELOG_DESCRIPTIONS" in
    ''|true) CHANGELOG_DESCRIPTIONS=1 ;;
    false)   CHANGELOG_DESCRIPTIONS=0 ;;
    *) die "release.changelog_descriptions must be true or false, not \"$CHANGELOG_DESCRIPTIONS\"" ;;
esac

# A bad release.aside, release.guards or version file setting stops the run
# before any gate.
release_conf_aside >/dev/null || exit 1
release_conf_version_files >/dev/null || exit 1
TARBALL_MANIFEST="$(release_conf_get release.tarball_manifest)" || exit 1
[ -z "$TARBALL_MANIFEST" ] || release_tarball_path_ok "$TARBALL_MANIFEST" \
    || die "release.tarball_manifest: \"$TARBALL_MANIFEST\" is not allowed. Use a file path inside the repo, relative to its top."
GUARDS="$(release_conf_guards)" || exit 1
MAINTAINERS="$(release_conf_maintainers)" || exit 1
MACOS_CHECKS="$(release_conf_macos_checks)" || exit 1
# One thing creates the GitHub release: the workflow named here, or this script.
# A name with no file behind it would mean nothing does.
PUBLISH_WORKFLOW="$(release_conf_get release.publish_workflow)" || exit 1
if [ -n "$PUBLISH_WORKFLOW" ]; then
    case "$PUBLISH_WORKFLOW" in
        *[!A-Za-z0-9._-]*) die "release.publish_workflow is a file name in .github/workflows/, not \"$PUBLISH_WORKFLOW\"" ;;
        *.yml|*.yaml) ;;
        *) die "release.publish_workflow is a .yml file in .github/workflows/, not \"$PUBLISH_WORKFLOW\"" ;;
    esac
    [ -f "$_REL_DIR/.github/workflows/$PUBLISH_WORKFLOW" ] \
        || die "release.publish_workflow names .github/workflows/$PUBLISH_WORKFLOW, which is not in this checkout. Nothing was created."
    [ "$TAG_ONLY" -eq 0 ] \
        || usage_err "--tag-only cannot stop the GitHub release here: a pushed tag starts $PUBLISH_WORKFLOW, which creates it (release.publish_workflow)"
fi

# The repo to release: RELEASE_REPO, else release.repo in release.yaml, else
# origin's URL. Never a copy kept elsewhere, so a fork releases to itself.
SLUG="${RELEASE_REPO:-$(release_conf_get release.repo)}"
if [ -z "$SLUG" ]; then
    SLUG="$(release_conf_repo_slug "$(git config --get remote.origin.url 2>/dev/null)")"
fi
[ -n "$SLUG" ] || die "cannot tell which GitHub repo to release: origin is not a URL like https://github.com/OWNER/NAME.
       Set RELEASE_REPO=OWNER/NAME for this run, or release.repo in release.yaml."
case "$SLUG" in
    */*/*|*[!A-Za-z0-9._/-]*|/*|*/) die "the repo \"$SLUG\" is not OWNER/NAME" ;;
    */*) ;;
    *) die "the repo \"$SLUG\" is not OWNER/NAME" ;;
esac

# dur_human SECONDS -> "45s", "4m", "1h30m". Only for messages: a wait is
# measured in seconds everywhere it is compared.
dur_human() {
    local t="$1" h m
    if [ "$t" -lt 60 ]; then printf '%ss' "$t"; return; fi
    h=$((t / 3600)); m=$(((t % 3600) / 60))
    if [ "$h" -gt 0 ]; then
        if [ "$m" -gt 0 ]; then printf '%sh%sm' "$h" "$m"; else printf '%sh' "$h"; fi
    else
        printf '%sm' "$m"
    fi
}

# gate_on NAME -> 0 when that gate will run. scan has no off switch.
gate_on() {
    case "$1" in
        scan)   return 0 ;;
        lint)   [ "$SKIP_LINT" -eq 0 ] ;;
        tests)  return 0 ;;
        macos)  [ -n "$MACOS_CHECKS" ] ;;
        ci)     [ "$SKIP_CI" -eq 0 ] ;;
        readme) [ "$SKIP_README" -eq 0 ] ;;
        *) die "unknown gate: $1" ;;
    esac
}
GATES="scan lint tests ci macos readme"

release_backend_load
if [ "$LIST_BACKENDS" -eq 1 ]; then
    release_backend_list
    exit 0
fi

if [ "$LIST_GATES" -eq 1 ]; then
    for g in $GATES; do
        if ! gate_on "$g"; then printf '%-8s skipped\n' "$g"; continue; fi
        # The ci line carries the budget: "run" alone would not say whether
        # this invocation refuses while CI is going or waits half an hour.
        if [ "$g" = ci ] && [ "$CI_WAIT" -gt 0 ]; then
            printf '%-8s run (waits up to %s for a run still going, asking every %s)\n' \
                   "$g" "$(dur_human "$CI_WAIT")" "$(dur_human "$CI_POLL")"
        elif [ "$g" = ci ]; then
            printf '%-8s run (does not wait: --no-wait-ci, or release.ci_wait_seconds is 0)\n' "$g"
        else
            printf '%-8s run\n' "$g"
        fi
    done
    [ "$LOCAL_TESTS" -eq 1 ] && printf '%-8s %s\n' "" "(tests: the whole tests/ suite, --local-tests)" \
                             || printf '%-8s %s\n' "" "(tests: the release.guards scripts only; --local-tests runs all of tests/)"
    exit 0
fi

# run CMD...: obey --dry-run for anything that changes the world
run() {
    if [ "$DRY" -eq 1 ]; then printf '  [dry-run] %s\n' "$*"; return 0; fi
    "$@"
}

# ---- step 1: preflight ------------------------------------------------------
step "Preflight"
# Restores a skill install set aside for the worktree gate, including when a
# gate refuses or the run is interrupted (release_pr_flow restores earlier too),
# and removes the backend's scratch directories.
trap 'release_pr_restore_aside; release_gh_cleanup; release_backend_cleanup' EXIT
# The tarball step runs after the tag is pushed, which is too late to learn
# that nothing can checksum it.
release_tarball_sha_cmd >/dev/null \
    || die "neither shasum nor sha256sum is installed; the release tarball needs one.
       Both ship with macOS and with the Linux coreutils and perl packages."
GH_NEEDED=1
[ "$TAG_ONLY" -eq 1 ] && [ "$SKIP_CI" -eq 1 ] && [ "$RELEASE_BACKEND_FLAG" != gh ] && GH_NEEDED=0
# Who is releasing is asked of gh, so a restricted repo always needs it.
[ -z "$MAINTAINERS" ] || GH_NEEDED=1
# Which programs run, decided by running them: `have git` only finds a program
# on PATH, and on macOS /usr/bin/git is a stub that can refuse to run (an Xcode
# update whose license was not accepted). That would otherwise be found at the
# first git call after the merge. release_backend_select also offers the gh
# backend when no git runs, and says so when nothing does.
if [ "$GH_NEEDED" -eq 1 ]; then release_backend_resolve_gh; fi
release_backend_select "Nothing was created, changed or merged."
if [ "$GH_NEEDED" -eq 1 ]; then
    gh auth status >/dev/null 2>&1 || die "gh is not logged in. Run: gh auth login   (see /gu-gh-login)"
fi
# Fails closed: a login gh cannot tell is not in the list.
if [ -n "$MAINTAINERS" ]; then
    LOGIN="$(gh api user --jq .login 2>/dev/null)" \
        || die "cannot ask GitHub who you are (gh api user), and release.maintainers restricts who may release. Nothing was created."
    [ -n "$LOGIN" ] && printf '%s\n' "$MAINTAINERS" | grep -ixF -- "$LOGIN" >/dev/null \
        || die "${LOGIN:-this login} may not release: release.maintainers in release.yaml lists $(printf '%s' "$MAINTAINERS" | tr '\n' ' '). Nothing was created."
    ok "$LOGIN is a release maintainer"
fi
backend_op open

# The gh backend commits CHANGELOG.md alone, through the API. A repo that keeps
# its version in files must have them rewritten in the same commit, which only
# the git backends do, so refuse rather than tag a version the files disagree with.
if [ "$BACKEND_KIND" = gh ] && [ -n "$(release_pr_version_paths)" ]; then
    die "release.yaml names version files, and the gh backend cannot write them (it commits CHANGELOG.md only).
       Use a git backend, or remove release.version_file, release.version_json and release.version_json_extra. Nothing was created."
fi
# The tarball is built after the tag is public, so a manifest it cannot use is
# refused here. GitHub's tarball endpoint has no path filter.
if [ -n "$TARBALL_MANIFEST" ]; then
    [ "$BACKEND_KIND" != gh ] \
        || die "release.yaml sets release.tarball_manifest, and the gh backend can only archive the whole tag.
       Use a git backend, or remove release.tarball_manifest. Nothing was created."
    release_tarball_manifest_load HEAD "$TARBALL_MANIFEST" \
        || die "fix the tarball manifest, commit it, and re-run. Nothing was created."
fi

# The default branch, from origin: what the repo is cloned from. RELEASE_BRANCH
# is only the answer when origin cannot say.
DEF="$(backend_op default_branch)"
[ -n "$DEF" ] || DEF="${RELEASE_BRANCH:-}"
[ -n "$DEF" ] || die "cannot work out the default branch of origin; set RELEASE_BRANCH for this run"
info "$SLUG, releasing from $DEF"
[ "$DRY" -eq 1 ] && info_bold "Dry run: nothing will be tagged, pushed or published."

NOTES_DIR="$GIT_DIR_COMMON/gu-release"
mkdir -p "$NOTES_DIR" || die "cannot create $NOTES_DIR"
# release_log MESSAGE...: one line in the release record (a plain file, under .git).
release_log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "${RELEASE_LOG:-$NOTES_DIR/release.log}" 2>/dev/null || true
}

# ---- tag facts --------------------------------------------------------------
# normalize_version X -> X.Y.Z with no prefix, or empty when it is not a version
normalize_version() {
    release_tag_strip "$TAG_PREFIX" "$1"
}

# The three tag questions are answered by the chosen backend: a git backend asks
# git; the gh backend asks the API, and treats a tag object it made and has not
# published as the local tag.
local_tag_sha()  { backend_op local_tag_sha "$1"; }
local_tag_type() { backend_op local_tag_type "$1"; }
# remote_tag_sha TAG -> the commit that tag points at on origin, or empty.
remote_tag_sha() { backend_op remote_tag_sha "$1"; }
release_exists() {
    [ "$GH_NEEDED" -eq 1 ] || return 1
    gh release view "$1" --repo "$SLUG" >/dev/null 2>&1 || return 1
    # A workflow that stopped part way leaves a draft, which is not a release
    # yet. With release.draft the draft is what was asked for.
    [ -z "$PUBLISH_WORKFLOW" ] || [ "$RELEASE_DRAFT" -eq 1 ] \
        || [ "$(gh release view "$1" --repo "$SLUG" --json isDraft --jq .isDraft 2>/dev/null)" != true ]
}
# publish_run TAG -> "status<TAB>conclusion<TAB>url<TAB>id" of the newest run of
# the publishing workflow for TAG, or nothing when GitHub lists none yet. The
# tag is matched in jq, not with a filter of gh's: GitHub's index for that lags.
publish_run() {
    gh run list --repo "$SLUG" --workflow "$PUBLISH_WORKFLOW" --limit 30 \
        --json headBranch,status,conclusion,url,databaseId \
        --jq "[.[] | select(.headBranch == \"$1\")][0] // empty | [.status, (if ((.conclusion // \"\") == \"\") then \"-\" else .conclusion end), .url, (.databaseId | tostring)] | @tsv" 2>/dev/null
}

# ---- step 2: resume check ---------------------------------------------------
# All the state is in git and on GitHub; there is no state file to go stale.
# A release that stopped half-way leaves one of two traces, and this finds it
# so a plain re-run finishes the job instead of starting a second one.
step "Checking for an unfinished release"
RESUME=""        # "" | push | release
TAG=""
VERSION=""

# What counts as evidence that a run of THIS script stopped half-way: the notes
# it wrote under <git-common-dir>/gu-release. Without that, a tag on origin
# with no GitHub release is just a tag somebody made - a --tag-only release, or
# one from before this script existed - and treating it as unfinished would
# publish a release nobody asked for. So the auto path only looks at tags this
# machine has notes for; naming one with --version says so explicitly instead.
unfinished_candidates() {
    local f t
    { for f in "$NOTES_DIR"/notes-*.md; do
          [ -f "$f" ] || continue
          t="${f##*/notes-}"
          printf '%s\n' "${t%.md}"
      done; } \
    | release_tag_select "$TAG_PREFIX" desc
}

consider_tag() {
    local t="$1" lsha rsha
    lsha="$(local_tag_sha "$t")"
    rsha="$(remote_tag_sha "$t")"
    [ -n "$lsha$rsha" ] || return 1
    if [ -n "$lsha" ] && [ -n "$rsha" ] && [ "$lsha" != "$rsha" ]; then
        die "tag $t is $(printf '%.7s' "$lsha") here but $(printf '%.7s' "$rsha") on origin.
       A published tag is never moved: anyone who pulled it would get a
       different release under the same name. Drop the local one and take
       origin's, then release the next version:
         git tag -d $t && git fetch --tags origin"
    fi
    if [ -n "$rsha" ]; then
        if release_exists "$t"; then return 1; fi      # finished
        TAG="$t"; RESUME="release"; return 0
    fi
    # local only
    if [ "$(local_tag_type "$t")" != tag ]; then
        die "local tag $t is lightweight, so it carries no notes and no author.
       Remove it and let this script make the annotated one: git tag -d $t"
    fi
    TAG="$t"; RESUME="push"; return 0
}

if [ -n "$WANT_VERSION" ]; then
    VERSION="$(normalize_version "$WANT_VERSION")" \
        || usage_err "--version must be X.Y.Z or ${TAG_PREFIX}X.Y.Z, not \"$WANT_VERSION\""
    consider_tag "$TAG_PREFIX$VERSION" || true
    if [ -z "$RESUME" ]; then
        want_tag="$TAG_PREFIX$VERSION"
        want_rsha="$(remote_tag_sha "$want_tag")"
        if [ -n "$want_rsha" ] && release_exists "$want_tag"; then
            ok "$want_tag is already released: $(gh release view "$want_tag" --repo "$SLUG" --json url --jq .url 2>/dev/null)"
            exit 0
        fi
        # A release whose tag is on neither side means the tag was deleted
        # under it. Creating one to match would quietly re-point a published
        # release at a new commit, so this is a question for a person.
        if [ -z "$want_rsha" ] && release_exists "$want_tag"; then
            die "$SLUG has a release for $want_tag but no such tag on origin.
       Something deleted the tag. This script will not make one to fit an
       existing release: delete the release if it was a mistake
       (gh release delete $want_tag), or release the next version."
        fi
    fi
else
    for t in $(unfinished_candidates); do
        consider_tag "$t" && break
    done
fi
release_pr_note_unfinished

case "$RESUME" in
    pr)
        VERSION="$(normalize_version "$TAG")"
        warn "PR #$PR_NUM is open for $TAG: a previous run stopped before the merge."
        info "It waits for the checks and merges that pull request. It does not open another."
        ;;
    merged)
        VERSION="$(normalize_version "$TAG")"
        warn "PR #$PR_NUM ($TAG) is merged, but nothing is tagged: a previous run stopped after the merge."
        info "It switches to $DEF and fast-forwards it, runs the gates again, then tags the merge commit."
        ;;
    push)
        VERSION="$(normalize_version "$TAG")"
        warn "$TAG exists here but not on origin: a previous run stopped before the push."
        info "The gates run again, then it resumes at the push. To abandon it instead: git tag -d $TAG"
        ;;
    release)
        VERSION="$(normalize_version "$TAG")"
        if [ -n "$PUBLISH_WORKFLOW" ]; then
            warn "$TAG is on origin but has no GitHub release: $PUBLISH_WORKFLOW has not published it."
            info "This run only looks at that workflow run; the tag is left exactly as it is."
        else
            warn "$TAG is on origin but has no GitHub release: a previous run stopped before publishing."
            info "Only the release step runs; the tag is left exactly as it is."
        fi
        ;;
    *) ok "no unfinished release" ;;
esac

# ---- gates ------------------------------------------------------------------
GATE_FAILS=""
gate_fail() { err "$2"; GATE_FAILS="$GATE_FAILS $1"; }

gate_scan() {
    if [ "$BACKEND_KIND" = gh ]; then release_gh_gate_scan; return; fi
    # No off switch: this repo is public, and the scan is what keeps it
    # publishable. CI runs the same scanner on the same commit.
    if bash "$_REL_DIR/bin/env-scan" >"$NOTES_DIR/scan.out" 2>&1; then
        ok "env-scan is clean"
    else
        gate_fail scan "env-scan found something that must not be published:
$(sed 's/^/       /' "$NOTES_DIR/scan.out")
       Fix it, or mark a false positive with an env-scan:ignore comment, then commit."
    fi
}

gate_lint() {
    local out
    if [ "$BACKEND_KIND" = gh ]; then release_gh_gate_lint; return; fi
    if ! have shellcheck; then
        gate_fail lint "shellcheck is not installed, so the lint gate cannot run.
       Install shellcheck, or pass --skip-lint and rely on CI."
        return
    fi
    # The flags and the file list live in scripts/shell-files.sh. CI calls the
    # same --lint, so the two gates cannot drift.
    if out="$("$_REL_DIR/scripts/shell-files.sh" --lint 2>&1)"; then
        ok "$out"
    else
        printf '%s\n' "$out" >&2
        gate_fail lint "the lint gates failed"
        return
    fi
}

gate_tests() {
    local t rc=0 list
    if [ "$BACKEND_KIND" = gh ]; then
        warn "gate guards skipped (gh backend): the release.guards scripts need a checkout. CI ran the suite on this commit; the ci gate below still requires it."
        return
    fi
    # The guards are the scripts listed under release.guards in release.yaml:
    # fast, read-only checks on the gates above, since without them a lint gate
    # can go green while checking nothing. None are required. The rest of the
    # suite builds throwaway HOMEs and is what CI is for.
    list=""
    while IFS= read -r t; do
        [ -z "$t" ] || list="$list $_REL_DIR/$t"
    done <<< "$GUARDS"
    if [ "$LOCAL_TESTS" -eq 1 ]; then
        list="$(find "$_REL_DIR/tests" -maxdepth 1 -name '*.sh' -type f | sort | tr '\n' ' ')"
    fi
    for t in $list; do
        [ -f "$t" ] || continue
        # Without RELEASE_CONF: this run exports it, and a release test that
        # inherits it reads the config being released, not its own fixture's.
        # BU stays: it pins the test to this checkout.
        if env -u RELEASE_CONF "$t" >"$NOTES_DIR/test.out" 2>&1; then
            ok "$(basename "$t")"
        else
            err "$(basename "$t") failed:"
            # The failing check FIRST, and never truncated. A tail alone hid
            # the one line that mattered when this gate fired in CI: the
            # developer got "a test failed" with twenty passing checks under
            # it, and the failing check scrolled off the top. awk, not head,
            # so the producer is never left writing into a closed pipe.
            grep -nE 'FAIL|FAILED' "$NOTES_DIR/test.out" \
                | awk 'NR <= 10' | sed 's/^/       /' >&2
            # The tail stays: it carries the tally, and a test that dies
            # without printing a FAIL line at all leaves nothing above.
            tail -20 "$NOTES_DIR/test.out" | sed 's/^/       /' >&2
            rc=1
        fi
    done
    [ "$rc" -eq 0 ] || gate_fail tests "a test failed; fix it before tagging"
}

# gate_macos -> ok, or gate_fail. CI does not run on macOS, so the checks of
# release.macos_checks run here, on the checkout of the commit being released.
# MACOS_SHA records the commit they passed on. A dry run only lists them: they
# install into Homebrew, and a dry run changes nothing.
MACOS_SHA=""
gate_macos() {
    if [ "$BACKEND_KIND" = gh ]; then
        gate_fail macos "the macOS checks need a checkout, which the gh backend does not have. Use a git backend on a Mac."
        return
    fi
    if [ "$DRY" -eq 1 ]; then
        printf '%s\n' "$MACOS_CHECKS" | sed 's/^/  [dry-run] macOS check: /'
        return
    fi
    if [ "$(git rev-parse HEAD)" != "$SHA" ]; then
        gate_fail macos "HEAD is not $(printf '%.7s' "$SHA"), the commit being released, so the macOS checks would test something else."
        return
    fi
    if "$_REL_DIR/scripts/macos-checks.sh"; then
        MACOS_SHA="$SHA"
    else
        gate_fail macos "the macOS checks did not pass (above)"
    fi
}

# macos_cover_tag: the tag goes on $SHA, which after the release pull request is
# a merge commit the gate never saw. Its pass carries over only when the two
# differ in nothing but what the release itself writes (the changelog and the
# version files). Anything else, such as another merge in between, is tested.
macos_cover_tag() {
    local changed allowed extra
    { gate_on macos && [ "$DRY" -eq 0 ]; } || return 0
    [ "$MACOS_SHA" != "$SHA" ] || return 0
    step "macOS checks on the commit being tagged"
    if [ -n "$MACOS_SHA" ] && changed="$(git diff --name-only "$MACOS_SHA" "$SHA")"; then
        allowed="$(printf 'CHANGELOG.md\n'; release_pr_version_paths)"
        extra="$(printf '%s\n' "$changed" | grep -vxF -- "$allowed" || true)"
        if [ -z "$extra" ]; then
            ok "carried over from $(printf '%.7s' "$MACOS_SHA"): only the changelog and version files changed"
            return 0
        fi
    fi
    GATE_FAILS=""
    gate_macos
    [ -z "$GATE_FAILS" ] || die "the commit to tag has not passed the macOS checks. Nothing is tagged${PR_NUM:+, and PR #$PR_NUM is merged}. Fix them and run this again."
}

# ci_reuse_pr_run -> 0 when release.ci_reuse_pr_run is true. Left out, it is
# false: a merge commit is a new commit, and only a repository that opts in
# may treat the release pull request's run as the verdict for that merge.
ci_reuse_pr_run() {
    local v
    v="$(release_conf_get release.ci_reuse_pr_run)" || exit 1
    case "$v" in
        ''|false) return 1 ;;
        true)     return 0 ;;
        *) die "release.ci_reuse_pr_run must be true or false, not \"$v\"" ;;
    esac
}

# commit_tree SHA -> the tree of that commit. The gh backend's git refuses to
# run, so that backend asks GitHub; a git backend asks the checkout.
commit_tree() {
    local sha="$1" tree
    if [ "${BACKEND_KIND:-}" = gh ]; then
        tree="$(gh api "repos/$SLUG/commits/$sha" --jq .commit.tree.sha 2>/dev/null)" || return 1
    else
        tree="$(git rev-parse "$sha^{tree}" 2>/dev/null)" || return 1
    fi
    [ -n "$tree" ] || return 1
    printf '%s' "$tree"
}

# ci_green_url_for SHA -> "URL<TAB>RUN-ID" of a completed successful run of
# $WORKFLOW for that commit, any branch. Used for the release pull request's
# run, whose head is not the default branch.
ci_green_url_for() {
    local sha="$1" rows status conclusion url runid tab
    rows="$(gh run list --repo "$SLUG" --limit 100 \
                --json workflowName,headSha,status,conclusion,url,databaseId \
                --jq ".[] | select(.workflowName == \"$WORKFLOW\" and .headSha == \"$sha\") | [.status, (if ((.conclusion // \"\") == \"\") then \"-\" else .conclusion end), .url, .databaseId] | @tsv" 2>/dev/null)"
    tab="$(printf '\t')"
    while IFS="$tab" read -r status conclusion url runid; do
        [ -n "$status" ] || continue
        if [ "$status" = completed ] && [ "$conclusion" = success ]; then
            printf '%s\t%s\n' "$url" "$runid"
            return 0
        fi
    done <<EOF_PR_RUNS
$rows
EOF_PR_RUNS
    return 1
}

# ci_try_reuse_pr_run -> 0 when the merge commit being tagged may take the
# release pull request's green run. Needs the key on, a known pull request,
# identical trees, and a green run for the pull request head. Anything else
# returns 1 and the caller waits for the default-branch run as before.
ci_try_reuse_pr_run() {
    local head merge_tree head_tree green url runid
    ci_reuse_pr_run || return 1
    [ -n "${PR_NUM:-}" ] || return 1
    head="$(gh pr view "$PR_NUM" --repo "$SLUG" --json headRefOid --jq .headRefOid 2>/dev/null)" || return 1
    [ -n "$head" ] && [ "$head" != "$SHA" ] || return 1
    merge_tree="$(commit_tree "$SHA")" || return 1
    head_tree="$(commit_tree "$head")" || return 1
    [ "$merge_tree" = "$head_tree" ] || return 1
    green="$(ci_green_url_for "$head")" || return 1
    url="${green%%$'\t'*}"
    runid="${green#*$'\t'}"
    ok "$WORKFLOW is green for the release pull request #$PR_NUM (same tree as $(printf '%.7s' "$SHA")): $url"
    release_log "CI reuse PR #$PR_NUM run ${runid:-?} $url tree $merge_tree merge $SHA head $head"
    return 0
}

# ci_probe -> one line, "STATE<TAB>DETAIL<TAB>URL<TAB>RUN-ID<TAB>NOTE", from a
# single look at GitHub. STATE is the only thing gate_ci branches on:
#   green    a completed, successful run for this exact commit
#   red      a completed run that concluded anything else (DETAIL)
#   pending  a run that is queued or going (DETAIL), or a check suite for the
#            commit that has not finished while the run index catches up
#   lagging  CI has finished for the commit, but no run for it is listed yet
#   none     GitHub has never seen CI for this commit
# NOTE is a line for the reader when the commit has more than one run, or "-".
# Split out of gate_ci so the waiting loop asks the same question every time
# and there is one place where a GitHub answer becomes a state.
ci_probe() {
    local rows status conclusion url runid suites done_n all_n
    local tab green_row pend_row red_row descs n note
    # The run is found WITHOUT --branch, and the branch is matched in jq
    # instead. GitHub's branch filter is served from an index that LAGS: minutes
    # after two merges landed on main, `gh run list --branch main` and the REST
    # call behind it both still ended at the run before them, while the
    # unfiltered listing had all three. A gate that cannot see the newest run
    # refuses every release cut promptly after a merge -- and it refused with
    # "push the commit and wait for it" about a commit that was already pushed
    # and already tested, which is the one answer it must never give. --limit is
    # generous for the same reason: the run has to be in the page we ask for.
    rows="$(gh run list --repo "$SLUG" --limit 100 \
                --json workflowName,headSha,headBranch,status,conclusion,url,databaseId \
                --jq ".[] | select(.workflowName == \"$WORKFLOW\" and .headSha == \"$SHA\" and .headBranch == \"$DEF\") | [.status, (if ((.conclusion // \"\") == \"\") then \"-\" else .conclusion end), .url, .databaseId] | @tsv" 2>/dev/null)"
    if [ -n "$rows" ]; then
        # "-" for a field GitHub leaves empty, and NO empty field in anything
        # this function prints, because TAB is IFS whitespace: `read` with
        # IFS=TAB collapses a run of tabs into one delimiter, so an empty field
        # does not arrive empty -- it shifts every field after it along. That
        # is what dropped the run URL out of "the run is in_progress. Wait for
        # it:" for a run still going, whose conclusion is empty: url was read
        # from the field after the gap and came out blank.
        # A commit can have SEVERAL runs of one workflow: a re-run, or a
        # workflow_dispatch on top of the run the push made. Taking the newest
        # row was wrong -- a cancelled dispatch fired after a green push run
        # masked it, and the gate refused a commit the suite had passed. The
        # question this gate asks is "has THIS commit passed CI", so a green
        # run answers it whatever landed afterwards: same commit, same tree,
        # and the suite already said yes. Order of preference, and the rows
        # arrive newest first: green, then one still going (worth waiting for),
        # then red. Nothing is hidden -- NOTE names every run when there is
        # more than one, so a green verdict next to a cancelled re-run is on
        # screen rather than quietly dropped.
        tab="$(printf '\t')"
        green_row=""; pend_row=""; red_row=""; descs=""; n=0
        while IFS="$tab" read -r status conclusion url runid; do
            [ -n "$status" ] || continue
            n=$((n + 1))
            if [ "$status" != completed ]; then
                descs="$descs, $status"
                [ -n "$pend_row" ] || pend_row="$(printf 'pending\t%s\t%s\t%s' "$status" "$url" "$runid")"
            elif [ "$conclusion" = success ]; then
                descs="$descs, success"
                [ -n "$green_row" ] || green_row="$(printf 'green\t%s\t%s\t%s' "$conclusion" "$url" "$runid")"
            else
                descs="$descs, $conclusion"
                [ -n "$red_row" ] || red_row="$(printf 'red\t%s\t%s\t%s' "$conclusion" "$url" "$runid")"
            fi
        done <<EOF_ROWS
$rows
EOF_ROWS
        note="-"
        [ "$n" -gt 1 ] && note="$n \"$WORKFLOW\" runs for this commit, newest first: ${descs#, }"
        printf '%s\t%s\n' "${green_row:-${pend_row:-$red_row}}" "$note"
        return
    fi
    # Do not claim there is no CI until the commit itself has been asked.
    # Check suites are keyed to the commit rather than listed per branch, so
    # they answer while the run index is still catching up. "CI has not run",
    # "CI is running and I cannot see the run yet" and "CI ran and I cannot see
    # it yet" need different answers from the developer: one means push, the
    # other two mean wait. That is why BOTH counts come back: a suite that has
    # not finished is a commit whose CI is under way, and the old count of
    # completed suites alone could not tell it from a commit CI never saw.
    suites="$(gh api "repos/$SLUG/commits/$SHA/check-suites" \
                  --jq '[([.check_suites[] | select(.status == "completed")] | length), (.check_suites | length)] | @tsv' 2>/dev/null)"
    IFS="$(printf '\t')" read -r done_n all_n <<EOF_SUITES
$(printf '%s\n' "$suites" | head -1)
EOF_SUITES
    case "$done_n" in ''|*[!0-9]*) done_n=0 ;; esac
    case "$all_n"  in ''|*[!0-9]*) all_n=0 ;; esac
    if [ "$all_n" -gt "$done_n" ]; then
        printf 'pending\tnot in the run list yet\t-\t-\t-\n'
    elif [ "$done_n" -gt 0 ]; then
        printf 'lagging\tfinished, but not in the run list yet\t-\t-\t-\n'
    else
        printf 'none\t-\t-\t-\t-\n'
    fi
}

# gate_ci -> ok, or gate_fail. It waits out a run that has not finished, for at
# most $CI_WAIT seconds, because CI is the one gate a developer cannot fix and
# can only outlast: this repo's runs take about twenty minutes. It NEVER waits
# on a verdict. A red run, and a commit CI has never seen, are refused on the
# first look exactly as they were before the wait existed, so the wait cannot
# turn a red commit into a tag; --skip-ci is still the only way past the gate.
gate_ci() {
    local probe state detail url runid note nap left
    local waited=0 last_seen="" last_report=0 last_note=""
    if ci_try_reuse_pr_run; then
        return
    fi
    while :; do
        probe="$(ci_probe)"
        IFS="$(printf '\t')" read -r state detail url runid note <<EOF_PROBE
$probe
EOF_PROBE
        # ci_probe writes "-" where it has nothing, so that no field it prints
        # is empty; see the comment there for why an empty one cannot survive.
        [ "$url" = - ] && url=""
        [ "$runid" = - ] && runid=""
        # Said once per distinct value: during a wait this would otherwise
        # repeat every poll, and the whole point of it is to be read.
        if [ "$note" != - ] && [ "$note" != "$last_note" ]; then
            info "$note"
            last_note="$note"
        fi
        case "$state" in
            green)
                [ "$waited" -gt 0 ] && info "the run finished after a $(dur_human "$waited") wait"
                ok "$WORKFLOW is green for $(printf '%.7s' "$SHA"): $url"
                return
                ;;
            red)
                gate_fail ci "the \"$WORKFLOW\" run for this commit concluded $detail: $url${runid:+
       The failing jobs: gh run view $runid --repo $SLUG --log-failed}"
                return
                ;;
            none)
                # Only a FIRST look may say CI has never seen this commit. Once
                # the wait has started, a run that drops out of the listing is
                # the lagging index ci_probe describes, not an unpushed commit:
                # refusing here would contradict the probe that just saw it.
                if [ "$waited" -eq 0 ]; then
                    gate_fail ci "no \"$WORKFLOW\" run for $(printf '%.7s' "$SHA") on $DEF.
       CI is the test gate: it runs the suite on Linux for the exact
       commit being tagged. Push the commit and wait for it, or pass --skip-ci."
                    return
                fi
                state=lagging
                detail="not in the run list yet"
                ;;
        esac

        # pending or lagging: unfinished, so nothing but time can change the
        # answer. With no budget this is where the gate used to stop, and the
        # two messages below are the ones it stopped with.
        if [ "$CI_WAIT" -eq 0 ]; then
            # No URL means the state came from the commit's check suites rather
            # than from a listed run, so there is nothing to point the reader at
            # and "wait for it: <nothing>" would be the wrong message.
            if [ "$state" = lagging ] || [ -z "$url" ]; then
                gate_fail ci "$(printf '%.7s' "$SHA") has a check suite, but no \"$WORKFLOW\" run
       for it came back in the run list -- GitHub's run index is behind. Give it
       a minute and run this again; do not reach for --skip-ci for this."
            else
                gate_fail ci "the \"$WORKFLOW\" run for this commit is $detail. Wait for it: $url"
            fi
            return
        fi

        if [ "$waited" -ge "$CI_WAIT" ]; then
            gate_fail ci "the \"$WORKFLOW\" run for this commit is still $detail after waiting $(dur_human "$waited"): ${url:-no run URL yet}
       Nothing was created, and nothing is half-done: run this again when CI is
       green.${runid:+
       Watch it: gh run watch $runid --repo $SLUG}
       A longer wait is release.ci_wait_seconds, or --wait-ci=SECONDS."
            return
        fi

        # One line per state change, and otherwise one a minute: a half-hour
        # wait must never look like a hung script, and must not scroll either.
        left=$((CI_WAIT - waited))
        if [ "$state$detail" != "$last_seen" ] || [ $((waited - last_report)) -ge 60 ]; then
            info "waiting for $WORKFLOW: $detail ($(dur_human "$waited") waited, $(dur_human "$left") left)${url:+ $url}"
            last_seen="$state$detail"
            last_report="$waited"
        fi

        nap="$CI_POLL"
        [ "$nap" -gt "$left" ] && nap="$left"
        sleep "$nap"
        waited=$((waited + nap))
    done
}

# The README rule in plugins/gu/libexec/CONVENTIONS.md: any change landing
# on the default branch runs `gu readme` first. Advisory here, never a refusal:
# the range below is everything the notes describe, and a docs heuristic must
# not be able to block a release.
gate_readme() {
    local range out findings
    if [ "$BACKEND_KIND" = gh ]; then
        warn "README check skipped (gh backend): gu readme needs a checkout."
        return
    fi
    if [ ! -x "$_REL_DIR/plugins/gu/bin/gu" ]; then
        warn "plugins/gu/bin/gu is not executable here, so the README check was skipped"
        return
    fi
    if [ -z "$LAST_TAG" ]; then
        info "readme: first release, no previous tag to diff from (skipped)"
        return
    fi
    range="$LAST_TAG..refs/remotes/origin/$DEF"
    out="$(bash "$_REL_DIR/plugins/gu/bin/gu" readme "$range" 2>&1)"
    findings="$(printf '%s\n' "$out" | grep -E '^(MISSING|STALE|BROKEN):' || true)"
    if [ -z "$findings" ]; then
        ok "gu readme is clean over $range"
        return
    fi
    warn "gu readme has findings over $range:"
    printf '%s\n' "$findings" | sed 's/^/       /' >&2
    if ! confirm "Continue the release with these README findings?" N; then
        die "stopped so the docs can be fixed first. Nothing was created."
    fi
}

# ---- step 3-8: run the gates ------------------------------------------------
SHA=""
LAST_TAG=""
RANGE_END="refs/remotes/origin/$DEF"
if [ "$RESUME" = release ]; then
    step "Gates"
    info "skipped: $TAG is already on origin, so there is nothing left to gate"
    SHA="$(remote_tag_sha "$TAG")"
    # Only needed if the notes have to be rebuilt (someone cleared .git, or the
    # tag was pushed from another machine): they must then cover what the tag
    # describes, not everything merged up to the current tip.
    backend_op sync_tags
    LAST_TAG="$(backend_op last_tag "refs/tags/$TAG" "$TAG")"
    RANGE_END="refs/tags/$TAG"
else
    backend_op prepare_resume
    step "Worktree"
    backend_op gate_worktree
    [ -n "$SHA" ] || die "the worktree gate refused; nothing was created.${GATE_FAILS:+ (failed:${GATE_FAILS})}"
    LAST_TAG="$(backend_op last_tag "refs/remotes/origin/$DEF")"
    info "last release: ${LAST_TAG:-none}"

    step "Secret and PII scan"
    gate_scan
    step "Shell syntax and shellcheck"
    if gate_on lint; then gate_lint; else warn "lint gate skipped (--skip-lint)"; fi
    step "Gate guards"
    gate_tests
    step "CI on the commit being tagged"
    if gate_on ci; then
        gate_ci
    else
        warn "CI gate skipped (--skip-ci): $(printf '%.7s' "$SHA") on $DEF goes out without a green run."
    fi

    # Last, and only when the rest passed: these take far longer than any
    # other gate, and a release that is already refused does not need them.
    if gate_on macos && [ -z "$GATE_FAILS" ]; then
        step "macOS checks on this machine"
        gate_macos
    fi

    if [ -n "$GATE_FAILS" ]; then
        die "the gates refused:${GATE_FAILS}. Nothing was created. Fix them and run this again."
    fi

    step "README and docs"
    if gate_on readme; then gate_readme; else warn "README check skipped (--skip-readme)"; fi
fi

# ---- step 9: version --------------------------------------------------------
# merged_rows -> one "number|title|labels" row per merged pull request since the
# last tag, falling back to commit subjects when gh cannot answer. Same shape
# the bump and notes blocks below expect.
merged_rows() {
    local since rows subjects
    subjects="$(backend_op log_subjects "$LAST_TAG" "$RANGE_END")"
    if [ "$NOTES_FROM" = pr ] && [ "$GH_NEEDED" -eq 1 ]; then
        since=""
        [ -n "$LAST_TAG" ] && since="merged:>=$(backend_op commit_date "$LAST_TAG")"
        rows="$(gh pr list --repo "$SLUG" --state merged --base "$DEF" --limit 200 \
                    ${since:+--search "$since"} --json number,title,labels,mergedAt \
                    --jq '.[] | "\(.number)|\(.title)|\([.labels[].name]|join(","))|\(.mergedAt // "")"' 2>/dev/null)"
        [ -n "$rows" ] && { printf '%s\n' "$rows"; return 0; }
        warn "gh listed no merged pull requests; falling back to commit subjects"
    fi
    printf '%s\n' "$subjects" | sed 's/^/-|/; s/$/|/'
}

# next_version ROWS -> the version the rows imply, from the last tag.
# The bump, the first release, and the prefix all live in release-notes.bash,
# which `gu release` sources too. The major is SCHEMA_X, never the rows.
next_version() {
    local prs="$1" out rc
    out="$(release_notes_next "$LAST_TAG" "$TAG_PREFIX" "$SCHEMA_X" "$prs")"; rc=$?
    [ "$rc" -eq 0 ] || die "$(release_notes_next_error "$rc" "$LAST_TAG" "$TAG_PREFIX" "$SCHEMA_X" "$SCHEMA_SRC")"
    printf '%s' "$out"
}

# check_requested_version -> die unless --version agrees with the schema: X must
# be the last tag's major or one higher (when the last tag is X.Y.Z), and the
# version's major must be X. Only a NEW release goes through this; resuming a
# tag that already exists does not, because that tag is what it is.
check_requested_version() {
    local rc=0
    if [ -n "$LAST_TAG" ]; then
        # The rows are irrelevant here; only X against the last tag is asked.
        release_notes_next "$LAST_TAG" "$TAG_PREFIX" "$SCHEMA_X" "" >/dev/null; rc=$?
        case "$rc" in
            0|1) ;;      # 1: the last tag is not PREFIX X.Y.Z; --version is how to get past that
            *) die "$(release_notes_next_error "$rc" "$LAST_TAG" "$TAG_PREFIX" "$SCHEMA_X" "$SCHEMA_SRC")" ;;
        esac
    fi
    release_notes_version_major_ok "$SCHEMA_X" "$VERSION" \
        || die "--version $WANT_VERSION has major ${VERSION%%.*}, but the major is $SCHEMA_X ($SCHEMA_SRC). The major comes only from release_schema.X: raise it in release.yaml, or pass --major=${VERSION%%.*} --minor=auto --patch=auto for this run."
}

ROWS=""
if [ -z "$RESUME" ]; then
    step "Version"
    release_pr_prepare
    if [ -z "$LAST_TAG" ] && [ -n "$LAST_RELEASE_VERSION" ]; then
        LAST_TAG="${TAG_PREFIX}${LAST_RELEASE_VERSION}"
    fi
    if [ -z "$(printf '%s\n' "$ROWS" | grep '[^|[:space:]]')" ]; then
        ok "nothing has merged since ${LAST_TAG:-the start}; there is nothing to release"
        exit 0
    fi
    info "schema: X=$SCHEMA_X, Y=auto, Z=auto ($SCHEMA_SRC)"
    if [ -n "$WANT_VERSION" ]; then
        check_requested_version
        info "version $VERSION (you asked for it)"
    else
        set -- $(next_version "$ROWS")
        VERSION="$1"; shift
        info "version $VERSION ($*), from ${LAST_TAG:-no previous tag}"
        BREAKING_ROWS="$(release_notes_breaking "$ROWS")"
        if [ -n "$BREAKING_ROWS" ]; then
            warn "breaking changes that are not features carry no major bump: only release_schema.X changes the major. They are listed under Breaking in the notes:"
            printf '%s\n' "$BREAKING_ROWS" | sed 's/^/         /' >&2
        fi
    fi
    TAG="$TAG_PREFIX$VERSION"

    # Never go backwards, and never reuse a tag.
    [ -z "$(local_tag_sha "$TAG")" ]  || die "tag $TAG already exists here. Pass a different --version, or remove it: git tag -d $TAG"
    [ -z "$(remote_tag_sha "$TAG")" ] || die "tag $TAG already exists on origin. Release the next version instead."
    if [ -n "$LAST_TAG" ]; then
        local_newer="$(printf '%s\n%s\n' "$(normalize_version "$LAST_TAG")" "$VERSION" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)"
        [ "$local_newer" = "$VERSION" ] && [ "$VERSION" != "$(normalize_version "$LAST_TAG")" ] \
            || die "$VERSION is not newer than the last release $LAST_TAG."
    fi
    if ! confirm "Release $SLUG $TAG from $(printf '%.7s' "$SHA")?" Y; then
        ok "stopped. Nothing was created."
        exit 0
    fi
fi

# ---- step 10: notes ---------------------------------------------------------
NOTES="$NOTES_DIR/notes-$TAG.md"
MSG="$NOTES_DIR/msg-$TAG.txt"

write_notes() {
    release_notes_render "$1"
}

# The notes are public the moment the release is. Check them against the same
# blocklist and email patterns bin/env-scan uses, rather than a second idea of
# what must not be published.
notes_sanity() {
    local f="$1" hits pat
    pat="$(blocklist_pattern "$_REL_DIR")" \
        || die "stopped: the blocklist cannot be used (above), so the notes are unchecked. They are at $f; fix the list and re-run."
    hits=""
    [ -n "$pat" ] && hits="$(grep -nEi -- "$pat" "$f" 2>/dev/null || true)"
    hits="$hits$(grep -nE -- "$EMAIL_RE" "$f" 2>/dev/null || true)"
    [ -n "$(printf '%s' "$hits" | tr -d '[:space:]')" ] || return 0
    warn "the notes match your blocklist or carry an email address, and a release is public:"
    printf '%s\n' "$hits" | sed 's/^/       /' >&2
    confirm "Publish these notes anyway?" N || die "stopped. The notes are at $f; edit them and re-run with --notes-file \"$f\"."
}

step "Release notes"
if [ -n "$NOTES_IN" ]; then
    [ -f "$NOTES_IN" ] || die "--notes-file $NOTES_IN does not exist"
    grep -q '[^[:space:]]' "$NOTES_IN" || die "--notes-file $NOTES_IN is empty"
    cp "$NOTES_IN" "$NOTES" || die "cannot copy $NOTES_IN to $NOTES"
    info "using $NOTES_IN"
elif [ -s "$NOTES" ] && [ -n "$RESUME" ]; then
    info "reusing the notes from the interrupted run: $NOTES"
else
    [ -n "$ROWS" ] || ROWS="$(merged_rows)"
    write_notes "$ROWS" > "$NOTES" || die "cannot write $NOTES"
    grep -q '[^[:space:]]' "$NOTES" || die "the generated notes are empty; write them yourself and pass --notes-file"
    info "written to $NOTES"
fi
printf '\n%s\n' "-------- $TAG --------"
cat "$NOTES"
printf '%s\n\n' "----------------------"
notes_sanity "$NOTES"
{ printf '%s %s\n\n' "$SLUG" "$TAG"; cat "$NOTES"; } > "$MSG" || die "cannot write $MSG"

# ---- step 10b: the release pull request ------------------------------------
# The changelog commit cannot land on the default branch except through a
# pull request. The tag is cut from the merge commit, so this happens first.
case "$RESUME" in
    ""|pr)
        step "Release pull request"
        release_pr_flow
        ;;
esac

# ---- step 11: tag -----------------------------------------------------------
if [ "$RESUME" != release ]; then
    macos_cover_tag
    step "Tag"
    if [ -n "$(local_tag_sha "$TAG")" ]; then
        info "$TAG already exists here at $(printf '%.7s' "$(local_tag_sha "$TAG")")"
        [ "$(local_tag_sha "$TAG")" = "$SHA" ] \
            || die "$TAG is at $(printf '%.7s' "$(local_tag_sha "$TAG")") but $DEF is at $(printf '%.7s' "$SHA").
       This script does not move a tag. Either release the next version, or
       drop the local tag and start over: git tag -d $TAG"
    else
        if ! confirm "Create the annotated tag $TAG at $(printf '%.7s' "$SHA")? (undo with: git tag -d $TAG)" Y; then
            if [ -n "$PR_NUM" ]; then
                ok "stopped before the tag. PR #$PR_NUM is already merged."
            else
                ok "stopped. Nothing was created."
            fi
            exit 0
        fi
        # The tag is the step after the merge, and git can have stopped working
        # while CI was waited for. Ask again, and take the next backend if so.
        release_backend_recheck "$( [ -n "$PR_NUM" ] && printf 'PR #%s is merged. ' "$PR_NUM")Nothing is tagged."
        backend_op tag_create
    fi
fi

# ---- step 12: push ----------------------------------------------------------
if [ -z "$(remote_tag_sha "$TAG")" ]; then
    step "Push the tag"
    # confirm_danger never answers itself: -y and a missing terminal both mean
    # no. That is the property this step wants, because a pushed tag cannot be
    # taken back - so an unattended run has to say --allow-push.
    if [ "$DRY" -eq 1 ]; then
        printf '  [dry-run] %s\n' "$(backend_op tag_publish_text)"
    elif [ "$ALLOW_PUSH" -eq 1 ]; then
        info "pushing $TAG (--allow-push)"
        release_backend_recheck "The tag $TAG is made but not pushed."
        backend_op tag_publish
    elif confirm_danger \
            "  About to push $TAG to $SLUG. This is the point of no return:" \
            "  a pushed tag is public, so it is never moved or" \
            "  deleted afterwards - a mistake is fixed with the next release." \
            ${PUBLISH_WORKFLOW:+"  The push starts $PUBLISH_WORKFLOW, which publishes the release."}; then
        release_backend_recheck "The tag $TAG is made but not pushed."
        backend_op tag_publish
    else
        warn "not pushed. $TAG exists here only."
        info "Finish it later with:   ./create_release.sh --version $TAG"
        info "Or abandon it with:     git tag -d $TAG"
        exit 0
    fi
else
    step "Push the tag"
    ok "$TAG is already on origin"
fi

# ---- step 12b: the tarball --------------------------------------------------
# dist/<name>-<version>.tar.gz and its .sha256, built from the tag so it is
# exactly what was pushed. Local only: this script does not attach it to a
# GitHub release. It runs after the push, so the tag is already public if it fails,
# and it also runs under --tag-only, which only skips the GitHub release.
# With release.tarball_manifest it holds that file list, under the manifest's
# name; without it, the whole tag under the repo's name. The manifest is read
# from the tag. --dry-run has no tag yet, so it reads HEAD.
step "Tarball"
TARBALL_NAME="${SLUG##*/}-$VERSION"
TARBALL_PATHS=(.)
TARBALL_BY_HAND="git archive --format=tar --prefix=$TARBALL_NAME/ $TAG | gzip -n > dist/$TARBALL_NAME.tar.gz"
if [ -n "$TARBALL_MANIFEST" ]; then
    MANIFEST_REF="$TAG"; [ "$DRY" -eq 0 ] || MANIFEST_REF=HEAD
    release_tarball_manifest_load "$MANIFEST_REF" "$TARBALL_MANIFEST" \
        || die "the tag $TAG is pushed, but $TARBALL_MANIFEST at $MANIFEST_REF cannot be used, so
       there is no tarball and no GitHub release yet. The tag does not change, so
       a fixed manifest goes into the next version. To publish this one:
         gh release create $TAG --repo $SLUG --verify-tag --title $TAG --notes-file $NOTES${PUBLISH_WORKFLOW:+
       ($PUBLISH_WORKFLOW reads the same manifest, so its run fails too.)}"
    TARBALL_NAME="$TARBALL_MANIFEST_NAME-$VERSION"
    TARBALL_PATHS=("${TARBALL_MANIFEST_FILES[@]}")
    TARBALL_BY_HAND="scripts/build-tarball.sh --ref $TAG"
fi
release_tarball_build "$TAG" "$TARBALL_NAME" "$_REL_DIR/dist" "${TARBALL_PATHS[@]}" \
    || die "the tag $TAG is pushed, but the tarball was not built.
       Nothing is lost: re-run ./create_release.sh --version $TAG and it will
       build only what is left (this tarball, then the GitHub release), or
       do it by hand from the repo root:
         $TARBALL_BY_HAND"

# ---- step 13: the GitHub release -------------------------------------------
if [ "$TAG_ONLY" -eq 1 ]; then
    step "Done"
    ok "$TAG is tagged and pushed (--tag-only, so no GitHub release)"
    release_log "RELEASE $SLUG $TAG $(printf '%.7s' "$SHA") tag-only"
    exit 0
fi

step "GitHub release"
if [ -n "$PUBLISH_WORKFLOW" ] && ! release_exists "$TAG"; then
    if [ "$DRY" -eq 1 ]; then
        printf '  [dry-run] the pushed tag starts %s, which creates the release\n' "$PUBLISH_WORKFLOW"
    else
        RUN="$(publish_run "$TAG")"
        IFS=$'\t' read -r run_status run_conclusion run_url run_id <<<"$RUN"
        if [ -z "$RUN" ]; then
            info "$PUBLISH_WORKFLOW creates the release once CI is green for this commit."
            info "Watch it: gh run list --repo $SLUG --workflow $PUBLISH_WORKFLOW"
        elif [ "$run_status" = completed ] && [ "$run_conclusion" != success ]; then
            die "$TAG is pushed, but its $PUBLISH_WORKFLOW run concluded $run_conclusion: $run_url
       Fix the cause it names, then: gh run rerun $run_id --failed --repo $SLUG"
        else
            info "$PUBLISH_WORKFLOW is $run_status: $run_url"
            info "Watch it: gh run watch $run_id --repo $SLUG"
        fi
        release_log "RELEASE $SLUG $TAG $(printf '%.7s' "$SHA") publishing by $PUBLISH_WORKFLOW"
    fi
    step "Done"
    if [ "$DRY" -eq 1 ]; then
        ok "dry run finished. Nothing was tagged, pushed or published."
    else
        ok "$SLUG $TAG is tagged and pushed; $PUBLISH_WORKFLOW publishes it"
    fi
    exit 0
fi
if release_exists "$TAG"; then
    ok "the release for $TAG already exists: $(gh release view "$TAG" --repo "$SLUG" --json url --jq .url 2>/dev/null)"
else
    GH_ARGS=(release create "$TAG" --repo "$SLUG" --verify-tag --title "$TAG" --notes-file "$NOTES")
    [ "$RELEASE_DRAFT" -eq 1 ]      && GH_ARGS+=(--draft)
    [ "$RELEASE_PRERELEASE" -eq 1 ] && GH_ARGS+=(--prerelease)
    if confirm "Create the GitHub release for $TAG?$( [ "$RELEASE_DRAFT" -eq 1 ] && printf ' (as a draft)')" Y; then
        if [ "$DRY" -eq 1 ]; then
            printf '  [dry-run] gh %s\n' "${GH_ARGS[*]}"
        else
            gh "${GH_ARGS[@]}" || die "the tag $TAG is pushed, but the release was not created.
       Nothing is lost: re-run ./create_release.sh and it will create only the
       release, or do it by hand:
         gh ${GH_ARGS[*]}"
            ok "released $TAG"
        fi
    else
        warn "the release was not created, but $TAG is on origin."
        info "Finish it later with: ./create_release.sh --version $TAG"
        exit 0
    fi
fi

# ---- step 14: done ----------------------------------------------------------
step "Done"
if [ "$DRY" -eq 1 ]; then
    ok "dry run finished. Nothing was tagged, pushed or published."
    exit 0
fi
release_log "RELEASE $SLUG $TAG $(printf '%.7s' "$SHA")"
ok "$SLUG $TAG is tagged, pushed and released"
printf '\n%s\n' "Published: https://github.com/$SLUG/releases/tag/$TAG"
printf '\nSee docs/release.md.\n'
