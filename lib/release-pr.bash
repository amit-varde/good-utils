# shellcheck shell=bash
# =============================================================================
# File:        lib/release-pr.bash
# =============================================================================
#
# DESCRIPTION: The release pull request create_release.sh opens before it tags.
#   One pull request per version, titled "Release <tag>", whose only commit
#   updates CHANGELOG.md. The script waits until the required checks have
#   finished, merges, and the caller tags that merge commit.
#
#   Rows elsewhere stay "number|title|labels". A mergedAt may sit in a fourth
#   field when the listing has one. This file reads that and the pull request
#   body; it does not change how the version bump or the grouped notes read
#   the first three fields.
#
#   The required checks are the ones GitHub's rulesets require on the default
#   branch, read at run time, so there is no copy of the list to fall behind.
#   When no ruleset requires a check, every check the pull request reports is
#   waited for instead.
#
# FUNCTIONS:
#   release_pr_take WORD     append WORD's pull request numbers to WANT_PRS
#   release_pr_prepare       set ROWS to the pull requests this release includes
#   release_pr_note_unfinished
#                            set RESUME to pr or merged when a release pull
#                            request is open, or merged and not yet tagged
#   release_pr_required_checks
#                            the check names the default branch requires
#   release_pr_checks_state NUM REQUIRED
#                            green, pending, or fail for pull request NUM
#   release_pr_record_jq     the gh --jq program that builds one pull request record
#   release_pr_restore_aside put the release.aside paths back in the worktree
#   release_pr_flow          open or resume the pull request, wait, merge
#   release_pr_version_paths  the files the release rewrites with the new version
#   release_pr_install_versions  write the new version into those files
#   release_pr_install_changelog [SRC [DEST]]
#                            put this release's section on top of the changelog
#   release_pr_resume_branch go back to the default branch and fast-forward it,
#                            for a resumed run that was left on the release branch
#
# =============================================================================

LAST_RELEASE_VERSION=""

# release_pr_take WORD -> 0 after appending numbers, 1 when WORD is not numbers.
# WORD is "12", "#12", "12,", or "1,2,3".
release_pr_take() {
    local raw="$1" piece IFS
    raw="${raw%,}"
    raw="${raw#\#}"
    [ -n "$raw" ] || return 1
    case "$raw" in
        *[!0-9,]*) return 1 ;;
    esac
    IFS=','
    for piece in $raw; do
        [ -n "$piece" ] || return 1
        case "$piece" in
            *[!0-9]*) return 1 ;;
        esac
        WANT_PRS="${WANT_PRS:+$WANT_PRS,}$piece"
    done
}

# A merged pull request that is itself a release: "Release v1.2.3".
release_pr_is_title() {
    local t="$1" v
    case "$t" in
        "Release ${TAG_PREFIX}"*) ;;
        *) return 1 ;;
    esac
    v="${t#Release ${TAG_PREFIX}}"
    release_tag_strip "$TAG_PREFIX" "$v" >/dev/null
}

