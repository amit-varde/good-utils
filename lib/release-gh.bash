# shellcheck shell=bash
# =============================================================================
# File:        lib/release-gh.bash
# =============================================================================
#
# DESCRIPTION: The release operations for the gh backend: GitHub's REST API
#   through `gh api`, with no local git. The same operations as
#   lib/release-git.bash, with the same names after the prefix.
#
#   What it replaces, and what is lost. The git backends run every check on a
#   local, clean, in-sync checkout and let the pre-commit hook scan the
#   changelog commit. Here nothing is committed locally, so:
#     * the secret scan (bin/env-scan) and the lint gate run on a downloaded
#       copy of the commit being released
#     * the changelog is scanned with bin/env-scan BEFORE it is uploaded,
#       because the local pre-commit hook never sees it
#     * the commit GitHub makes for the changelog is checked against
#       identities.yaml, the allow list bin/env-scan-commits applies in CI, and
#       reported when that cannot be done
#     * the worktree gate, the gate guards and the README check are not run,
#       and release_backend_skipped says so every time this backend is chosen
#   The typed "yes" before a tag becomes public stays: the tag object is made
#   first, where nobody can see it, and the ref that publishes it is created
#   only after that confirmation.
#
#   Known limits, not worked around:
#     * UNVERIFIED: the identity GitHub gives a commit or tag made through the
#       API. The check below reads it back and compares it with CI's allow list
#       and, when it cannot, says so; whether it passes depends on the account.
#     * The newest tag is the highest X.Y.Z tag with the release prefix that is
#       an ancestor of the default branch, not `git describe`'s nearest by
#       distance. They agree on a linear release history.
#     * A commit list from the compare API is capped by GitHub at 250 commits.
#       It is only the fallback when no pull request list is available.
#
#   State: it shares $NOTES_DIR (<git-common-dir>/gu-release) with the git
#   backends, so a run started by one can be finished by the other. The one
#   file only this backend writes is tag-obj-<tag>, "<tag-object-sha> <commit>",
#   written between making the tag object and publishing its ref; its presence
#   with no tag on origin is how a re-run knows the tag is made and not public.
#   The downloaded copy lives under $TMPDIR and is removed on exit.
#
#   Globals read: SLUG, DEF, TAG, SHA, MSG, NOTES_DIR, DRY, TAG_PREFIX, NOTES.
#   Globals set: GIT_DIR_COMMON, SHA.
#
# FUNCTIONS (each is release_gh_<name>; see lib/release-git.bash for what they mean):
#   open, default_branch, local_tag_sha, local_tag_type, remote_tag_sha,
#   last_tag, log_subjects, commit_date, sync_tags, gate_worktree,
#   prepare_resume, publish_branch, after_merge, tag_create, tag_publish,
#   tag_publish_text, tarball_archive TAG PREFIX [PATH...]
#   And the gates only this backend has:
#   gate_scan, gate_lint, check_identity COMMIT_SHA, cleanup
#
# =============================================================================

RELEASE_GH_COPY=""        # the downloaded copy of the commit, a directory
RELEASE_GH_COPY_SHA=""    # the commit it holds
RELEASE_GH_ERR=""

# release_gh_get ENDPOINT [gh api args...] -> the body on stdout. Returns 44 for
# a 404 (the thing is not there), 1 for any other failure, with gh's message on
# stderr, so a caller can tell "absent" from "could not ask".
release_gh_get() {
    local errf out rc=0
    errf="$(mktemp "${TMPDIR:-/tmp}/gu-release-api.XXXXXX")" || return 1
    out="$(gh api "$@" 2>"$errf")" || rc=$?
    if [ "$rc" -ne 0 ]; then
        RELEASE_GH_ERR="$(cat "$errf")"
        rm -f "$errf"
        case "$RELEASE_GH_ERR" in
            *"HTTP 404"*|*"Not Found"*) return 44 ;;
        esac
        printf '%s\n' "$RELEASE_GH_ERR" >&2
        return 1
    fi
    rm -f "$errf"
    printf '%s' "$out"
}

