# shellcheck shell=bash
# =============================================================================
# File:        claude/skills/gu-common/release-notes.bash
# =============================================================================
#
# DESCRIPTION: The one answer to "what version and notes do these rows imply?"
#   Sourced by cmd/release.sh and by create_release.sh. It lives inside
#   gu-common, not lib/, because ~/.claude/skills/gu-common is a link and a
#   path that climbs out of that link does not land in this checkout.
#   create_release.sh reaches it by the checkout path; `gu release` reaches
#   it as a sibling of cmd/.
#
#   Rows are "number|title|labels", one per line, the same record both callers
#   already build. A number of "-" is a commit subject with no pull request.
#
#   THE VERSION RULE. The major version is never chosen by a pull request. It
#   is release_schema.X in the repo's release.yaml (or --major=N for one run),
#   and it must equal the last tag's major or be exactly one higher. Pull
#   requests choose only the other two numbers:
#     minor  any row that is a feature: a title starting feat, add, new or
#            introduce, or a feature/enhancement label. Z resets to 0
#     patch  everything else, a breaking change that is not a feature included
#   A breaking title (type!:) or label still lists the row under "Breaking" in
#   the notes; release_notes_breaking names the ones that got no version signal
#   so a caller can warn. The first release is 0.1.0 when X is 0 and X.0.0
#   when X is 1 or more.
#
#   One classifier decides both the notes and the bump (_RELEASE_NOTES_AWK), so
#   a row cannot be a feature in the notes and a patch in the version.
#
#   The prefix and X come from the repo's release.yaml when it has one, so a
#   suggestion and the notes on the tag cannot pick different prefixes.
#
# FUNCTIONS:
#   release_notes_bump ROWS          -> minor or patch (never major)
#   release_notes_breaking ROWS      -> "- TITLE (#N)" for each breaking row that
#                                       is not a feature, or nothing
#   release_notes_render ROWS        -> the Breaking / Features / Fixes / Other
#                                       notes
#   release_notes_next LAST PREFIX X ROWS
#                                    -> "VERSION REASON", or a return code:
#                                       1 LAST is not PREFIX + X.Y.Z
#                                       2 X is below LAST's major
#                                       3 X is more than one above LAST's major
#                                       4 X is not a whole number
#   release_notes_next_error CODE LAST PREFIX X SOURCE
#                                    -> the sentence for a return code of next
#   release_notes_major_of LAST PREFIX
#                                    -> LAST's major, or 0 when there is none
#   release_notes_version_major_ok X VERSION
#                                    -> exit 0 when VERSION's major is X
#   release_notes_hint TOP MAJOR     -> the release.yaml lines TOP lacks, with X
#                                       suggested as MAJOR
#   release_notes_settings TOP       -> "PREFIX X". X is "none" when TOP has no
#                                       release.yaml or its release_schema is
#                                       incomplete; a release.yaml in the old
#                                       layout stops the caller
#
# =============================================================================

# The one classifier. Both the bump and the notes run these two awk functions,
# so "is this row a feature" has one definition. S is the lower-cased title,
# LB the lower-cased labels. The prefix list is deliberately loose (a title that
# starts "address" or "newsletter" counts): changing it changes the notes of
# every repo, which is a separate decision from the version rule.
_RELEASE_NOTES_AWK='
function is_breaking(s, lb) { return (lb ~ /breaking/ || s ~ /^[a-z]+(\([^)]*\))?!:|breaking/) }
function is_feature(s, lb)  { return (lb ~ /feature|enhancement/ || s ~ /^(feat|add|new|introduce)/) }
'

# release_notes_bump ROWS -> minor or patch. Minor when any row is a feature,
# patch otherwise. Never major: that is release_schema.X.
release_notes_bump() {
    printf '%s\n' "$1" | awk -F'|' "$_RELEASE_NOTES_AWK"'
      is_feature(tolower($2), tolower($3)) { f = 1 }
      END { print (f ? "minor" : "patch") }'
}

# release_notes_breaking ROWS -> one "- TITLE (#N)" line for each row that is
# breaking and not a feature: the rows a patch or minor release carries
# without any version signal. Nothing when there are none.
release_notes_breaking() {
    printf '%s\n' "$1" | awk -F'|' "$_RELEASE_NOTES_AWK"'
      { s = tolower($2); lb = tolower($3)
        if (is_breaking(s, lb) && !is_feature(s, lb))
            printf "- %s%s\n", $2, ($1 == "-" ? "" : " (#" $1 ")") }'
}

# release_notes_render ROWS -> the notes body. Empty input prints nothing.
release_notes_render() {
    printf '%s\n' "$1" | awk -F'|' "$_RELEASE_NOTES_AWK"'
      { t=$2; n=($1=="-")?"":" (#"$1")"; s=tolower($2); lb=tolower($3)
        if (is_breaking(s, lb)) b=b"- "t n"\n";
        else if (is_feature(s, lb)) f=f"- "t n"\n";
        else if (lb ~ /bug/ || s ~ /^(fix|revert)/) x=x"- "t n"\n"; else o=o"- "t n"\n" }
      END { if(b)printf "## Breaking\n%s",b; if(f)printf "## Features\n%s",f; if(x)printf "## Fixes\n%s",x; if(o)printf "## Other\n%s",o }'
}