# Newest release pull request in a newest-first listing. Sets
# LAST_RELEASE_VERSION, or clears it when there is none.
release_pr_scan_baseline() {
    local line title v
    LAST_RELEASE_VERSION=""
    [ -f "$1" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        title="${line#*|}"
        title="${title%%|*}"
        release_pr_is_title "$title" || continue
        v="${title#Release ${TAG_PREFIX}}"
        LAST_RELEASE_VERSION="$(release_tag_strip "$TAG_PREFIX" "$v")" || LAST_RELEASE_VERSION=""
        return 0
    done < "$1"
}

# Keep the rows newer than the last release pull request. No such pull
# request: keep the file, which is already "since the last tag" when the
# listing was searched that way. Timestamps win when the fourth field is
# present; otherwise the file order is newest first.
release_pr_keep_since() {
    local src="$1" dest="$2" line title when rel_when=""
    : > "$dest"
    if [ -z "$LAST_RELEASE_VERSION" ]; then
        cp "$src" "$dest"
        return 0
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        title="${line#*|}"
        title="${title%%|*}"
        release_pr_is_title "$title" || continue
        rel_when="$(printf '%s\n' "$line" | awk -F'|' 'NF >= 4 { print $4 }')"
        break
    done < "$src"
    if [ -n "$rel_when" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            [ -n "$line" ] || continue
            title="${line#*|}"
            title="${title%%|*}"
            release_pr_is_title "$title" && continue
            when="$(printf '%s\n' "$line" | awk -F'|' 'NF >= 4 { print $4 }')"
            [ -n "$when" ] && [ "$when" \> "$rel_when" ] || continue
            printf '%s\n' "$line" >> "$dest"
        done < "$src"
        return 0
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        title="${line#*|}"
        title="${title%%|*}"
        release_pr_is_title "$title" && break
        printf '%s\n' "$line" >> "$dest"
    done < "$src"
}

# One record from `gh pr view`, fields separated by US:
# number, title, state, base, url, mergedAt, labels, body.
# Body newlines are the two characters \ and n.
#
# The parentheses around (.number|tostring) are load-bearing. In jq, | binds
# tighter than the comma, so [.number|tostring, .title] is
# .number | (tostring, .title): .title then indexes the number 27, and gh
# reports "expected an object but got: number (27)".
release_pr_record_jq() {
    printf '%s' '[(.number|tostring), .title, .state, .baseRefName, .url, (.mergedAt // ""), ([.labels[].name]|join(",")), ((.body // "") | gsub("\n"; "\\n"))] | join("\u001f")'
}

release_pr_fetch() {
    local n="$1"
    gh pr view "$n" --repo "$SLUG" --json number,title,state,baseRefName,url,mergedAt,labels,body \
        --jq "$(release_pr_record_jq)"
}

release_pr_split() {
    local us rec="$1"
    us="$(printf '\037')"
    PR_F_NUM=""; PR_F_TITLE=""; PR_F_STATE=""; PR_F_BASE=""
    PR_F_URL=""; PR_F_MERGED=""; PR_F_LABELS=""; PR_F_BODY=""
    IFS="$us" read -r PR_F_NUM PR_F_TITLE PR_F_STATE PR_F_BASE PR_F_URL PR_F_MERGED PR_F_LABELS PR_F_BODY <<EOF
$rec
EOF
}

# The short description a changelog entry indents. The first of these sections
# that the body actually has, then the first paragraph when it has none of them.
release_pr_description() {
    printf '%b\n' "${1//\\n/$'\n'}" | awk '
      /^<!-- CURSOR_SUMMARY -->/ { skip = 1; next }
      /^<!-- \/CURSOR_SUMMARY -->/ { skip = 0; next }
      skip { next }
      /^Made with / { next }
      /Generated with \[Claude Code\]/ { next }
      /^<!--.*-->[[:space:]]*$/ { next }
      /^## / {
        if (h != "" && !(tolower(h) in body)) body[tolower(h)] = cur
        h = substr($0, 4)
        sub(/[[:space:]]+$/, "", h)
        cur = ""
        seen = 1
        next
      }
      {
        if (!seen) lead = lead $0 "\n"
        else cur = cur $0 "\n"
      }
      END {
        if (h != "" && !(tolower(h) in body)) body[tolower(h)] = cur
        n = split("what this changes|summary|the feature|the bug", pref, "|")
        for (i = 1; i <= n; i++) {
          k = pref[i]
          if (k in body && body[k] ~ /[^[:space:]]/) { printf "%s", body[k]; exit }
        }
        m = split(lead, lines, "\n")
        started = 0
        for (i = 1; i <= m; i++) {
          if (lines[i] ~ /[^[:space:]]/) { printf "%s\n", lines[i]; started = 1 }
          else if (started) exit
        }
      }
    '
}

# Same groups as release_notes_render, so a feature lands in the same place
# in the changelog as it does in the tag notes.
release_pr_bucket() {
    local title="$1" labels="$2" s lb
    s="$(printf '%s' "$title" | tr '[:upper:]' '[:lower:]')"
    lb="$(printf '%s' "$labels" | tr '[:upper:]' '[:lower:]')"
    case "$lb" in *breaking*) printf 'breaking'; return ;; esac
    printf '%s\n' "$s" | grep -E '^[a-z]+(\([^)]*\))?!:|breaking' >/dev/null && { printf 'breaking'; return; }
    case "$lb" in *feature*|*enhancement*) printf 'features'; return ;; esac
    printf '%s\n' "$s" | grep -E '^(feat|add|new|introduce)' >/dev/null && { printf 'features'; return; }
    case "$lb" in *bug*) printf 'fixes'; return ;; esac
    printf '%s\n' "$s" | grep -E '^(fix|revert)' >/dev/null && { printf 'fixes'; return; }
    printf 'other'
}

