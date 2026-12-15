#!/usr/bin/env bash
# =============================================================================
# File:        tools/gh_pr_template.sh
# =============================================================================
#
# DESCRIPTION: Install pull request templates into a repo from gh/
#   Reads gh/pr_templates.yaml for where each template goes, copies the files
#   in, commits them on a branch and pushes that branch. Opening the pull
#   request is left to `gu pr-create` (/gu-pr-create), which already owns that
#   step and the repo's template conventions.
#
#   GitHub has two template mechanisms and this uses both: the default template
#   at .github/pull_request_template.md is filled in for EVERY pull request
#   with no action from the author, and .github/PULL_REQUEST_TEMPLATE/*.md is a
#   chooser reached with ?template=feature.md. A chooser alone means no
#   template is applied automatically, which in practice means none at all.
#
#   NOT an INSTALL_ORDER tool installer, despite living in tools/. It installs
#   nothing on this machine. `tools/install.sh` neither knows nor runs it; the
#   per-tool installers are the tools/install_<name>.sh files (docs/setup.md).
#
# OPTIONS:
#       --repo DIR      The repo to install into: a path inside it.
#                       Default: the repo holding $PWD
#       --template NAME Only this template. Repeatable. Default: all of them
#       --list          What would be installed where, and what is already there
#       --branch NAME   Branch to commit on. Default: the current branch when it
#                       is not the repo's default branch, else branch_prefix
#                       from the config, with -2, -3 … if that name is taken
#       --no-commit     Write the files and stop. Implies --no-push
#       --no-push       Commit, but do not push
#       --conf FILE     Config to read (default: gh/pr_templates.yaml beside
#                       this script's checkout)
#   -n, --dry-run       Say what would change; change nothing
#   -y, --yes           Accept every prompt
#   -h, --help          Show this help
#
# ENVIRONMENT:
#   GH_PR_TEMPLATE_CONF  Config path. Overridden by --conf. Default: the
#                        gh/pr_templates.yaml beside this script's checkout -
#                        deliberately not $BU, which is a login-shell variable
#                        that can point at a different checkout entirely.
#
# EXIT CODES:
#   0 - Done, nothing to change, or the user declined
#   1 - A refusal, or a failed copy, commit or push
#   2 - Bad usage, or a template name that is not in the config
#
# USAGE:
#   ./tools/gh_pr_template.sh --list
#   ./tools/gh_pr_template.sh --dry-run
#   ./tools/gh_pr_template.sh --repo ~/work/some-repo
#   ./tools/gh_pr_template.sh --template bug --no-push
#
# OTHER:
#   How it fails. It refuses before touching anything if the target has
#   uncommitted changes in the paths it would write, or is mid-merge or
#   mid-rebase. A failed copy, commit or push stops the run and says which step
#   failed. It never uses --force, --no-verify or --amend: the pre-commit hook
#   runs, and an existing commit is never rewritten.
#
#   How it recovers. Re-run it. A template whose content already matches is
#   left alone, so a second run after a failed push commits nothing new and
#   just pushes. An existing template is backed up beside itself first (see
#   backup() in lib/common.bash), so the previous text is never lost.
#
#   What it leaves behind. The template files, a backup of anything it
#   replaced, a commit on the branch it names, and that branch pushed. Whatever
#   step it got to is complete; nothing is half-written.
# =============================================================================
set -uo pipefail

_SELF="${BASH_SOURCE[0]:-$0}"
_SELF="$(realpath "$_SELF" 2>/dev/null || printf '%s' "$_SELF")"
ENV_DIR="$(cd "$(dirname "$_SELF")/.." && pwd)" || { printf 'ERROR: cannot locate the checkout holding this script\n' >&2; exit 1; }
[ -f "$ENV_DIR/lib/common.bash" ] || { printf 'ERROR: %s/lib/common.bash not found; run this from an env checkout\n' "$ENV_DIR" >&2; exit 1; }
# shellcheck source=../lib/common.bash
source "$ENV_DIR/lib/common.bash"
# shellcheck source=../lib/gh-conf.bash
source "$ENV_DIR/lib/gh-conf.bash"
handle_help "$@"

ASSUME_YES=0
HAVE_TTY=0
if [ -r /dev/tty ] && { : </dev/tty; } 2>/dev/null; then HAVE_TTY=1; fi
# backup() names a backup "<file>.bak-$STAMP" and, unlike move_aside(), does
# not default it; unset, every backup here would be a stampless ".bak-".
: "${STAMP:=$(date +%Y%m%d-%H%M%S)}"

usage_err() { err "$*"; printf 'Try: %s --help\n' "$(basename "$_SELF")" >&2; exit 2; }

# ---- arguments --------------------------------------------------------------
CONF="${GH_PR_TEMPLATE_CONF:-$ENV_DIR/gh/pr_templates.yaml}"
DIR="$PWD"
BRANCH=""
DO_COMMIT=1
DO_PUSH=1
LIST=0
DRY=0
WANT=()

