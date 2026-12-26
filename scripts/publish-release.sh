#!/usr/bin/env bash
# =============================================================================
# File:        scripts/publish-release.sh
# =============================================================================
#
# DESCRIPTION: Publish the release of a pushed tag. .github/workflows/release.yml
#   runs it, one command per job, in this order:
#
#     check    the tag is vX.Y.Z and names the checked-out commit, that commit is
#              on the default branch, release.version_file,
#              release.version_json and every release.version_json_extra
#              file hold X.Y.Z, CHANGELOG.md has a section for
#              the tag, and release.workflow is green for the commit. A run that
#              is queued, going or not listed yet is waited for.
#     release  build the tarball and create the GitHub release with four assets:
#              <name>-<version>.tar.gz, its .sha256, install.sh and VERSION. The
#              release is a draft until all four are there.
#     formula  render the Homebrew formula from the published tarball and open a
#              pull request in release.tap. It never writes to that
#              repository's default branch.
#
# USAGE:
#   scripts/publish-release.sh check TAG [--wait-ci=SECONDS]
#   scripts/publish-release.sh release TAG
#   scripts/publish-release.sh formula TAG
#   scripts/publish-release.sh -h | --help
#
# OPTIONS:
#   --wait-ci=SECONDS  how long check waits for CI (default:
#                      release.ci_wait_seconds)
#
# ENVIRONMENT:
#   GH_TOKEN      what gh uses for this repository (in a workflow, its token)
#   TAP_TOKEN     formula only: a token that may write contents and pull requests
#                 in release.tap. It is handed to gh for the calls on that
#                 repository and to nothing else
#   RELEASE_REPO  OWNER/NAME of this repository (else release.repo, else origin)
#   RELEASE_CONF  path of release.yaml
#   RELEASE_ACTOR check only: the GitHub login that pushed the tag. Required
#                 when release.maintainers is set
#
# NEEDS: git, gh, shasum or sha256sum, base64. A full clone for check, so the
#   default branch is there to compare with.
#
# CONFIG: release.yaml: release_schema.tag_prefix, release.version_file,
#   version_json, version_json_extra, tarball_manifest, workflow, ci_reuse_pr_run,
#   ci_wait_seconds, ci_poll_seconds,
#   draft, prerelease, tap, tap_formula, tap_commit_name, tap_commit_email,
#   maintainers.
#
# EXIT CODES:
#   0 - Done, or there was nothing to do
#   1 - Not done; the reason and what to do are printed
#   2 - Bad usage
#
# STATE: the release of this repository and, in release.tap, one branch
#   <name>-<version> and its pull request. Nothing is kept locally: the working
#   folder is a temporary directory, removed on exit.
#
# FAILURE AND RECOVERY: every command looks at what is there before it writes,
#   so it can be run again after stopping anywhere.
#     - A release that is still a draft is completed, given this tag's notes and
#       then published.
#     - A published release keeps every asset it has: only missing ones are
#       added, because a formula or a user may already hold their checksums.
#     - A tap branch with an open pull request is updated only when its url or
#       sha256 differs; without one it is reset to the default branch first.
#     - A tap that already has this formula, or a newer version, is left alone.
#
# =============================================================================
set -uo pipefail

_SELF="${BASH_SOURCE[0]}"
REPO="$(cd "$(dirname "$_SELF")/.." && pwd)" || exit 1
# shellcheck source=../lib/common.bash
source "$REPO/lib/common.bash"
# shellcheck source=../lib/release-conf.bash
source "$REPO/lib/release-conf.bash"
# shellcheck source=../lib/release-tag.bash
source "$REPO/lib/release-tag.bash"
# shellcheck source=../lib/release-tarball.bash
source "$REPO/lib/release-tarball.bash"
handle_help "$@"

# Longest release body this sends. GitHub refuses one over 125000 characters.
NOTES_MAX=120000

usage_err() { err "$*"; printf 'Try: scripts/publish-release.sh --help\n' >&2; exit 2; }