release_pr_entry() {
    local n="$1" title="$2" labels="$3" bucket desc date url line
    bucket="$(release_pr_bucket "$title" "$labels")"
    if [ "$n" = "-" ]; then
        printf -- '- %s\n' "$title" >> "$NOTES_DIR/chg-$bucket"
        return 0
    fi
    release_pr_split "$(release_pr_fetch "$n")" || die "cannot read pull request #$n"
    [ -n "$PR_F_NUM" ] || die "cannot read pull request #$n"
    date="${PR_F_MERGED%%T*}"
    [ -n "$date" ] || date="-"
    url="$PR_F_URL"
    [ -n "$url" ] || url="-"
    {
        printf -- '- %s #%s %s %s\n' "$title" "$n" "$url" "$date"
        desc=""
        [ "${CHANGELOG_DESCRIPTIONS:-1}" -eq 0 ] || desc="$(release_pr_description "$PR_F_BODY")"
        if [ -n "$desc" ]; then
            printf '%s\n' "$desc" | sed '/^[[:space:]]*$/d; s/^/    /'
        fi
    } >> "$NOTES_DIR/chg-$bucket"
}

release_pr_write_section() {
    local line n rest title labels pair b h
    rm -f "$NOTES_DIR/chg-breaking" "$NOTES_DIR/chg-features" "$NOTES_DIR/chg-fixes" "$NOTES_DIR/chg-other"
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        n="${line%%|*}"
        rest="${line#*|}"
        case "$rest" in
            *\|*) title="${rest%%|*}"; labels="${rest#*|}" ;;
            *) title="$rest"; labels="" ;;
        esac
        # A fourth field (mergedAt) rides along on labels. The bucket only
        # looks at label words, and a timestamp matches none of them.
        labels="${labels%%|*}"
        release_pr_entry "$n" "$title" "$labels"
    done < "$NOTES_DIR/chosen-rows"
    {
        printf '## %s\n' "$TAG"
        for pair in "breaking|Breaking" "features|Features" "fixes|Fixes" "other|Other"; do
            b="${pair%%|*}"
            h="${pair#*|}"
            [ -s "$NOTES_DIR/chg-$b" ] || continue
            printf '\n### %s\n' "$h"
            cat "$NOTES_DIR/chg-$b"
        done
        printf '\n'
    } > "$NOTES_DIR/changelog-section.md"
}

# release_pr_install_changelog [SRC [DEST]]: put this release's section on top of
# SRC (default CHANGELOG.md) and write the result to DEST (default SRC). The gh
# backend passes a downloaded copy and a scratch file, because it has no
# worktree to edit.
release_pr_install_changelog() {
    local tmp src="${1:-CHANGELOG.md}" dest="${2:-${1:-CHANGELOG.md}}"
    if [ -f "$src" ] && grep -qx "## $TAG" "$src"; then
        info "CHANGELOG.md already has $TAG"
        [ "$src" = "$dest" ] || cp "$src" "$dest" || die "cannot write $dest"
        return 0
    fi
    tmp="$(mktemp)"
    if [ -f "$src" ]; then
        awk -v sec="$NOTES_DIR/changelog-section.md" '
          NR == 1 && /^# Changelog[[:space:]]*$/ {
            print; print ""
            while ((getline line < sec) > 0) print line
            next
          }
          NR == 1 {
            print "# Changelog"; print ""
            while ((getline line < sec) > 0) print line
            print ""
          }
          { print }
        ' "$src" > "$tmp"
    else
        { printf '# Changelog\n\n'; cat "$NOTES_DIR/changelog-section.md"; } > "$tmp"
    fi
    mv "$tmp" "$dest" || die "cannot write $dest"
}

