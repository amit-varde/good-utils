# shellcheck shell=bash
# =============================================================================
# File:        lib/release-git.bash
# =============================================================================
#
# DESCRIPTION: The release operations that need a local git, for the two git
#   backends (git_homebrew and git_local). lib/release-gh.bash has the same
#   operations for the gh backend, with the same names after the prefix, and
#   create_release.sh reaches either through backend_op (lib/release-backend.bash).
#   tests/test-release-backends.sh fails when one side has an operation the
#   other lacks.
#
#   Which git runs is not decided here. lib/release-backend.bash puts the
#   chosen program first on PATH, so the plain `git` in every function below
#   is that one. The reason this is separate from the backend choice: on macOS
#   /usr/bin/git is an Xcode stub that exits 69 after an Xcode update until
#   its license is accepted, and a release that only found out when it first
#   ran git after the merge left the pull request merged and nothing tagged.
#
#   Globals read: SLUG, DEF, TAG, SHA, MSG, NOTES_DIR, DRY, RESUME, PR_NUM,
#   GIT_DIR_SELF. Globals set: GIT_DIR_SELF, GIT_DIR_COMMON, SHA.
#   Needs die, err, ok, info, warn and confirm from lib/common.bash, the
#   helpers of lib/release-tag.bash, and gate_fail and run from
#   create_release.sh.
#
# FUNCTIONS (each is release_git_<name>):
#   tarball_archive TAG PREFIX PATH...   the tar stream of TAG, for the release tarball
#   open                       find the git dirs; set GIT_DIR_SELF, GIT_DIR_COMMON
#   default_branch             print origin's default branch
#   local_tag_sha TAG          the commit a local tag points at, or nothing
#   local_tag_type TAG         "tag" for an annotated local tag, "commit" for a light one
#   remote_tag_sha TAG         the commit TAG points at on origin, or nothing
#   last_tag TIP [EXCLUDE]     the newest tag reachable from TIP; with EXCLUDE,
#                              the one before that tag
#   log_subjects FROM TO       commit subjects in FROM..TO, no merges; FROM may be empty
#   commit_date TAG            the committer date of TAG as YYYY-MM-DD
#   sync_tags                  fetch tags from origin, ignoring a failure
#   gate_worktree              the worktree gate; sets SHA
#   prepare_resume             set release.aside paths aside; for a resumed
#                              pull request, return to the default branch
#   publish_branch BRANCH      commit CHANGELOG.md, and the files named by
#                              release.version_file/version_json/
#                              version_json_extra, on BRANCH and push it
#   after_merge NUM OLD        bring the default branch level with the merge; set SHA
#   tag_create                 the annotated tag, locally
#   tag_publish                push the tag to origin
#   tag_publish_text           the command tag_publish would run, for --dry-run
#
# =============================================================================

release_git_open() {
    git rev-parse --git-dir >/dev/null 2>&1 || die "not a git repository: $_REL_DIR"
    GIT_DIR_SELF="$(cd "$(git rev-parse --git-dir)" && pwd)" || die "cannot resolve the git dir"
    GIT_DIR_COMMON="$(cd "$(git rev-parse --git-common-dir)" && pwd)" || die "cannot resolve the common git dir"
}

# The default branch, from origin.
release_git_default_branch() {
    local d
    d="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')"
    if [ -z "$d" ]; then
        d="$(git ls-remote --symref origin HEAD 2>/dev/null | awk '/^ref:/ { sub("refs/heads/", "", $2); print $2; exit }')"
    fi
    printf '%s' "$d"
}

release_git_local_tag_sha()  { git rev-parse -q --verify "refs/tags/$1^{commit}" 2>/dev/null || true; }
release_git_local_tag_type() { git cat-file -t "refs/tags/$1" 2>/dev/null || true; }
# An annotated tag also shows a peeled "^{}" line, which is the commit.
release_git_remote_tag_sha() {
    git ls-remote --tags origin "refs/tags/$1" "refs/tags/$1^{}" 2>/dev/null | release_tag_peel "$1"
}

release_git_last_tag() {
    local tip="$1" exclude="${2:-}"
    if [ -n "$exclude" ]; then tip="refs/tags/$exclude^"; fi
    git describe --tags --abbrev=0 "$tip" 2>/dev/null || true
}

release_git_log_subjects() {
    local range="$2"
    [ -z "$1" ] || range="$1..$2"
    git log --format='%s' --no-merges "$range" 2>/dev/null
}

release_git_commit_date() { git log -1 --format=%cs "$1" 2>/dev/null; }

release_git_sync_tags() { git fetch --quiet --tags origin 2>/dev/null || true; }

# The untracked paths named under release.aside in release.yaml (local tool
# installs, say) are not part of the commit being tagged. Move them under
# $NOTES_DIR (inside .git) so the worktree gate does not see them. A tracked
# path is left where it is, and with no release.aside list nothing moves.
# release_pr_restore_aside puts them back.
release_git_aside_local_paths() {
    local p dest dir paths
    paths="$(release_conf_aside)" || die "release.aside in $(release_conf_file) is not usable (above). Nothing was tagged."
    [ -n "$paths" ] || return 0
    dir="$NOTES_DIR/aside"
    mkdir -p "$dir" || die "cannot create $dir"
    while IFS= read -r p; do
        [ -e "$p" ] || continue
        if git ls-files --error-unmatch -- "$p" >/dev/null 2>&1; then
            continue
        fi
        dest="$dir/$p"
        if [ -e "$dest" ]; then
            die "cannot set $p aside: $dest already exists.
       Nothing was tagged. Move it back yourself, or remove it, then re-run."
        fi
        mkdir -p "$(dirname "$dest")" || die "cannot create $(dirname "$dest")"
        mv -- "$p" "$dest" || die "cannot move $p aside to $dest"
    done <<< "$paths"
}