# ---- arguments --------------------------------------------------------------
CMD=""
TAG=""
WAIT_CI=""
while [ $# -gt 0 ]; do
    case "$1" in
        --wait-ci=*) WAIT_CI="${1#--wait-ci=}"
                     case "$WAIT_CI" in ''|*[!0-9]*) usage_err "--wait-ci=SECONDS needs whole seconds" ;; esac ;;
        -h|--help)   show_help; exit 0 ;;
        -*)          usage_err "unknown option: $1" ;;
        *)           if [ -z "$CMD" ]; then CMD="$1"; elif [ -z "$TAG" ]; then TAG="$1"; else usage_err "too many arguments: $1"; fi ;;
    esac
    shift
done
case "$CMD" in check|release|formula) ;; *) usage_err "the command is check, release or formula" ;; esac
[ -n "$TAG" ] || usage_err "$CMD needs a tag"

# The token for the tap is taken out of the environment at once: no program this
# runs, other than the gh calls on the tap, has any use for it.
TAP_KEY="${TAP_TOKEN:-}"
unset TAP_TOKEN

# ---- settings ---------------------------------------------------------------
cd "$REPO" || die "cannot enter $REPO"
release_conf_validate || exit 1
TAG_PREFIX="$(release_conf_tag_prefix)" || exit 1
VERSION="${TAG#"$TAG_PREFIX"}"
[ "$TAG" = "$TAG_PREFIX$VERSION" ] && [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "$TAG is not a release tag: ${TAG_PREFIX}X.Y.Z"
VERSION_FILE="$(release_conf_require release.version_file)" || exit 1
MANIFEST="$(release_conf_require release.tarball_manifest)" || exit 1
RELEASE_DRAFT=0;      release_conf_bool release.draft      && RELEASE_DRAFT=1
RELEASE_PRERELEASE=0; release_conf_bool release.prerelease && RELEASE_PRERELEASE=1
SLUG="${RELEASE_REPO:-$(release_conf_get release.repo)}"
[ -n "$SLUG" ] || SLUG="$(release_conf_repo_slug "$(git config --get remote.origin.url 2>/dev/null)")"
case "$SLUG" in
    */*/*|*[!A-Za-z0-9._/-]*|/*|*/) die "the repo \"$SLUG\" is not OWNER/NAME" ;;
    */*) ;;
    *) die "cannot tell which GitHub repo this is; set RELEASE_REPO=OWNER/NAME" ;;
esac

SHA="$(git rev-parse --verify -q 'HEAD^{commit}')" || die "no commit is checked out"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gu-publish.XXXXXX")" || die "cannot create a scratch directory"
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# The tag on origin must still name this commit. A re-run of an old run, after
# the tag was deleted and pushed again elsewhere, must not publish the old one.
require_tag_here() {
    local listed at
    listed="$(git ls-remote origin "refs/tags/$TAG" "refs/tags/$TAG^{}")" || die "cannot ask origin for the tag $TAG"
    at="$(printf '%s\n' "$listed" | release_tag_peel "$TAG")"
    [ -n "$at" ] || die "origin has no tag $TAG"
    [ "$at" = "$SHA" ] || die "$TAG is $(printf '%.7s' "$at") on origin, but $(printf '%.7s' "$SHA") is checked out. Run the workflow of the tag as it is now."
}

package_name() {
    release_tarball_manifest_load "$SHA" "$MANIFEST" || exit 1
    NAME="$TARBALL_MANIFEST_NAME"
    ASSET="$NAME-$VERSION.tar.gz"
}

# changelog_section FILE: the lines under "## TAG", up to the next "## ".
changelog_section() {
    git show "$SHA:CHANGELOG.md" > "$WORK/CHANGELOG.md" 2>/dev/null || die "there is no CHANGELOG.md in $TAG"
    awk -v head="## $TAG" '
        $0 == head { on = 1; next }
        on && /^## / { on = 0 }
        on && (seen || $0 !~ /^[[:space:]]*$/) { seen = 1; print }
    ' "$WORK/CHANGELOG.md" > "$1" || die "cannot read CHANGELOG.md"
    grep '[^[:space:]]' "$1" >/dev/null || die "CHANGELOG.md in $TAG has no \"## $TAG\" section with something in it"
}

# ---- check ------------------------------------------------------------------
default_branch() {
    local b="${RELEASE_BRANCH:-}"
    if [ -z "$b" ]; then
        git ls-remote --symref origin HEAD > "$WORK/head" || die "cannot ask origin for its default branch"
        b="$(awk '$1 == "ref:" && $3 == "HEAD" { sub("^refs/heads/", "", $2); print $2 }' "$WORK/head")"
    fi
    case "$b" in ""|*[!A-Za-z0-9._/-]*) die "cannot work out the default branch of origin; set RELEASE_BRANCH" ;; esac
    printf '%s' "$b"
}

# ci_reuse_pr_run -> 0 when release.ci_reuse_pr_run is true. Left out, false.
ci_reuse_pr_run() {
    local v
    v="$(release_conf_get release.ci_reuse_pr_run)" || exit 1
    case "$v" in
        ''|false) return 1 ;;
        true)     return 0 ;;
        *) die "release.ci_reuse_pr_run must be true or false, not \"$v\"" ;;
    esac
}

# ci_try_reuse_pr_run: if the tagged commit is a merge whose tree matches its
# second parent, and that parent has a green run of the workflow, accept it.
# GitHub's merge commits have the pull request head as the second parent.
ci_try_reuse_pr_run() {
    local head merge_tree head_tree rows status conclusion url id
    ci_reuse_pr_run || return 1
    head="$(git rev-parse --verify -q "$SHA^2" 2>/dev/null)" || return 1
    merge_tree="$(git rev-parse "$SHA^{tree}" 2>/dev/null)" || return 1
    head_tree="$(git rev-parse "$head^{tree}" 2>/dev/null)" || return 1
    [ "$merge_tree" = "$head_tree" ] || return 1
    rows="$(gh run list --repo "$SLUG" --commit "$head" --limit 100 \
            --json workflowName,headSha,status,conclusion,url,databaseId \
            --jq ".[] | select(.workflowName == \"$WORKFLOW\" and .headSha == \"$head\") | [.status, (if ((.conclusion // \"\") == \"\") then \"-\" else .conclusion end), .url, (.databaseId | tostring)] | @tsv")" \
        || return 1
    while IFS=$'\t' read -r status conclusion url id; do
        [ -n "$status" ] || continue
        if [ "$status" = completed ] && [ "$conclusion" = success ]; then
            CI_STATE=green; CI_DETAIL="pull request run, same tree"; CI_URL="$url"; CI_ID="$id"
            return 0
        fi
    done <<<"$rows"
    return 1
}

# ci_look: set CI_STATE (green, red, pending, none or unknown), CI_DETAIL,
# CI_URL and CI_ID from the runs of the workflow that the push of this commit to
# the default branch started. A green run answers whatever came after it: same
# commit, same tree. A run still going is worth more than a red one.
# When release.ci_reuse_pr_run is true, a merge commit whose tree matches the
# release pull request head may take that pull request's green run instead.
ci_look() {
    local rows status conclusion url id
    CI_STATE=none; CI_DETAIL="not listed yet"; CI_URL=""; CI_ID=""
    if ci_try_reuse_pr_run; then
        return 0
    fi
    if ! rows="$(gh run list --repo "$SLUG" --commit "$SHA" --limit 100 \
            --json workflowName,headBranch,event,status,conclusion,url,databaseId \
            --jq ".[] | select(.workflowName == \"$WORKFLOW\" and .headBranch == \"$DEF\" and .event == \"push\") | [.status, (if ((.conclusion // \"\") == \"\") then \"-\" else .conclusion end), .url, (.databaseId | tostring)] | @tsv")"; then
        CI_STATE=unknown; CI_DETAIL="gh could not list the runs"
        return 0
    fi
    while IFS=$'\t' read -r status conclusion url id; do
        [ -n "$status" ] || continue
        if [ "$status" = completed ] && [ "$conclusion" = success ]; then
            CI_STATE=green; CI_DETAIL="$conclusion"; CI_URL="$url"; CI_ID="$id"
            return 0
        elif [ "$status" != completed ]; then
            CI_STATE=pending; CI_DETAIL="$status"; CI_URL="$url"; CI_ID="$id"
        elif [ "$CI_STATE" = none ]; then
            CI_STATE=red; CI_DETAIL="$conclusion"; CI_URL="$url"; CI_ID="$id"
        fi
    done <<<"$rows"
}

require_green_ci() {
    local wait poll waited=0 nap said=""
    WORKFLOW="$(release_conf_require release.workflow)" || exit 1
    case "$WORKFLOW" in *[\"\\]*) die "release.workflow must not hold a quote or a backslash" ;; esac
    wait="${WAIT_CI:-$(release_conf_require release.ci_wait_seconds)}" || exit 1
    poll="$(release_conf_require release.ci_poll_seconds)" || exit 1
    case "$wait" in *[!0-9]*) die "release.ci_wait_seconds must be whole seconds, not \"$wait\"" ;; esac
    case "$poll" in *[!0-9]*|0) die "release.ci_poll_seconds must be whole seconds, at least 1" ;; esac
    while :; do
        ci_look
        case "$CI_STATE" in
            green) ok "$WORKFLOW is green for $(printf '%.7s' "$SHA"): $CI_URL"; return 0 ;;
            red)   die "the \"$WORKFLOW\" run for this commit concluded $CI_DETAIL: $CI_URL
       Nothing was published. Make it pass (gh run rerun $CI_ID --repo $SLUG), then re-run this job." ;;
        esac
        [ "$waited" -lt "$wait" ] || die "no green \"$WORKFLOW\" run for $(printf '%.7s' "$SHA") on $DEF after ${waited}s ($CI_DETAIL). ${CI_URL}
       Nothing was published. Re-run this job once CI is green."
        if [ "$CI_STATE $CI_DETAIL" != "$said" ]; then
            said="$CI_STATE $CI_DETAIL"
            info "waiting for $WORKFLOW: $CI_DETAIL ${CI_URL}"
        fi
        nap="$poll"
        [ "$nap" -le $((wait - waited)) ] || nap=$((wait - waited))
        sleep "$nap"
        waited=$((waited + nap))
    done
}

# check_json_version PATH: die unless the JSON file PATH, as committed in $SHA,
# sets "version" to $VERSION.
check_json_version() {
    local path="$1" n
    git show "$SHA:$path" > "$WORK/version.json" 2>/dev/null || die "there is no $path in $TAG"
    n="$(sed -n -E 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' "$WORK/version.json")"
    [ "$n" = "$VERSION" ] || die "$TAG does not match $path, whose version is ${n:-missing}"
}

# require_maintainer: with release.maintainers set, the person who pushed the
# tag (RELEASE_ACTOR, which release.yml sets from github.actor) must be in it.
# An unset actor is refused: this is a permission check, so it fails closed.
require_maintainer() {
    local who
    who="$(release_conf_maintainers)" || exit 1
    [ -n "$who" ] || return 0
    [ -n "${RELEASE_ACTOR:-}" ] && printf '%s\n' "$who" | grep -ixF -- "$RELEASE_ACTOR" >/dev/null \
        || die "$TAG was pushed by \"${RELEASE_ACTOR:-unknown}\", who is not in release.maintainers. Nothing was published.
       A maintainer can delete the tag and release the next version with create_release.sh."
    ok "$RELEASE_ACTOR is a release maintainer"
}

do_check() {
    local held json extra p
    require_tag_here
    require_maintainer
    held="$(git show "$SHA:$VERSION_FILE" 2>/dev/null | tr -d '[:space:]')" || die "there is no $VERSION_FILE in $TAG"
    [ "$held" = "$VERSION" ] || die "$TAG does not match $VERSION_FILE, which holds ${held:-nothing}"
    json="$(release_conf_get release.version_json)" || exit 1
    [ -z "$json" ] || check_json_version "$json"
    # Every file in release.version_json_extra must agree too: a plugin whose
    # manifest the release did not bump would ship the old version to users.
    extra="$(release_conf_version_json_extra)" || exit 1
    if [ -n "$extra" ]; then
        while IFS= read -r p; do
            check_json_version "$p"
            json="${json:+$json, }$p"
        done <<< "$extra"
    fi
    changelog_section "$WORK/notes.md"
    DEF="$(default_branch)" || exit 1
    git rev-parse --verify -q "refs/remotes/origin/$DEF" >/dev/null \
        || die "origin/$DEF is not in this clone; check out with the full history"
    git merge-base --is-ancestor "$SHA" "refs/remotes/origin/$DEF" \
        || die "$TAG is not on $DEF. A release is cut from the default branch."
    ok "$TAG matches $VERSION_FILE${json:+, $json} and CHANGELOG.md, and is on $DEF"
    require_green_ci
}

# ---- the GitHub release -----------------------------------------------------
# find_release: set REL_ID, REL_DRAFT and REL_PRE for the release of TAG, drafts
# included, or REL_ID="" when there is none. A list that cannot be read is an
# error, never "none": creating on a guess would make a second release.
find_release() {
    local rows id draft pre n=0
    REL_ID=""; REL_DRAFT=""; REL_PRE=""
    rows="$(gh api --paginate "repos/$SLUG/releases?per_page=100" \
        --jq ".[] | select(.tag_name == \"$TAG\") | [(.id | tostring), (.draft | tostring), (.prerelease | tostring)] | @tsv")" \
        || die "cannot list the releases of $SLUG"
    while IFS=$'\t' read -r id draft pre; do
        [ -n "$id" ] || continue
        n=$((n + 1))
        REL_ID="$id"; REL_DRAFT="$draft"; REL_PRE="$pre"
    done <<<"$rows"
    [ "$n" -le 1 ] || die "$SLUG has $n releases for $TAG. Delete all but one, then re-run this job."
}

upload() { # FILE: put one asset on the release, replacing one of the same name
    gh release upload "$TAG" "$1" --repo "$SLUG" --clobber || die "could not upload ${1##*/}. Re-run this job."
    info "uploaded ${1##*/}"
}