# release_pr_version_paths: the files the release rewrites, one path per line
# (release.version_file, release.version_json and each release.version_json_extra
# item). Dies on a bad setting; prints nothing when none is set.
release_pr_version_paths() {
    local rows
    rows="$(release_conf_version_files)" || return 1
    [ -n "$rows" ] || return 0
    printf '%s\n' "$rows" | cut -f2
}

# release_pr_install_versions: write the new version ($VERSION, X.Y.Z, no
# prefix) into each file release.yaml names, in the checkout. A "file" holds the
# version and nothing else; a "json" or "json_extra" file has exactly one line
# that sets "version" and only that value changes, so the rest of the file keeps
# its layout. A file already at the new version is left alone, which is what makes
# a re-run safe. Dies, changing nothing further, on a file that is missing, or a
# json file with no or several "version" lines.
release_pr_install_versions() {
    local rows kind path n tmp
    rows="$(release_conf_version_files)" || die "release.version_file, release.version_json or release.version_json_extra is not usable (above). Nothing was changed."
    [ -n "$rows" ] || return 0
    while IFS=$'\t' read -r kind path; do
        [ -f "$path" ] || die "release.version_$kind names $path, which is not a file in this checkout. Nothing was tagged."
        tmp="$NOTES_DIR/version.tmp"
        case "$kind" in
            file)
                printf '%s\n' "$VERSION" > "$tmp" || die "cannot write $tmp"
                ;;
            json|json_extra)
                n="$(grep -c -E '^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"[^"]*"' "$path" || true)"
                [ "$n" = 1 ] || die "$path has $n lines that set \"version\"; release.version_$kind needs exactly one. Nothing was tagged."
                sed -E "s/^([[:space:]]*\"version\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")/\1$VERSION\2/" "$path" > "$tmp" \
                    || die "cannot rewrite $path"
                ;;
        esac
        if cmp -s "$tmp" "$path"; then
            info "$path is already at $VERSION"
        else
            cat "$tmp" > "$path" || die "cannot write $path"
            ok "$path is now $VERSION"
        fi
        rm -f "$tmp"
    done <<< "$rows"
}

# Explicit --pr numbers, in the order given. Each must be merged into the
# default branch. Writes number|title|labels rows for the bump and the notes.
release_pr_explicit() {
    local dest="$1" n rec IFS
    : > "$dest"
    IFS=','
    for n in $WANT_PRS; do
        rec="$(release_pr_fetch "$n" 2>/dev/null)" || die "cannot read pull request #$n"
        release_pr_split "$rec"
        [ -n "$PR_F_NUM" ] || die "cannot read pull request #$n"
        [ "$PR_F_STATE" = MERGED ] || die "pull request #$n is ${PR_F_STATE:-unknown}, not merged"
        [ "$PR_F_BASE" = "$DEF" ] || die "pull request #$n targets ${PR_F_BASE:-unknown}, not $DEF"
        printf '%s|%s|%s\n' "$PR_F_NUM" "$PR_F_TITLE" "$PR_F_LABELS" >> "$dest"
    done
}