# The git directory holds the shared release state, and the gh backend needs
# only its location: read it from .git, which is a directory in a clone and a
# "gitdir: <path>" file in a linked worktree whose commondir names the clone's.
release_gh_open() {
    local g="$_REL_DIR/.git" gd cd
    if [ -d "$g" ]; then
        GIT_DIR_COMMON="$(cd "$g" && pwd)"
        return 0
    fi
    if [ -f "$g" ]; then
        gd="$(sed -n 's/^gitdir: //p' "$g" | head -1)"
        case "$gd" in /*) ;; *) gd="$_REL_DIR/$gd" ;; esac
        if [ -f "$gd/commondir" ]; then
            cd="$(cat "$gd/commondir")"
            case "$cd" in /*) ;; *) cd="$gd/$cd" ;; esac
            GIT_DIR_COMMON="$(cd "$cd" 2>/dev/null && pwd)" || die "cannot resolve the common git dir from $gd/commondir"
        else
            GIT_DIR_COMMON="$(cd "$gd" 2>/dev/null && pwd)" || die "cannot resolve the git dir $gd"
        fi
        return 0
    fi
    die "no .git in $_REL_DIR. The gh backend needs the checkout only for its release state under .git/gu-release; run it from a clone."
}

release_gh_default_branch() {
    local d
    d="$(release_gh_get "repos/$SLUG" --jq .default_branch)" || return 0
    printf '%s' "$d"
}

# A tag made by this backend and not yet published is a "local" tag: the file
# holds the tag object and the commit it names.
release_gh_local_tag_sha() {
    [ -f "$NOTES_DIR/tag-obj-$1" ] || return 0
    awk '{ print $2; exit }' "$NOTES_DIR/tag-obj-$1"
}
release_gh_local_tag_type() {
    [ -f "$NOTES_DIR/tag-obj-$1" ] || return 0
    printf 'tag'
}

release_gh_remote_tag_sha() {
    local row type sha rc=0
    row="$(release_gh_get "repos/$SLUG/git/ref/tags/$1" --jq '[.object.type, .object.sha] | @tsv')" || rc=$?
    case "$rc" in
        0) ;;
        44) return 0 ;;
        *) die "cannot ask GitHub whether the tag $1 exists on $SLUG" ;;
    esac
    type="${row%%$'\t'*}"; sha="${row#*$'\t'}"
    if [ "$type" = tag ]; then
        release_gh_get "repos/$SLUG/git/tags/$sha" --jq .object.sha \
            || die "cannot read the tag object $sha of $1 on $SLUG"
    else
        printf '%s' "$sha"
    fi
}

# release_gh_branch_of REF -> the branch or tag name the git backends spell as
# refs/remotes/origin/X or refs/tags/X.
release_gh_branch_of() {
    local r="$1"
    r="${r#refs/remotes/origin/}"
    r="${r#refs/tags/}"
    printf '%s' "$r"
}

# release_gh_ver_lt A B -> 0 when version A is strictly older than B (X.Y.Z).
release_gh_ver_lt() {
    [ "$1" != "$2" ] || return 1
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" = "$1" ]
}

release_gh_last_tag() {
    local tip exclude="${2:-}" t status all excl_v="" v
    tip="$(release_gh_branch_of "$1")"
    all="$(release_gh_get "repos/$SLUG/git/matching-refs/tags/$TAG_PREFIX" --paginate --jq '.[].ref' 2>/dev/null)" || return 0
    [ -z "$exclude" ] || excl_v="$(release_tag_strip "$TAG_PREFIX" "$exclude")"
    for t in $(printf '%s\n' "$all" | sed 's|^refs/tags/||' | release_tag_select "$TAG_PREFIX" desc); do
        if [ -n "$exclude" ]; then
            # the newest tag strictly older than EXCLUDE, by version
            v="$(release_tag_strip "$TAG_PREFIX" "$t")"
            release_gh_ver_lt "$v" "$excl_v" || continue
            printf '%s' "$t"; return 0
        fi
        status="$(release_gh_get "repos/$SLUG/compare/$t...$tip" --jq .status 2>/dev/null)" || continue
        case "$status" in ahead|identical) printf '%s' "$t"; return 0 ;; esac
    done
    return 0
}

release_gh_log_subjects() {
    local from="$1" to base
    to="$(release_gh_branch_of "$2")"
    if [ -n "$from" ]; then
        release_gh_get "repos/$SLUG/compare/$from...$to" \
            --jq '.commits[] | select((.parents | length) == 1) | .commit.message | split("\n")[0]' 2>/dev/null
    else
        base="$(release_gh_get "repos/$SLUG/commits?sha=$to&per_page=100" \
            --jq '.[] | select((.parents | length) == 1) | .commit.message | split("\n")[0]' 2>/dev/null)" || return 0
        printf '%s\n' "$base"
    fi
}

release_gh_commit_date() {
    release_gh_get "repos/$SLUG/commits/$1" --jq '.commit.committer.date[0:10]' 2>/dev/null
}

release_gh_sync_tags() { return 0; }

# The gh backend does not look at the local checkout, so this is not a gate on
# it: SHA is whatever origin's default branch is, as GitHub reports it.
release_gh_gate_worktree() {
    local sha
    sha="$(release_gh_get "repos/$SLUG/commits/$DEF" --jq .sha)" \
        || { gate_fail worktree "cannot read $DEF of $SLUG from GitHub"; return; }
    [ -n "$sha" ] || { gate_fail worktree "GitHub returned no commit for $DEF of $SLUG"; return; }
    SHA="$sha"
    warn "gh backend: the worktree gate does not run; releasing $DEF as GitHub has it, at $(printf '%.7s' "$SHA"). Skipped:"
    release_backend_skipped >&2
    ok "$DEF of $SLUG is at $(printf '%.7s' "$SHA") on GitHub"
}

release_gh_prepare_resume() { return 0; }

# release_gh_copy -> 0 once RELEASE_GH_COPY holds the tree of commit $SHA, with
# the blocklist of this machine beside it (it is git-ignored, so a download of
# the commit cannot have it).
release_gh_copy() {
    local d bl
    if [ -n "$RELEASE_GH_COPY" ] && [ "$RELEASE_GH_COPY_SHA" = "$SHA" ]; then return 0; fi
    release_gh_cleanup
    d="$(mktemp -d "${TMPDIR:-/tmp}/gu-release-copy.XXXXXX")" || return 1
    if ! gh api "repos/$SLUG/tarball/$SHA" > "$d/src.tar.gz" 2>"$d/src.err"; then
        err "cannot download $(printf '%.7s' "$SHA") of $SLUG: $(head -3 "$d/src.err" | tr '\n' ' ')"
        rm -rf "$d"; return 1
    fi
    mkdir "$d/tree" && tar -xzf "$d/src.tar.gz" -C "$d/tree" --strip-components=1 \
        || { err "cannot unpack the download of $(printf '%.7s' "$SHA")"; rm -rf "$d"; return 1; }
    rm -f "$d/src.tar.gz" "$d/src.err"
    bl="$(blocklist_file "$_REL_DIR" 2>/dev/null || true)"
    [ -z "$bl" ] || cp "$bl" "$d/tree/.blocklist.local"
    RELEASE_GH_COPY="$d"; RELEASE_GH_COPY_SHA="$SHA"
}

release_gh_gate_scan() {
    if ! release_gh_copy; then
        gate_fail scan "the scan could not run: no copy of the commit to scan"
        return
    fi
    if BU="$RELEASE_GH_COPY/tree" bash "$RELEASE_GH_COPY/tree/bin/env-scan" >"$NOTES_DIR/scan.out" 2>&1; then
        ok "env-scan is clean over the downloaded copy of $(printf '%.7s' "$SHA")"
    else
        gate_fail scan "env-scan found something that must not be published:
$(sed 's/^/       /' "$NOTES_DIR/scan.out")
       Fix it, or mark a false positive with an env-scan:ignore comment, then commit."
    fi
}

release_gh_gate_lint() {
    local out
    if ! have shellcheck; then
        gate_fail lint "shellcheck is not installed, so the lint gate cannot run.
       Install shellcheck, or pass --skip-lint and rely on CI."
        return
    fi
    if ! release_gh_copy; then
        gate_fail lint "the lint gate could not run: no copy of the commit to lint"
        return
    fi
    if out="$(SHELL_FILES_NO_GIT=1 "$RELEASE_GH_COPY/tree/scripts/shell-files.sh" --lint 2>&1)"; then
        ok "$out (downloaded copy)"
    else
        printf '%s\n' "$out" >&2
        gate_fail lint "the lint gates failed"
    fi
}

# release_gh_scan_text FILE -> 0 when env-scan finds nothing in FILE. The
# pre-commit hook that scans a changelog commit made with git does not run for
# a commit made through the API, so the scan is run here, before the upload.
# The scanner needs a repo root with lib/ in it, so FILE is placed alone in a
# scratch root whose lib is this checkout's.
release_gh_scan_text() {
    local f="$1" d bl rc=0
    d="$(mktemp -d "${TMPDIR:-/tmp}/gu-release-scan.XXXXXX")" || return 1
    ln -s "$_REL_DIR/lib" "$d/lib"
    cp "$f" "$d/CHANGELOG.md"
    bl="$(blocklist_file "$_REL_DIR" 2>/dev/null || true)"
    [ -z "$bl" ] || cp "$bl" "$d/.blocklist.local"
    BU="$d" bash "$_REL_DIR/bin/env-scan" >"$d/out" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then sed 's/^/       /' "$d/out" >&2; fi
    rm -rf "$d"
    return "$rc"
}

# release_gh_check_identity COMMIT -> author and committer of the commit made
# through the API, against the allow list CI applies (bin/env-scan-commits over
# identities.yaml). Dies on an identity that is not allowed. Reports and goes
# on when it cannot check: CI's own required check still decides at the merge.
release_gh_check_identity() {
    local c="$1" rows conf out rc=0 rs
    rs="$(printf '\036')"
    rows="$(release_gh_get "repos/$SLUG/commits/$c" \
        --jq '[.sha, (.commit.author.name + " <" + .commit.author.email + ">"), (.commit.committer.name + " <" + .commit.committer.email + ">"), .commit.message] | join("\u001f")' 2>/dev/null)" \
        || { warn "commit identity NOT verified: cannot read $(printf '%.7s' "$c") back from GitHub. CI's identity check still runs at the merge."; return 0; }
    # CI reads identities.yaml from the commit under test; the downloaded copy
    # of the commit being released is the nearest thing, when there is one.
    conf="$_REL_DIR/identities.yaml"
    [ ! -f "$RELEASE_GH_COPY/tree/identities.yaml" ] || conf="$RELEASE_GH_COPY/tree/identities.yaml"
    out="$(printf '%s%s' "$rows" "$rs" | bash "$_REL_DIR/bin/env-scan-commits" --records - --conf "$conf" 2>&1)" || rc=$?
    case "$rc" in
        0) ok "the changelog commit's author and committer are on the identity allow list" ;;
        1) printf '%s\n' "$out" | sed 's/^/       /' >&2
           die "the changelog commit GitHub made carries an identity that CI's identity check refuses.
       It is on release/$TAG only; nothing is merged or tagged. Either set the name and
       email of your GitHub account to a listed identity, or list the identity in
       identities.yaml (a pull request of its own), then re-run." ;;
        *) warn "commit identity NOT verified: bin/env-scan-commits could not run ($(printf '%s' "$out" | head -2 | tr '\n' ' ')). CI's identity check still runs at the merge." ;;
    esac
}

# release_gh_publish_branch BRANCH: the same result as the git backend, through
# the API: the branch from the commit being released, one commit on it that
# adds this release's section to CHANGELOG.md. Re-running finds both.
release_gh_publish_branch() {
    local branch="$1" old_json old_sha="" ref b64 work="$NOTES_DIR/gh-changelog" commit rc have_branch=0

    # Where the changelog is read from: the branch when a previous run made it,
    # otherwise the commit being released. Nothing is created until the new
    # changelog has passed the scan, so a refusal leaves nothing on GitHub.
    rc=0
    release_gh_get "repos/$SLUG/git/ref/heads/$branch" --jq .object.sha >/dev/null || rc=$?
    case "$rc" in
        0) have_branch=1; ref="$branch"; info "branch $branch already exists on $SLUG" ;;
        44) ref="$SHA" ;;
        *) die "cannot ask GitHub whether $branch exists" ;;
    esac

    mkdir -p "$work" || die "cannot create $work"
    rc=0
    old_json="$(release_gh_get "repos/$SLUG/contents/CHANGELOG.md?ref=$ref" --jq '[.sha, .content] | @tsv')" || rc=$?
    case "$rc" in
        0) old_sha="${old_json%%$'\t'*}"
           printf '%s' "${old_json#*$'\t'}" | tr -d '\n' | release_gh_b64_decode > "$work/CHANGELOG.old" \
               || die "cannot decode CHANGELOG.md from $SLUG" ;;
        44) rm -f "$work/CHANGELOG.old" ;;
        *) die "cannot read CHANGELOG.md from $SLUG" ;;
    esac
    if [ -f "$work/CHANGELOG.old" ] && grep -qx "## $TAG" "$work/CHANGELOG.old"; then
        info "CHANGELOG.md on $ref already has $TAG"
        [ "$have_branch" -eq 1 ] || die "CHANGELOG.md at $(printf '%.7s' "$SHA") already has $TAG, so there is nothing for a release pull request to add."
        return 0
    fi
    release_pr_install_changelog "$work/CHANGELOG.old" "$work/CHANGELOG.new"
    # Scanned BEFORE it leaves this machine: the pre-commit hook that scans a
    # changelog commit made with git does not run for one made through the API.
    if ! release_gh_scan_text "$work/CHANGELOG.new"; then
        die "env-scan found something in the changelog that must not be published (above). Nothing was uploaded."
    fi

    if [ "$have_branch" -eq 0 ]; then
        release_gh_get "repos/$SLUG/git/refs" -X POST -f "ref=refs/heads/$branch" -f "sha=$SHA" --jq .ref >/dev/null \
            || die "could not create $branch on $SLUG. Nothing was tagged. Re-run to try again."
        ok "created $branch at $(printf '%.7s' "$SHA")"
    fi
    b64="$(release_gh_b64_encode < "$work/CHANGELOG.new")"
    if [ -n "$old_sha" ]; then
        commit="$(release_gh_get "repos/$SLUG/contents/CHANGELOG.md" -X PUT -f "message=Release $TAG" -f "content=$b64" \
            -f "branch=$branch" -f "sha=$old_sha" --jq .commit.sha)" || die "could not commit CHANGELOG.md to $branch. Nothing was tagged. Re-run to try again."
    else
        commit="$(release_gh_get "repos/$SLUG/contents/CHANGELOG.md" -X PUT -f "message=Release $TAG" -f "content=$b64" \
            -f "branch=$branch" --jq .commit.sha)" || die "could not commit CHANGELOG.md to $branch. Nothing was tagged. Re-run to try again."
    fi
    ok "committed CHANGELOG.md on $branch through the API ($(printf '%.7s' "$commit"))"
    release_gh_check_identity "$commit"
}

# base64 without line breaks on both macOS and GNU, and decode under either name
# of the flag.
release_gh_b64_encode() { base64 | tr -d '\n'; }
release_gh_b64_decode() {
    local in
    in="$(cat)"
    printf '%s' "$in" | base64 -d 2>/dev/null || printf '%s' "$in" | base64 -D
}

release_gh_after_merge() {
    local num="$1" old="$2" new
    new="$(release_gh_get "repos/$SLUG/branches/$DEF" --jq .commit.sha)" \
        || release_pr_merged_die "$num" "cannot read $DEF from GitHub after the merge."
    [ -n "$new" ] || release_pr_merged_die "$num" "$DEF disappeared after the merge."
    [ "$new" != "$old" ] \
        || release_pr_merged_die "$num" "PR #$num merged, but $DEF of $SLUG is still $(printf '%.7s' "$old")."
    SHA="$new"
}

# The tag object is made first and is invisible: nothing refers to it. The ref
# that makes it a public tag is created by release_gh_tag_publish, after the
# typed yes.
release_gh_tag_create() {
    local obj
    if [ "$DRY" -eq 1 ]; then
        printf '  [dry-run] gh api -X POST repos/%s/git/tags -f tag=%s -f object=%s -f type=commit -f message=<%s>\n' "$SLUG" "$TAG" "$SHA" "$MSG"
        return 0
    fi
    obj="$(release_gh_get "repos/$SLUG/git/tags" -X POST -f "tag=$TAG" -f "message=$(cat "$MSG")" -f "object=$SHA" -f type=commit --jq .sha)" \
        || die "could not create the tag object for $TAG. Nothing is public. Re-run to try again."
    [ -n "$obj" ] || die "GitHub returned no tag object for $TAG"
    printf '%s %s\n' "$obj" "$SHA" > "$NOTES_DIR/tag-obj-$TAG" || die "cannot write $NOTES_DIR/tag-obj-$TAG"
    ok "created the annotated tag $TAG on GitHub. It is not public yet: no ref points at it."
}

release_gh_tag_publish() {
    local obj
    obj="$(awk '{ print $1; exit }' "$NOTES_DIR/tag-obj-$TAG" 2>/dev/null)"
    [ -n "$obj" ] || die "no tag object recorded for $TAG ($NOTES_DIR/tag-obj-$TAG). Re-run to create it."
    release_gh_get "repos/$SLUG/git/refs" -X POST -f "ref=refs/tags/$TAG" -f "sha=$obj" --jq .ref >/dev/null \
        || die "could not publish $TAG. The tag object exists; re-run to try again."
    ok "pushed $TAG"
}

release_gh_tag_publish_text() { printf 'gh api -X POST repos/%s/git/refs -f ref=refs/tags/%s -f sha=<the tag object>' "$SLUG" "$TAG"; }

# release_gh_tarball_archive TAG PREFIX [PATH...] -> the tar stream of TAG on
# stdout, every entry below PREFIX/. Downloads GitHub's tarball of the tag and
# repacks it: GitHub names the top folder <owner>-<repo>-<sha>, and this one
# must match the git backends' (<repo>-<version>). Entries are written in
# byte order so a re-run on one machine gives the same bytes; the bytes still
# differ from `git archive` (no directory entries, this machine's owner ids), the
# files do not. Whole repo only: GitHub's endpoint has no path filter, so a
# path list other than "." is refused rather than quietly ignored.
release_gh_tarball_archive() {
    local tag="$1" prefix="$2" d rc
    shift 2
    if [ $# -gt 0 ] && [ "$*" != . ]; then
        err "the gh backend can only archive the whole tag, not: $*"
        return 1
    fi
    d="$(mktemp -d "${TMPDIR:-/tmp}/gu-release-tar.XXXXXX")" || { err "cannot create a scratch directory"; return 1; }
    if ! gh api "repos/$SLUG/tarball/$tag" > "$d/src.tar.gz" 2>"$d/src.err"; then
        err "cannot download $tag of $SLUG: $(head -3 "$d/src.err" | tr '\n' ' ')"
        rm -rf "$d"; return 1
    fi
    mkdir -p "$d/t/$prefix" \
        && tar -xzf "$d/src.tar.gz" -C "$d/t/$prefix" --strip-components=1 \
        && ( cd "$d/t" && find "$prefix" \( -type f -o -type l \) | LC_ALL=C sort > "$d/list" ) \
        || { err "cannot unpack the download of $tag"; rm -rf "$d"; return 1; }
    ( cd "$d/t" && tar -cf - -T "$d/list" )
    rc=$?
    rm -rf "$d"
    return "$rc"
}

release_gh_cleanup() {
    [ -z "$RELEASE_GH_COPY" ] || rm -rf "$RELEASE_GH_COPY"
    RELEASE_GH_COPY=""; RELEASE_GH_COPY_SHA=""
}