download() { # NAME DIR
    mkdir -p "$2" || die "cannot create $2"
    gh release download "$TAG" --repo "$SLUG" --pattern "$1" --dir "$2" --clobber \
        || die "cannot download $1 from the release $TAG"
    [ -f "$2/$1" ] || die "the release $TAG has no $1"
}

hash_of() {
    local cmd line
    cmd="$(release_tarball_sha_cmd)" || die "neither shasum nor sha256sum is installed"
    # shellcheck disable=SC2086  # cmd is deliberately two words for shasum
    line="$($cmd < "$1")" || die "cannot hash $1"
    printf '%s' "${line%% *}"
}

sum_in() { # FILE: the hash a .sha256 file holds, or nothing
    local hash=""
    read -r hash _ < "$1" || true
    case "$hash" in *[!0-9a-f]*) hash="" ;; esac
    [ "${#hash}" -eq 64 ] || hash=""
    printf '%s' "$hash"
}

# A published release is never rewritten: its tarball may be the one a formula
# names. Only what is missing is added, and the checksum follows the tarball.
complete_published() {
    local rows name state have=" " pub="$WORK/published" hash
    rows="$(gh api "repos/$SLUG/releases/$REL_ID/assets?per_page=100" --jq '.[] | [.name, .state] | @tsv')" \
        || die "cannot list the assets of the release $TAG"
    while IFS=$'\t' read -r name state; do
        [ "$state" = uploaded ] && have="$have$name "
    done <<<"$rows"

    case "$have" in
        *" $ASSET "*)
            download "$ASSET" "$pub"
            hash="$(hash_of "$pub/$ASSET")" || exit 1
            [ "$hash" = "$(hash_of "$WORK/$ASSET")" ] \
                || warn "the published $ASSET differs from the one built now; the published one stays"
            case "$have" in
                *" $ASSET.sha256 "*)
                    download "$ASSET.sha256" "$pub"
                    [ "$(sum_in "$pub/$ASSET.sha256")" = "$hash" ] \
                        || die "the published $ASSET.sha256 does not match the published $ASSET. Delete the .sha256 asset, then re-run this job." ;;
                *)  printf '%s  %s\n' "$hash" "$ASSET" > "$WORK/$ASSET.sha256" || die "cannot write in $WORK"
                    upload "$WORK/$ASSET.sha256" ;;
            esac ;;
        *)
            case "$have" in
                *" $ASSET.sha256 "*)
                    download "$ASSET.sha256" "$pub"
                    [ "$(sum_in "$pub/$ASSET.sha256")" = "$(hash_of "$WORK/$ASSET")" ] \
                        || die "the published $ASSET.sha256 does not match the tarball built now. Delete the .sha256 asset, then re-run this job."
                    upload "$WORK/$ASSET" ;;
                *)  upload "$WORK/$ASSET"
                    upload "$WORK/$ASSET.sha256" ;;
            esac ;;
    esac
    for name in install.sh VERSION; do
        case "$have" in *" $name "*) ;; *) upload "$WORK/$name" ;; esac
    done
}

