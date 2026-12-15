# shellcheck shell=bash
# =============================================================================
# File:        lib/release-tag.bash
# =============================================================================
#
# DESCRIPTION: What a published tag is. create_release.sh asks this (through
#   its git backend), so the peel of an annotated tag and the X.Y.Z filter
#   live in one place and cannot drift into two awks.
#
#   Holds no state and calls nothing else. The caller fetches the tags; this
#   only reads them.
#
# FUNCTIONS:
#   release_tag_peel TAG     stdin is `git ls-remote --tags` lines
#                            ("<sha> <ref>", one per line). Prints the commit
#                            the tag points at: the peeled "^{}" line when the
#                            tag is annotated, otherwise the plain line.
#                            Prints nothing when the tag is absent.
#   release_tag_strip PREFIX TAG
#                            Prints TAG with PREFIX removed when what remains
#                            is X.Y.Z (a trailing non-digit fails later, the
#                            same way normalize_version always did). Return 1
#                            otherwise.
#   release_tag_select PREFIX asc|desc
#                            stdin is tag names. Prints those that are
#                            PREFIX + X.Y.Z, sorted by version. asc is oldest
#                            first (a list of releases). desc is newest
#                            first (an unfinished release).
#
# =============================================================================

release_tag_peel() {
    awk -v t="refs/tags/$1" '
        $2 == t "^{}" { peeled = $1 }
        $2 == t       { plain  = $1 }
        END { print (peeled != "" ? peeled : plain) }'
}

release_tag_strip() {
    local v="${2#"$1"}"
    case "$v" in
        [0-9]*.[0-9]*.[0-9]*) printf '%s\n' "$v" ;;
        *) return 1 ;;
    esac
}

release_tag_select() {
    local prefix="$1" dir="${2:-asc}"
    local -a keys
    if [ "$dir" = desc ]; then keys=(-k1,1nr -k2,2nr -k3,3nr); else keys=(-k1,1n -k2,2n -k3,3n); fi
    sed "s/^$prefix//" \
        | awk -F. 'NF == 3 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/' \
        | sort -t. "${keys[@]}" \
        | sed "s/^/$prefix/"
}