# Set ROWS from --pr, or from the pull requests merged after the last release
# pull request. Dies when the last tag and that pull request name different
# versions. Does not run inside a command substitution: it sets
# LAST_RELEASE_VERSION in this shell.
release_pr_prepare() {
    local raw="$NOTES_DIR/all-rows" chosen="$NOTES_DIR/chosen-rows" tv
    mkdir -p "$NOTES_DIR"
    merged_rows > "$raw"
    release_pr_scan_baseline "$raw"
    if [ -n "$LAST_TAG" ] && [ -n "$LAST_RELEASE_VERSION" ]; then
        tv="$(normalize_version "$LAST_TAG")" || tv=""
        [ "$tv" = "$LAST_RELEASE_VERSION" ] \
            || die "the last tag $LAST_TAG and the last release pull request (Release ${TAG_PREFIX}${LAST_RELEASE_VERSION}) name different versions.
       This script will not guess which one the next release follows."
    fi
    if [ -n "$WANT_PRS" ]; then
        release_pr_explicit "$chosen"
    else
        release_pr_keep_since "$raw" "$chosen"
    fi
    ROWS="$(cat "$chosen")"
}

release_pr_open_list() {
    gh pr list --repo "$SLUG" --state open --base "$DEF" --limit 30 \
        --json number,title,headRefName \
        --jq '.[] | "\(.number)|\(.title)|\(.headRefName)"' 2>/dev/null || true
}

# PR number already open for this branch or this title, or empty.
release_pr_open_number() {
    local branch="$1" n title head
    while IFS='|' read -r n title head; do
        [ -n "$n" ] || continue
        [ "$head" = "$branch" ] || [ "$title" = "Release $TAG" ] || continue
        printf '%s' "$n"
        return 0
    done <<EOF
$(release_pr_open_list)
EOF
}

# An open or merged release pull request this machine started and did not tag.
# consider_tag wins when the tag already exists; this only runs while RESUME
# is still empty.
release_pr_note_unfinished() {
    local f tag num rec n title head
    [ -z "$RESUME" ] || return 0
    for f in "$NOTES_DIR"/pr-num-*; do
        [ -f "$f" ] || continue
        tag="${f##*/pr-num-}"
        if [ -n "${VERSION:-}" ] && [ "$tag" != "$TAG_PREFIX$VERSION" ]; then
            continue
        fi
        if [ -n "$(local_tag_sha "$tag")" ] || [ -n "$(remote_tag_sha "$tag")" ]; then
            continue
        fi
        num="$(tr -d '[:space:]' < "$f")"
        [ -n "$num" ] || continue
        rec="$(release_pr_fetch "$num" 2>/dev/null)" || continue
        release_pr_split "$rec"
        case "$PR_F_STATE" in
            OPEN) RESUME=pr ;;
            MERGED) RESUME=merged ;;
            *) continue ;;
        esac
        TAG="$tag"
        VERSION="$(normalize_version "$TAG")" || { RESUME=""; continue; }
        PR_NUM="$num"
        return 0
    done
    while IFS='|' read -r n title head; do
        [ -n "$n" ] || continue
        release_pr_is_title "$title" || continue
        tag="${title#Release }"
        if [ -n "${VERSION:-}" ] && [ "$tag" != "$TAG_PREFIX$VERSION" ]; then
            continue
        fi
        if [ -n "$(local_tag_sha "$tag")" ] || [ -n "$(remote_tag_sha "$tag")" ]; then
            continue
        fi
        TAG="$tag"
        VERSION="$(normalize_version "$TAG")" || continue
        PR_NUM="$n"
        RESUME=pr
        return 0
    done <<EOF
$(release_pr_open_list)
EOF
}

# release_pr_required_checks -> the check names GitHub's rulesets require on
# $DEF, one per line, each once. Prints nothing when no ruleset requires one;
# classic branch protection is not reported here. Returns 1 when GitHub cannot
# be asked, which is not the same answer as "none".
release_pr_required_checks() {
    local names
    names="$(gh api "repos/$SLUG/rules/branches/$DEF" --paginate \
        --jq '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context' \
        2>/dev/null)" || return 1
    printf '%s\n' "$names" | awk 'NF && !seen[$0]++'
}