do_release() {
    local notes="$WORK/notes.md" flags=()
    require_tag_here
    package_name
    "$REPO/scripts/build-tarball.sh" --ref "$SHA" --out "$WORK" || die "the tarball was not built"
    [ -f "$WORK/$ASSET" ] && [ -f "$WORK/$ASSET.sha256" ] || die "the build did not write $ASSET"
    git show "$SHA:install.sh" > "$WORK/install.sh" || die "there is no install.sh in $TAG"
    git show "$SHA:$VERSION_FILE" > "$WORK/VERSION" || die "there is no $VERSION_FILE in $TAG"

    changelog_section "$notes"
    if [ "$(wc -c < "$notes")" -gt "$NOTES_MAX" ]; then
        LC_ALL=C awk -v max="$((NOTES_MAX - 500))" '{ n += length($0) + 1 } n <= max' "$notes" > "$notes.cut" \
            && printf '\nCut here. The rest is in https://github.com/%s/blob/%s/CHANGELOG.md\n' "$SLUG" "$TAG" >> "$notes.cut" \
            && mv "$notes.cut" "$notes" || die "cannot shorten the release notes"
    fi

    find_release
    if [ -z "$REL_ID" ]; then
        [ "$RELEASE_PRERELEASE" -eq 0 ] || flags=(--prerelease)
        gh release create "$TAG" --repo "$SLUG" --verify-tag --draft --title "$TAG" --notes-file "$notes" \
            ${flags[@]+"${flags[@]}"} || die "the draft release was not created. Re-run this job."
        REL_DRAFT=true
        info "created a draft release for $TAG"
    fi

    if [ "$REL_DRAFT" = true ]; then
        # Nobody can see a draft, so replacing what an earlier run left is safe.
        upload "$WORK/$ASSET"
        upload "$WORK/$ASSET.sha256"
        upload "$WORK/install.sh"
        upload "$WORK/VERSION"
        if [ "$RELEASE_DRAFT" -eq 1 ]; then
            ok "$TAG has its assets and stays a draft (release.draft)"
            return 0
        fi
        # The notes are set again: a draft left by a run of an earlier tag of
        # this name still has that run's.
        gh release edit "$TAG" --repo "$SLUG" --notes-file "$notes" --draft=false \
            || die "the release $TAG is complete but still a draft. Re-run this job."
    else
        info "the release $TAG is published; adding only what it lacks"
        complete_published
    fi
    ok "published: https://github.com/$SLUG/releases/tag/$TAG"
}