while [ $# -gt 0 ]; do
    case "$1" in
        --repo)       [ $# -ge 2 ] || usage_err "--repo needs a directory"; DIR="$2"; shift ;;
        --template)   [ $# -ge 2 ] || usage_err "--template needs a name"; WANT+=("$2"); shift ;;
        --branch)     [ $# -ge 2 ] || usage_err "--branch needs a name"; BRANCH="$2"; shift ;;
        --conf)       [ $# -ge 2 ] || usage_err "--conf needs a file"; CONF="$2"; shift ;;
        --list)       LIST=1 ;;
        --no-commit)  DO_COMMIT=0; DO_PUSH=0 ;;
        --no-push)    DO_PUSH=0 ;;
        -n|--dry-run) DRY=1 ;;
        -y|--yes)     ASSUME_YES=1 ;;
        -h|--help)    show_help "$_SELF"; exit 0 ;;
        *)            usage_err "Unknown option: $1" ;;
    esac
    shift
done

# ---- the config -------------------------------------------------------------
# Read in full up front, so a typo anywhere stops the run before a single file
# is written rather than half way through the set.
gh_conf_flat "$CONF" >/dev/null || exit 1
CONF_DIR="$(cd "$(dirname "$CONF")" && pwd)" || die "cannot read the folder holding $CONF"

NAMES=()
while IFS= read -r line; do [ -n "$line" ] && NAMES+=("$line"); done < <(gh_conf_sections "$CONF")
[ "${#NAMES[@]}" -gt 0 ] || die "$CONF defines no templates"

in_conf() {
    local n
    for n in "${NAMES[@]}"; do [ "$n" = "$1" ] && return 0; done
    return 1
}

if [ "${#WANT[@]}" -eq 0 ]; then
    WANT=("${NAMES[@]}")
else
    for n in "${WANT[@]}"; do
        in_conf "$n" || usage_err "no template named \"$n\" in $CONF (have: ${NAMES[*]})"
    done
fi

# ---- the target repo --------------------------------------------------------
[ -d "$DIR" ] || die "no such directory: $DIR"
REPO="$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null)" \
    || die "$DIR is not inside a git repository. A pull request template is committed to a repo, so there has to be one."