# The gh --jq program that prints "name<TAB>status<TAB>conclusion" for each
# check of a pull request. A check run has a name, a status and a conclusion; a
# commit status has a context and a state instead, and a ruleset can require
# either kind.
release_pr_rollup_jq() {
    printf '%s' '.statusCheckRollup[]? | [
        (.name // .context),
        (.status // (if .state == "PENDING" or .state == "EXPECTED" then "IN_PROGRESS" else "COMPLETED" end)),
        (.conclusion // .state // "-")
    ] | @tsv'
}

# release_pr_checks_state NUM REQUIRED -> "green", "pending", or "fail<TAB>why".
# REQUIRED is release_pr_required_checks' answer. A required check must
# conclude SUCCESS. With REQUIRED empty, every reported check must finish and
# not fail (SKIPPED and NEUTRAL pass), and at least one must be reported.
release_pr_checks_state() {
    local rows names req line status conclusion missing=0 bad=""
    rows="$(gh pr view "$1" --repo "$SLUG" --json statusCheckRollup \
        --jq "$(release_pr_rollup_jq)" 2>/dev/null)" || return 1
    names="$2"
    if [ -z "$names" ]; then
        names="$(printf '%s\n' "$rows" | awk -F'\t' 'NF && !seen[$1]++ { print $1 }')"
        [ -n "$names" ] || missing=1
    fi
    while IFS= read -r req; do
        [ -n "$req" ] || continue
        line="$(printf '%s\n' "$rows" | awk -F'\t' -v n="$req" '$1 == n { print; exit }')"
        if [ -z "$line" ]; then
            missing=1
            continue
        fi
        status="$(printf '%s\n' "$line" | awk -F'\t' '{ print $2 }')"
        conclusion="$(printf '%s\n' "$line" | awk -F'\t' '{ print $3 }')"
        if [ "$status" != COMPLETED ]; then
            missing=1
            continue
        fi
        case "$conclusion" in
            SUCCESS) ;;
            SKIPPED|NEUTRAL)
                [ -z "$2" ] || bad="${bad:+$bad; }$req concluded $conclusion" ;;
            *) bad="${bad:+$bad; }$req concluded $conclusion" ;;
        esac
    done <<< "$names"
    if [ -n "$bad" ]; then
        printf 'fail\t%s\n' "$bad"
        return 0
    fi
    if [ "$missing" -eq 1 ]; then
        printf 'pending\n'
        return 0
    fi
    printf 'green\n'
}

# Poll until every required check has concluded. No budget: a check that is
# still queued or running is not a reason to merge, and not a reason to stop.
release_pr_wait() {
    local num="$1" url="$2" required probe state detail waited=0 last_report=-1
    required="$(release_pr_required_checks)" \
        || die "cannot read which checks $DEF of $SLUG requires.
       PR #$num stays open and was NOT merged. Re-run ./create_release.sh."
    [ -n "$required" ] \
        || info "no ruleset on $DEF requires a check: waiting for every check PR #$num reports"
    while :; do
        probe="$(release_pr_checks_state "$num" "$required")" || die "cannot read the checks for PR #$num"
        state="${probe%%$'\t'*}"
        detail="${probe#*$'\t'}"
        [ "$detail" = "$probe" ] && detail=""
        case "$state" in
            green)
                [ "$waited" -gt 0 ] && info "the checks finished after a $(dur_human "$waited") wait"
                ok "the required checks on PR #$num are green"
                return 0
                ;;
            fail)
                [ "$BACKEND_KIND" = gh ] || git checkout "$DEF" 2>/dev/null || true
                die "a required check on PR #$num failed: $detail
       The pull request stays open: ${url:-PR #$num}
       Re-run ./create_release.sh and it will wait on this pull request again."
                ;;
        esac
        if [ "$last_report" -lt 0 ] || [ $((waited - last_report)) -ge 60 ]; then
            info "waiting for checks on PR #$num ($(dur_human "$waited") waited, still running)${url:+ $url}"
            last_report=$waited
        fi
        sleep "$CI_POLL"
        waited=$((waited + CI_POLL))
    done
}