# ---- the formula ------------------------------------------------------------
tap() { GH_TOKEN="$TAP_KEY" gh "$@"; }

# tap_get WHAT ENDPOINT JQ: set GOT and return 0, or return 1 when the tap has no
# such thing. Any other failure ends the run.
tap_get() {
    if GOT="$(tap api "$2" --jq "$3" 2>"$WORK/tap.err")"; then return 0; fi
    grep 'HTTP 404' "$WORK/tap.err" >/dev/null && return 1
    die "cannot read $1 in $TAP: $(cat "$WORK/tap.err")
       The release stays valid. Check TAP_TOKEN, then re-run this job."
}

# tap_formula_at REF FILE: the formula on REF into FILE, its blob id into BLOB.
# Returns 1, leaving BLOB empty, when REF has no formula.
tap_formula_at() {
    BLOB=""
    : > "$2"
    tap_get "$TAP_PATH" "repos/$TAP/contents/$TAP_PATH?ref=$1" '[.sha, (.content | gsub("\n"; ""))] | @tsv' || return 1
    BLOB="${GOT%%$'\t'*}"
    printf '%s' "${GOT#*$'\t'}" | base64 --decode > "$2" || die "cannot decode $TAP_PATH of $TAP"
}

tap_write_failed() {
    die "cannot $1 in $TAP. The release stays valid.
       TAP_TOKEN needs write access to contents and pull requests there. Re-run this job."
}