release_git_prepare_resume() {
    release_git_aside_local_paths
    # A resumed run is on the release branch. Both resumes that follow the pull
    # request (open, or merged and not yet tagged) go back to $DEF themselves.
    case "$RESUME" in
        pr|merged) release_pr_resume_branch ;;
    esac
}

release_git_gate_worktree() {
    local cur sha_local sha_remote dirty op
    cur="$(git rev-parse --abbrev-ref HEAD)"
    [ "$cur" = "$DEF" ] || { gate_fail worktree "a release is cut from $DEF; you are on $cur. Switch with: gu br --switch $DEF"; return; }
    dirty="$(git status --porcelain)"
    if [ -n "$dirty" ]; then
        gate_fail worktree "the working tree is not clean, so the tag would not describe what is on origin:
$(printf '%s\n' "$dirty" | head -10 | sed 's/^/       /')
       Commit or set aside your own changes first; this never stashes for you."
        return
    fi
    for op in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG; do
        [ -e "$GIT_DIR_SELF/$op" ] && { gate_fail worktree "a $op is in progress; finish or abort it first"; return; }
    done
    git fetch --quiet --tags --prune origin \
        || { gate_fail worktree "cannot fetch from origin (network, or a sandbox that blocks it?)"; return; }
    sha_local="$(git rev-parse HEAD)"
    sha_remote="$(git rev-parse "refs/remotes/origin/$DEF" 2>/dev/null)"
    [ -n "$sha_remote" ] || { gate_fail worktree "origin/$DEF is unknown here; run: git fetch origin"; return; }
    if [ "$sha_local" != "$sha_remote" ]; then
        gate_fail worktree "$DEF here is not origin/$DEF ($(printf '%.7s' "$sha_local") vs $(printf '%.7s' "$sha_remote")).
       behind $(git rev-list --count "HEAD..refs/remotes/origin/$DEF"), ahead $(git rev-list --count "refs/remotes/origin/$DEF..HEAD").
       A tag must name a commit everyone else can fetch. Run: gu update"
        return
    fi
    SHA="$sha_local"
    ok "$DEF is clean and exactly origin/$DEF at $(printf '%.7s' "$SHA")"
}

# release_git_publish_branch BRANCH: the changelog commit, on its own branch,
# pushed. Re-running finds the branch and the commit already there.
release_git_publish_branch() {
    local branch="$1"
    if git show-ref --verify --quiet "refs/heads/$branch"; then
        git checkout "$branch" || die "cannot switch to $branch"
    else
        git checkout -b "$branch" || die "cannot create $branch"
    fi
    release_pr_install_changelog
    release_pr_install_versions
    local -a staged=(CHANGELOG.md)
    local vp
    while IFS= read -r vp; do [ -z "$vp" ] || staged+=("$vp"); done <<< "$(release_pr_version_paths)"
    git add -- "${staged[@]}" || die "cannot stage ${staged[*]}"
    if ! git diff --cached --quiet -- "${staged[@]}"; then
        git commit -m "Release $TAG" || die "cannot commit ${staged[*]}"
        ok "committed ${staged[*]} on $branch"
    elif ! git log -1 --format=%s | grep -x "Release $TAG" >/dev/null; then
        die "CHANGELOG.md has no new $TAG section to commit, and HEAD is not Release $TAG."
    else
        info "changelog commit already exists on $branch"
    fi
    git push origin "refs/heads/$branch" \
        || die "could not push $branch. Nothing was tagged. Re-run to try again."
}

release_git_after_merge() {
    local num="$1" old="$2" new
    git checkout "$DEF" \
        || release_pr_merged_die "$num" "cannot switch back to $DEF."
    git fetch --quiet --tags --prune origin \
        || release_pr_merged_die "$num" "cannot fetch origin after the merge."
    new="$(git rev-parse "refs/remotes/origin/$DEF")"
    [ -n "$new" ] || release_pr_merged_die "$num" "origin/$DEF disappeared after the merge."
    [ "$new" != "$old" ] \
        || release_pr_merged_die "$num" "PR #$num merged, but origin/$DEF is still $(printf '%.7s' "$old")."
    git merge --ff-only "$new" \
        || release_pr_merged_die "$num" "cannot fast-forward $DEF to origin/$DEF ($(printf '%.7s' "$new"))."
    SHA="$new"
}

release_git_tag_create() {
    # After a run that used the gh backend this checkout may not have the
    # commit yet.
    git cat-file -e "$SHA^{commit}" 2>/dev/null \
        || git fetch --quiet --tags origin 2>/dev/null \
        || die "this checkout does not have $(printf '%.7s' "$SHA") and cannot fetch it from origin"
    run git tag -a "$TAG" -F "$MSG" "$SHA" || die "could not create the tag $TAG"
    [ "$DRY" -eq 1 ] || ok "created $TAG locally. The tag has not been pushed."
}

release_git_tag_publish() {
    git push origin "refs/tags/$TAG" || die "could not push $TAG. The local tag is still here; re-run to try again."
    ok "pushed $TAG"
}

release_git_tag_publish_text() { printf 'git push origin refs/tags/%s' "$TAG"; }
# release_git_tarball_archive TAG PREFIX PATH... -> the tar stream of TAG on
# stdout, every entry below PREFIX/ (lib/release-tarball.bash calls this).
release_git_tarball_archive() {
    local tag="$1" prefix="$2"
    shift 2
    git archive --format=tar --prefix="$prefix/" "$tag" -- "$@"
}