# release_pr_merged_die NUM WHAT
# die for a step that failed AFTER the pull request merged. Same words every
# time, because the reader's first question is what state the repo is in: the
# pull request is merged on GitHub, nothing is tagged, and a re-run resumes.
release_pr_merged_die() {
    local num="$1" what="$2"
    die "$what
       PR #$num IS MERGED on GitHub. Nothing is tagged, and no release exists.
       Fix the cause above, then resume with:
         ./create_release.sh --version $TAG
       The re-run runs the gates again and tags the merge commit. A git backend
       first switches to $DEF and fast-forwards it to origin. It does not open
       another pull request."
}

release_pr_merge() {
    local num="$1" old
    if ! confirm "Merge PR #$num (Release $TAG)?" Y; then
        warn "not merged. PR #$num stays open."
        info "Finish it later with: ./create_release.sh --version $TAG"
        exit 0
    fi
    # Asked again here, not only in the preflight: the tool can break while the
    # script waits for CI, and everything after the merge needs it. Merging
    # first and finding out afterwards is the one order that strands a release.
    # When it did break, the next backend in the order is selected here.
    release_backend_recheck "PR #$num is open and was NOT merged. Nothing was tagged."
    gh pr merge "$num" --repo "$SLUG" --merge \
        || die "could not merge PR #$num. It stays open; re-run ./create_release.sh."
    ok "merged PR #$num"
    old="$SHA"
    backend_op after_merge "$num" "$old"
    if gate_on ci; then
        step "CI on the merge commit"
        GATE_FAILS=""
        gate_ci
        [ -z "$GATE_FAILS" ] || die "the merge commit has not passed CI:${GATE_FAILS}
       PR #$num is merged. Re-run once CI is green and this will tag only."
    fi
}

release_pr_open() {
    local branch="release/$TAG" url num existing
    release_pr_write_section
    notes_sanity "$NOTES_DIR/changelog-section.md"
    if [ "$DRY" -eq 1 ]; then
        printf '\n%s\n' "-------- changelog $TAG --------"
        cat "$NOTES_DIR/changelog-section.md"
        printf '%s\n' "----------------------"
        if [ "$BACKEND_KIND" = gh ]; then
            printf '  [dry-run] gh api -X POST repos/%s/git/refs -f ref=refs/heads/%s -f sha=%s\n' "$SLUG" "$branch" "$SHA"
            printf '  [dry-run] gh api -X PUT repos/%s/contents/CHANGELOG.md -f message=%s -f branch=%s ...\n' "$SLUG" "Release $TAG" "$branch"
        else
            printf '  [dry-run] git checkout -b %s\n' "$branch"
            [ -z "$(release_pr_version_paths)" ] || printf '  [dry-run] write %s into: %s\n' "$VERSION" "$(release_pr_version_paths | tr '\n' ' ')"
            printf '  [dry-run] git add CHANGELOG.md %s&& git commit -m %s\n' "$(release_pr_version_paths | tr '\n' ' ')" "Release $TAG"
            printf '  [dry-run] git push origin refs/heads/%s\n' "$branch"
        fi
        printf '  [dry-run] gh pr create --repo %s --base %s --head %s --title %s\n' \
            "$SLUG" "$DEF" "$branch" "Release $TAG"
        printf '  [dry-run] gh pr merge <N> --repo %s --merge\n' "$SLUG"
        return 0
    fi
    if ! confirm "Open a pull request $branch titled Release $TAG?" Y; then
        ok "stopped. Nothing was created."
        exit 0
    fi
    backend_op publish_branch "$branch"
    existing="$(release_pr_open_number "$branch")"
    if [ -n "$existing" ]; then
        num="$existing"
        info "PR #$num is already open for $branch"
        url="https://github.com/$SLUG/pull/$num"
    else
        url="$(gh pr create --repo "$SLUG" --base "$DEF" --head "$branch" \
            --title "Release $TAG" --body-file "$NOTES_DIR/changelog-section.md")" \
            || die "could not open the pull request. The branch $branch is pushed; re-run to try again."
        num="$(printf '%s\n' "$url" | sed -n 's|.*/pull/\([0-9][0-9]*\).*|\1|p' | head -1)"
        [ -n "$num" ] || die "the pull request was created but no number came back: $url"
    fi
    PR_NUM="$num"
    printf '%s\n' "$num" > "$NOTES_DIR/pr-num-$TAG"
    ok "PR #$num: Release $TAG"
    release_pr_wait "$num" "$url"
    release_pr_merge "$num"
}