version_newer() { # A B: A is a later X.Y.Z than B
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" = "$1" ]
}

# The two lines that say what a formula installs.
source_lines() { grep -E '^[[:space:]]*(url|sha256) ' "$1" || true; }

do_formula() {
    local got="$WORK/asset" hash formula="$WORK/formula.rb" def base old branch pr author_name author_email
    local args=()

    TAP="$(release_conf_get release.tap)" || exit 1
    if [ -z "$TAP" ]; then
        info "release.yaml names no release.tap, so there is no formula to publish"
        return 0
    fi
    case "$TAP" in */*/*|*[!A-Za-z0-9._/-]*|/*|*/) die "release.tap \"$TAP\" is not OWNER/NAME" ;; */*) ;; *) die "release.tap \"$TAP\" is not OWNER/NAME" ;; esac
    TAP_PATH="$(release_conf_require release.tap_formula)" || exit 1
    release_tarball_path_ok "$TAP_PATH" || die "release.tap_formula \"$TAP_PATH\" is not a file path inside the tap"

    require_tag_here
    package_name
    find_release
    if [ -z "$REL_ID" ]; then
        # This job may only read, and GitHub does not show it a draft.
        [ "$RELEASE_DRAFT" -eq 0 ] || { info "release.draft is set: no formula until the release is published"; return 0; }
        die "there is no release $TAG. Run the release job first."
    fi
    if [ "$REL_DRAFT" = true ] || [ "$REL_PRE" = true ]; then
        info "the release $TAG is a draft or a prerelease, so the tap is left alone"
        return 0
    fi

    # The checksum of the tarball users download, not of one built again here.
    download "$ASSET" "$got"
    download "$ASSET.sha256" "$got"
    hash="$(hash_of "$got/$ASSET")" || exit 1
    [ "$(sum_in "$got/$ASSET.sha256")" = "$hash" ] || die "the published $ASSET.sha256 does not match the published $ASSET"
    "$REPO/scripts/render-formula.sh" --url "https://github.com/$SLUG/releases/download/$TAG/$ASSET" \
        --sha256 "$hash" --out "$formula" || die "the formula was not rendered"

    [ -n "$TAP_KEY" ] || die "TAP_TOKEN is not set, so no pull request can be opened in $TAP.
       The release stays valid. Set the repository secret, then re-run this job."
    tap_get "the repository" "repos/$TAP" .default_branch || die "TAP_TOKEN cannot see $TAP. The release stays valid; re-run this job once it can."
    def="$GOT"
    branch="$NAME-$VERSION"
    [ -n "$def" ] && [ "$branch" != "$def" ] || die "refusing to write to the default branch of $TAP"

    if tap_formula_at "$def" "$WORK/main.rb"; then
        if cmp -s "$WORK/main.rb" "$formula"; then ok "$TAP already has this formula"; return 0; fi
        old="$(sed -n -E 's#^[[:space:]]*url[[:space:]]+"[^"]*-([0-9]+\.[0-9]+\.[0-9]+)\.tar\.gz".*#\1#p' "$WORK/main.rb" | head -n 1)"
        if [ -n "$old" ] && version_newer "$old" "$VERSION"; then
            info "$TAP has $old, which is newer than $VERSION: no pull request"
            return 0
        fi
    fi

    pr="$(tap pr list --repo "$TAP" --head "$branch" --base "$def" --state open --json url,isCrossRepository \
        --jq '[.[] | select(.isCrossRepository | not)][0].url // ""')" || tap_write_failed "list the pull requests"

    if [ -z "$pr" ]; then
        # No open pull request: the branch is this script's, so start it again
        # from the default branch, whatever an earlier run left on it.
        tap_get "$def" "repos/$TAP/git/ref/heads/$def" .object.sha || die "$TAP has no branch $def"
        base="$GOT"
        if tap_get "$branch" "repos/$TAP/git/ref/heads/$branch" .object.sha; then
            tap api -X PATCH "repos/$TAP/git/refs/heads/$branch" -f "sha=$base" -F force=true >/dev/null \
                || tap_write_failed "reset the branch $branch"
        else
            tap api -X POST "repos/$TAP/git/refs" -f "ref=refs/heads/$branch" -f "sha=$base" >/dev/null \
                || tap_write_failed "create the branch $branch"
        fi
    fi

    tap_formula_at "$branch" "$WORK/branch.rb" || true
    # An open pull request that already installs this tarball is left as it is,
    # so an edit made on it by hand survives a re-run.
    if [ -n "$pr" ] && [ "$(source_lines "$WORK/branch.rb")" = "$(source_lines "$formula")" ]; then
        ok "the pull request is open already: $pr"
        return 0
    fi
    if ! cmp -s "$WORK/branch.rb" "$formula"; then
        args=(-f "message=$NAME $VERSION" -f "branch=$branch")
        args+=(-f "content=$(base64 < "$formula" | tr -d '\n')")
        [ -z "$BLOB" ] || args+=(-f "sha=$BLOB")
        author_name="$(release_conf_get release.tap_commit_name)" || exit 1
        author_email="$(release_conf_get release.tap_commit_email)" || exit 1
        if [ -n "$author_name" ] && [ -n "$author_email" ]; then
            args+=(-f "author[name]=$author_name" -f "author[email]=$author_email")
            args+=(-f "committer[name]=$author_name" -f "committer[email]=$author_email")
        fi
        tap api -X PUT "repos/$TAP/contents/$TAP_PATH" "${args[@]}" >/dev/null || tap_write_failed "commit the formula to $branch"
    fi
    if [ -n "$pr" ]; then
        ok "updated the open pull request: $pr"
        return 0
    fi
    pr="$(tap pr create --repo "$TAP" --base "$def" --head "$branch" --title "$NAME $VERSION" \
        --body "Formula of $NAME $VERSION, from the release https://github.com/$SLUG/releases/tag/$TAG.
Made by release.yml in $SLUG from packaging/homebrew/; change the template there, not this file.")" \
        || tap_write_failed "open the pull request"
    ok "opened $pr"
}

case "$CMD" in
    check)   do_check ;;
    release) do_release ;;
    formula) do_formula ;;
esac