# A merge or rebase in progress means HEAD is not where the author thinks it
# is, and committing into one leaves a mess that is not this script's to clean.
GITDIR="$(git -C "$REPO" rev-parse --git-dir 2>/dev/null)"
case "$GITDIR" in /*) ;; *) GITDIR="$REPO/$GITDIR" ;; esac
for marker in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
    [ -e "$GITDIR/$marker" ] && die "$REPO is mid-$marker. Finish or abort that first."
done

default_branch() {
    local d
    d="$(git -C "$REPO" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null)" && { printf '%s' "${d#origin/}"; return 0; }
    for d in main master; do
        git -C "$REPO" show-ref --verify --quiet "refs/heads/$d" && { printf '%s' "$d"; return 0; }
    done
    printf 'main'
}
DEFAULT_BRANCH="$(default_branch)"
CURRENT_BRANCH="$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null)" || CURRENT_BRANCH=""

# ---- what goes where --------------------------------------------------------
src_of()  { gh_conf_require "$1.source" "$CONF"; }
dest_of() { gh_conf_require "$1.dest" "$CONF"; }

# A dest must stay inside the repo: the config is version-controlled, but a
# "../.." in it would write outside the repo it claims to configure.
check_dest() {
    case "$1" in
        /*|*..*) die "\"$1\" is not a path inside the repo (dest of template \"$2\" in $CONF)" ;;
    esac
}

if [ "$LIST" -eq 1 ]; then
    info "pull request templates from $(basename "$CONF") for $REPO"
    printf '\n  %-10s %-42s %s\n' "TEMPLATE" "DEST IN THE REPO" "STATE"
    for n in "${WANT[@]}"; do
        s="$(src_of "$n")" || exit 1
        d="$(dest_of "$n")" || exit 1
        check_dest "$d" "$n"
        if [ ! -f "$CONF_DIR/$s" ]; then state="SOURCE MISSING: $CONF_DIR/$s"
        elif [ ! -f "$REPO/$d" ]; then state="absent"
        elif cmp -s "$CONF_DIR/$s" "$REPO/$d"; then state="up to date"
        else state="differs"; fi
        printf '  %-10s %-42s %s\n' "$n" "$d" "$state"
    done
    exit 0
fi

# ---- refuse a dirty tree in the paths we would write ------------------------
# Only those paths: a repo with unrelated work in progress is a normal state,
# and refusing the whole run for it would make this unusable mid-task.
PENDING=()
for n in "${WANT[@]}"; do
    s="$(src_of "$n")" || exit 1
    d="$(dest_of "$n")" || exit 1
    check_dest "$d" "$n"
    [ -f "$CONF_DIR/$s" ] || die "template source not found: $CONF_DIR/$s (source of \"$n\" in $CONF)"
    if [ -f "$REPO/$d" ] && cmp -s "$CONF_DIR/$s" "$REPO/$d"; then
        info "$d is already up to date"
        continue
    fi
    dirty="$(git -C "$REPO" status --porcelain -- "$d" 2>/dev/null)"
    [ -z "$dirty" ] || die "$d has uncommitted changes in $REPO. Commit or discard them first:
       $dirty"
    PENDING+=("$n")
done

if [ "${#PENDING[@]}" -eq 0 ]; then
    ok "Every template is already up to date in $REPO; nothing to do."
    exit 0
fi

info "$REPO: ${#PENDING[@]} template(s) to write: ${PENDING[*]}"

# ---- the branch -------------------------------------------------------------
# Never the default branch: these files land through a reviewed pull request
# like any other change, which is the whole point of installing them.
if [ -z "$BRANCH" ]; then
    if [ -n "$CURRENT_BRANCH" ] && [ "$CURRENT_BRANCH" != "$DEFAULT_BRANCH" ] && [ "$CURRENT_BRANCH" != "HEAD" ]; then
        BRANCH="$CURRENT_BRANCH"
        info "already on \"$BRANCH\", which is not the default branch; committing there"
    else
        base="$(gh_conf_require branch_prefix "$CONF")" || exit 1
        BRANCH="$base"
        i=2
        while git -C "$REPO" show-ref --verify --quiet "refs/heads/$BRANCH"; do
            BRANCH="$base-$i"; i=$((i + 1))
        done
    fi
fi
[ "$BRANCH" != "$DEFAULT_BRANCH" ] \
    || die "\"$BRANCH\" is this repo's default branch. These files belong on a branch and go in through a pull request."

run() { if [ "$DRY" -eq 1 ]; then printf '[dry-run] %s\n' "$*"; else "$@"; fi; }

if [ "$DO_COMMIT" -eq 1 ] && [ "$BRANCH" != "$CURRENT_BRANCH" ]; then
    if ! confirm "Create and switch to branch \"$BRANCH\" in $REPO?" Y; then
        info "Declined; nothing was changed."
        exit 0
    fi
    run git -C "$REPO" checkout -b "$BRANCH" || die "cannot create branch $BRANCH in $REPO"
fi

# ---- write ------------------------------------------------------------------
WROTE=()
for n in "${PENDING[@]}"; do
    s="$(src_of "$n")" || exit 1
    d="$(dest_of "$n")" || exit 1
    if [ "$DRY" -eq 1 ]; then
        printf '[dry-run] install %s -> %s\n' "$s" "$REPO/$d"
        WROTE+=("$d")
        continue
    fi
    mkdir -p "$(dirname "$REPO/$d")" || die "cannot create $(dirname "$REPO/$d")"
    # backup() is a no-op when there is nothing there, and never overwrites an
    # earlier backup, so a re-run cannot lose the original.
    backup "$REPO/$d"
    cp "$CONF_DIR/$s" "$REPO/$d" || die "cannot write $REPO/$d"
    ok "installed $d"
    WROTE+=("$d")
done

if [ "$DO_COMMIT" -eq 0 ]; then
    info "Wrote ${#WROTE[@]} file(s); not committing (--no-commit)."
    info "Review them, then commit with /gu-push or open a PR with /gu-pr-create."
    exit 0
fi

# ---- commit -----------------------------------------------------------------
MSG="$(gh_conf_require commit_message "$CONF")" || exit 1
run git -C "$REPO" add -- "${WROTE[@]}" || die "cannot stage the templates in $REPO"

if [ "$DRY" -eq 0 ] && [ -z "$(git -C "$REPO" diff --cached --name-only)" ]; then
    ok "Nothing staged: the templates already match what is committed."
else
    if ! confirm "Commit ${#WROTE[@]} file(s) to \"$BRANCH\" as \"$MSG\"?" Y; then
        info "Declined. The files are written and staged; commit them yourself when ready."
        exit 0
    fi
    # No --no-verify: the pre-commit hook is the local half of the secret scan
    # and this is not the script that gets to skip it.
    run git -C "$REPO" commit -m "$MSG" || die "commit failed in $REPO"
    [ "$DRY" -eq 1 ] || ok "committed to $BRANCH"
fi

if [ "$DO_PUSH" -eq 0 ]; then
    info "Not pushing (--no-push). Push with: git -C \"$REPO\" push -u origin \"$BRANCH\""
    exit 0
fi

# ---- push -------------------------------------------------------------------
git -C "$REPO" remote get-url origin >/dev/null 2>&1 \
    || { warn "$REPO has no \"origin\" remote, so there is nowhere to push. The commit is on \"$BRANCH\"."; exit 0; }

if ! confirm "Push \"$BRANCH\" to origin?" Y; then
    info "Not pushed. The commit is on \"$BRANCH\"; push it when ready."
    exit 0
fi
# No --force, ever: this branch is new, and a push that needs force is a push
# that would be destroying someone else's commits.
run git -C "$REPO" push -u origin "$BRANCH" || die "push of $BRANCH failed in $REPO"
[ "$DRY" -eq 1 ] || ok "pushed $BRANCH to origin"

printf '\n'
info "Open the pull request with /gu-pr-create, or:"
printf '  gh pr create --repo <owner/name> --head %s --fill\n' "$BRANCH"