# Put back the untracked release.aside paths that create_release.sh moved to
# $NOTES_DIR/aside before the worktree gate. A path already in the worktree is
# left alone, so the EXIT trap can call this after a call here. Returns 1 when
# a move fails (or the list cannot be read); the copies then stay in the aside
# directory.
release_pr_restore_aside() {
    local p dest dir paths
    [ -n "${NOTES_DIR:-}" ] || return 0
    dir="$NOTES_DIR/aside"
    [ -d "$dir" ] || return 0
    paths="$(release_conf_aside)" || return 1
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        dest="$dir/$p"
        [ -e "$dest" ] || continue
        [ -e "$p" ] && continue
        mv -- "$dest" "$p" || return 1
    done <<< "$paths"
    # One rmdir per directory (\;, not +): a batch would test the parent for
    # "empty" before its children were removed.
    find "$dir" -depth -type d -empty -exec rmdir {} \; 2>/dev/null || true
    return 0
}

# A resumed run starts wherever the last one stopped, which is the release
# branch after the pull request was opened or merged. Go back to the default
# branch and bring it level with origin, as the worktree gate needs, instead of
# making the user do it by hand. Needs the git preflight to have passed.
#
# Refuses a dirty tree BEFORE it switches anything: a checkout would carry the
# edits onto the default branch, where the next gate would refuse them anyway,
# one step further from where the user was. The caller sets aside the local
# release.aside paths first, so those untracked paths do not count.
#
# Leaves behind: on success, the default branch checked out and fast-forwarded.
# When the checkout works and the fast-forward does not, the default branch is
# checked out and unchanged. The release branch and every commit stay.
release_pr_resume_branch() {
    local dirty state
    case "$RESUME" in
        merged) state="PR #$PR_NUM is merged and nothing is tagged." ;;
        *)      state="PR #$PR_NUM is still open." ;;
    esac
    dirty="$(git status --porcelain)"
    if [ -n "$dirty" ]; then
        die "cannot resume $TAG: the working tree is not clean, and switching to $DEF would carry these edits with it:
$(printf '%s\n' "$dirty" | head -10 | sed 's/^/       /')
       $state Nothing was changed.
       Commit or set aside your own changes (this never stashes for you), then re-run."
    fi
    git checkout "$DEF" \
        || die "cannot switch back to $DEF to resume $TAG. $state Nothing was changed."
    git fetch --quiet --tags --prune origin \
        || die "cannot fetch origin to resume $TAG. $state $DEF is checked out; nothing else was changed."
    git merge --ff-only "refs/remotes/origin/$DEF" \
        || die "cannot fast-forward $DEF to origin/$DEF to resume $TAG. $state
       $DEF is checked out and unchanged. It has commits origin does not: look at
       them with  git log origin/$DEF..$DEF  and move them off $DEF first."
}

# Open the release pull request, or finish the one a previous run left open.
# A tag that already exists (RESUME push or release) is not this step.
release_pr_flow() {
    release_pr_restore_aside || die "cannot move the release.aside paths back from $NOTES_DIR/aside.
       They are still in that directory."
    [ "${GH_NEEDED:-1}" -eq 1 ] || return 0
    case "$RESUME" in
        pr)
            release_pr_wait "$PR_NUM" "https://github.com/$SLUG/pull/$PR_NUM"
            release_pr_merge "$PR_NUM"
            ;;
        "")
            release_pr_open
            ;;
        *)
            ;;
    esac
}