# release_notes_next LAST PREFIX X ROWS -> "VERSION REASON".
# No last tag: 0.1.0 when X is 0, X.0.0 when X is 1 or more; the reason is
# "first release". The bump is not applied to an empty history. Otherwise X
# must be LAST's major (minor or patch, from the rows) or one higher (X.0.0,
# reason "major"). Returns 1-4 as listed in the header; the caller says what to
# do about it with release_notes_next_error.
release_notes_next() {
    local last="$1" prefix="$2" x="$3" rows="$4" bump v M m p
    case "$x" in
        ''|*[!0-9]*) return 4 ;;
    esac
    x=$((10#$x))
    if [ -z "$last" ]; then
        if [ "$x" -eq 0 ]; then printf '0.1.0 first release\n'; else printf '%s.0.0 first release\n' "$x"; fi
        return 0
    fi
    v="${last#"$prefix"}"
    case "$v" in
        [0-9]*.[0-9]*.[0-9]*) ;;
        *) return 1 ;;
    esac
    M="${v%%.*}"; p="${v##*.}"; m="${v#*.}"; m="${m%%.*}"
    case "$M$m$p" in *[!0-9]*|"") return 1 ;; esac
    M=$((10#$M)); m=$((10#$m)); p=$((10#$p))
    if [ "$x" -lt "$M" ]; then return 2; fi
    if [ "$x" -gt $((M + 1)) ]; then return 3; fi
    if [ "$x" -eq $((M + 1)) ]; then
        printf '%s.0.0 major\n' "$x"
        return 0
    fi
    bump="$(release_notes_bump "$rows")"
    case "$bump" in
        minor) m=$((m + 1)); p=0 ;;
        *)     p=$((p + 1)) ;;
    esac
    printf '%s.%s.%s %s\n' "$M" "$m" "$p" "$bump"
}

# release_notes_next_error CODE LAST PREFIX X SOURCE -> one sentence for a
# non-zero return of release_notes_next. SOURCE says where X came from
# ("release_schema.X in release.yaml", "--major"), so the fix is named.
release_notes_next_error() {
    local code="$1" last="$2" prefix="$3" x="$4" src="$5" lm
    lm="${last#"$prefix"}"; lm="${lm%%.*}"
    case "$code" in
        1) printf 'the last tag %s is not %sX.Y.Z, so the next version cannot be worked out. Pass --version.\n' "$last" "$prefix" ;;
        2) printf 'the major version is %s (%s), but the last tag %s has major %s. The major cannot go down: set it to %s.\n' "$x" "$src" "$last" "$lm" "$lm" ;;
        3) printf 'the major version is %s (%s), but the last tag %s has major %s. The major rises one at a time: set it to %s or %s.\n' "$x" "$src" "$last" "$lm" "$lm" "$((10#$lm + 1))" ;;
        4) printf 'the major version must be a whole number, not "%s" (%s).\n' "$x" "$src" ;;
        *) printf 'the next version cannot be worked out (code %s).\n' "$code" ;;
    esac
}

# release_notes_major_of LAST PREFIX -> the major of LAST (PREFIX X.Y.Z), or 0
# when there is no last tag or it is not in that form. What a hint suggests for
# release_schema.X: the major the repo is already on.
release_notes_major_of() {
    local v="${1#"$2"}" M
    M="${v%%.*}"
    case "$M" in ''|*[!0-9]*) M=0 ;; esac
    printf '%s\n' "$((10#$M))"
}

# release_notes_version_major_ok X VERSION -> exit 0 when VERSION (X.Y.Z, no
# prefix) has major X. The release carries the major that release_schema.X
# says; a --version with another one is refused rather than tagged.
release_notes_version_major_ok() {
    local x="$1" v="$2" M
    case "$x" in ''|*[!0-9]*) return 1 ;; esac
    M="${v%%.*}"
    case "$M" in ''|*[!0-9]*) return 1 ;; esac
    [ "$((10#$M))" -eq "$((10#$x))" ]
}

# release_notes_hint TOP MAJOR -> the lines TOP's release.yaml lacks for a
# release, ready to paste (the whole of it when TOP has none). MAJOR is the
# value suggested for release_schema.X.
release_notes_hint() {
    local top="$1" major="$2" here root f=""
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || return 1
    root="$(cd "$here/../../.." && pwd)" || return 1
    [ -f "$root/lib/release-conf.bash" ] || return 1
    # shellcheck source=../../../lib/release-conf.bash
    source "$root/lib/release-conf.bash"
    [ ! -f "$top/release.yaml" ] || f="$top/release.yaml"
    release_conf_schema_hint "$f" "$major"
}

# release_notes_settings TOP -> "PREFIX X".
# Reads TOP/release.yaml through this checkout's release-conf when both exist.
# X is the schema's major, or "none" when there is nothing to suggest from:
# no release.yaml, or one without release_schema.X, .Y and .Z. A repo with no
# release.yaml keeps the historical prefix v, and gets no suggested version:
# `gu release` shows the lines to add instead of guessing a major. A
# release.yaml in the old layout (a top-level tag_prefix, no release_dirs) is
# refused with die, because a prefix read from the wrong place would be a
# suggestion under the wrong name.
release_notes_settings() {
    local top="$1" here root prefix x rc
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || return 1
    root="$(cd "$here/../../.." && pwd)" || return 1
    if [ -f "$top/release.yaml" ] && [ -f "$root/lib/release-conf.bash" ]; then
        # shellcheck source=../../../lib/release-conf.bash
        source "$root/lib/release-conf.bash"
        release_conf_validate "$top/release.yaml" || return 1
        prefix="$(release_conf_tag_prefix "$top/release.yaml")" || return 1
        x="$(release_conf_schema_x "$top/release.yaml")"; rc=$?
        case "$rc" in
            0) ;;
            3) x=none ;;
            *) return 1 ;;
        esac
        printf '%s %s\n' "$prefix" "$x"
        return 0
    fi
    printf '%s %s\n' v none
}
