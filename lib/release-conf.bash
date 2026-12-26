# shellcheck shell=bash
# =============================================================================
# File:        lib/release-conf.bash
# =============================================================================
#
# DESCRIPTION: The one reader for release.yaml.
#   Sourced by create_release.sh and `gu release`, after
#   lib/common.bash (it calls die from there). Keep the parsing here and
#   nowhere else: two readers of one config file is two answers to the same
#   question.
#
#   Why a parser at all. This repo's prerequisites are git and gh - there is
#   no yq, and adding one would mean an install step on every machine and CI
#   leg that cuts a release. So release.yaml is restricted to a subset awk can
#   read exactly, and the subset is enforced rather than assumed. See
#   release.yaml for it.
#
#   The parser itself is lib/yaml-subset.bash, shared with the gh/ config
#   reader. This file calls it with ALLOW_LISTS=1, as lib/gh-conf.bash does,
#   because release_backend lists the backends to try and the paths to look
#   for each program. Until release_backend existed release.yaml had no lists
#   and this called it with ALLOW_LISTS=0, so a list was refused, not read; a
#   list is still only read under a key, never as a bare line. Keeping the awk
#   in one place is the same rule as keeping the parsing in one place - two
#   programs for one subset is two answers to "is this file valid".
#
#   Strict on purpose, unlike a shell settings lookup that returns empty for a
#   key it cannot find, which is right for optional settings; here, a release that read "draft" from a typo is the exact
#   failure this file exists to prevent. Every unparseable line, duplicate
#   key, missing required key and non-boolean boolean stops the caller.
#
#   Holds no state: the file is re-parsed per call, which validates all of it
#   every time and leaves nothing to go stale. It is 50 lines of config.
#
# FUNCTIONS:
#   release_conf_file                 Path of the release.yaml being read
#   release_conf_flat [FILE]          Every setting as "dotted.key<TAB>value"
#   release_conf_get KEY [FILE]       The value, or empty when the key is absent
#   release_conf_require KEY [FILE]   The value, or die when absent or empty
#   release_conf_bool KEY [FILE]      Exit 0 for true, 1 for false, die otherwise
#   release_conf_keys PREFIX [FILE]   Child key names under PREFIX, one per line
#                                     (a list's name is given without its "[]")
#   release_conf_list KEY [FILE]      The items of the list under KEY, in order
#   release_conf_aside [FILE]         The release.aside paths, one per line:
#                                     untracked local paths the release moves
#                                     out of the worktree. Prints nothing when
#                                     there is no list. Returns 1, with a
#                                     message, on an empty, absolute, "." or
#                                     ".." path or one inside .git
#   release_conf_repo_slug URL        OWNER/NAME from a git remote URL, or nothing
#   release_conf_guards [FILE]        The release.guards scripts, one per line,
#                                     with the same path rules as release.aside
#   release_conf_maintainers [FILE]   The release.maintainers GitHub logins,
#                                     one per line. Returns 1 on a single value
#                                     instead of a list, or a bad login
#   release_conf_macos_checks [FILE]  The release.macos_checks commands, one per
#                                     line: "SCRIPT [ARG...]". Same path rules
#                                     as release.guards for SCRIPT
#   release_conf_version_files [FILE] The files the release writes the new
#                                     version to, as "KIND<TAB>PATH" (KIND is
#                                     file, json or json_extra), from
#                                     release.version_file, release.version_json
#                                     and the release.version_json_extra list.
#                                     Same path rules
#   release_conf_version_json_extra [FILE]  The release.version_json_extra
#                                     paths, one per line, with the same path
#                                     rules. Returns 1 when the key is given a
#                                     single value instead of a list
#
#   KEY is the dotted path: "release_schema.tag_prefix", "release.draft",
#   "release.workflow". Key names are lower_snake_case, except the three version
#   fields of release_schema, X, Y and Z, which are uppercase on purpose.
#
#   The release layout (what release_dirs and release_schema mean) is checked
#   here too, so create_release.sh and `gu release` refuse a file in the old
#   layout the same way:
#   release_conf_validate [FILE]      Die unless the layout is current: no
#                                     top-level tag_prefix, release_dirs is ".",
#                                     release_schema.tag_prefix is set, and
#                                     release_schema holds only known keys.
#                                     Warns about a leftover first_version
#   release_conf_tag_prefix [FILE]    The tag prefix, from release_schema
#   release_conf_dirs [FILE]          release_dirs: "." and nothing else yet
#   release_conf_schema_x [FILE]      X when release_schema has X, Y and Z, all
#                                     valid (X a whole number, Y and Z "auto").
#                                     Prints nothing and returns 3 when any of
#                                     the three is missing; dies on a bad value
#   release_conf_schema_hint [FILE] [X]  The lines to add for what is missing
#
# ENVIRONMENT:
#   RELEASE_CONF   Path of the release.yaml to read. Default: the one beside
#                  this library's checkout. Deliberately not $BU, which is a
#                  login-shell variable that can point at a different checkout
#                  entirely.
#
# EXIT CODES:
#   Never exits on its own; calls die (exit 1) on a bad file, a bad key or a
#   bad value, so the caller stops at the first problem rather than running a
#   release off a config it could not read.
#
# =============================================================================

if ! declare -F die >/dev/null 2>&1; then
    printf 'ERROR: lib/release-conf.bash must be sourced after lib/common.bash\n' >&2
    return 1 2>/dev/null || exit 1
fi

if ! declare -F yaml_subset_parse >/dev/null 2>&1; then
    # shellcheck source=yaml-subset.bash
    source "$(dirname "${BASH_SOURCE[0]}")/yaml-subset.bash"
fi

release_conf_file() {
    if [ -n "${RELEASE_CONF:-}" ]; then printf '%s' "$RELEASE_CONF"; return 0; fi
    local d
    d="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)" || return 0
    printf '%s' "$d/release.yaml"
}

# release_conf_flat [FILE] -> one "dotted.key<TAB>value" line per setting.
# The whole file is validated on every call, so a caller that reads one key
# still fails on a typo three sections below it.
release_conf_flat() {
    local f="${1:-}"
    [ -n "$f" ] || f="$(release_conf_file)"
    [ -f "$f" ] || die "release config not found: $f"
    _release_conf_parse "$f" || die "$f is not readable as release config"
}

# release.yaml's subset is the one WITH lists, for release_backend. Passing that
# explicitly, at the only place this file reads a config, is what keeps the
# subset a declared property of release.yaml rather than a side effect of
# which parser was handy.
_release_conf_parse() {
    yaml_subset_parse "$1" 1
}

# release_conf_get KEY [FILE] -> the value, or nothing when the key is absent.
# The flattened file is captured first rather than piped: die inside a pipeline
# would only kill the subshell, and a config error has to stop the caller.
release_conf_get() {
    local key="${1:-}" f="${2:-}" flat
    [ -n "$key" ] || die "release_conf_get needs a key"
    flat="$(release_conf_flat "$f")" || exit 1
    printf '%s\n' "$flat" | awk -F'\t' -v k="$key" '$1 == k { print $2 }'
}

release_conf_require() {
    local key="${1:-}" f="${2:-}" v where
    v="$(release_conf_get "$key" "$f")" || exit 1
    if [ -z "$v" ]; then
        where="$f"
        [ -n "$where" ] || where="$(release_conf_file)"
        die "$where has no value for \"$key\""
    fi
    printf '%s' "$v"
}

# release_conf_bool KEY -> 0 for true, 1 for false. Anything else is a typo,
# and a typo must never read as "off".
release_conf_bool() {
    local key="${1:-}" f="${2:-}" v
    v="$(release_conf_require "$key" "$f")" || exit 1
    case "$v" in
        true)  return 0 ;;
        false) return 1 ;;
        *) die "\"$key\" must be true or false, not \"$v\"" ;;
    esac
}

# _release_conf_flat_get FLAT KEY -> the value of KEY in an already-parsed FLAT.
_release_conf_flat_get() {
    printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == k { print $2 }'
}

# _release_conf_warn MESSAGE... -> a warning on stderr. `warn` when the caller
# has lib/common.bash's, a plain line when it is sourced somewhere without it.
_release_conf_warn() {
    if declare -F warn >/dev/null 2>&1; then warn "$*"; else printf 'WARN: %s\n' "$*" >&2; fi
}

# _release_conf_where [FILE] -> the path to name in a message.
_release_conf_where() {
    if [ -n "${1:-}" ]; then printf '%s' "$1"; else release_conf_file; fi
}

# release_conf_dirs [FILE] -> ".", or die. release_dirs names the directories a
# release covers. It is required, written out even though "." (the whole repo)
# is the only value, so the key's name is fixed and a file is ready for the
# sub-directory form recorded under "Future" in docs/release.md.
release_conf_dirs() {
    local f="${1:-}" v where
    v="$(release_conf_get release_dirs "$f")" || exit 1
    where="$(_release_conf_where "$f")"
    if [ -z "$v" ]; then
        die "$where has no release_dirs. Add this line at the left margin:
       release_dirs: \".\""
    fi
    if [ "$v" != "." ]; then
        die "$where: release_dirs is \"$v\", but sub-directory releases are not implemented yet. The only value is \".\" (the whole repo)."
    fi
    printf '%s' "$v"
}

# release_conf_tag_prefix [FILE] -> the tag prefix, read from release_schema.
# A top-level tag_prefix is the old layout and is REFUSED, not ignored: a
# prefix read from nowhere would tag the release under the wrong name.
release_conf_tag_prefix() {
    local f="${1:-}" flat where
    flat="$(release_conf_flat "$f")" || exit 1
    where="$(_release_conf_where "$f")"
    if [ -n "$(_release_conf_flat_get "$flat" tag_prefix)" ]; then
        die "$where: tag_prefix moved to release_schema.tag_prefix. Put it under release_schema:, and remove the top-level line."
    fi
    release_conf_require release_schema.tag_prefix "$f"
}

# release_conf_validate [FILE] -> die unless the release layout is current.
# Run once by each program that reads a release.yaml for a release, before it
# reads any value from it. Every other function here is strict about its own
# key; this one is strict about the file as a whole.
release_conf_validate() {
    local f="${1:-}" flat where k
    flat="$(release_conf_flat "$f")" || exit 1
    where="$(_release_conf_where "$f")"
    release_conf_tag_prefix "$f" >/dev/null || exit 1
    release_conf_dirs "$f" >/dev/null || exit 1
    for k in $(release_conf_keys release_schema "$f"); do
        case "$k" in
            tag_prefix|X|Y|Z) ;;
            *) die "$where: release_schema.$k is not a known key. The keys are tag_prefix, X, Y and Z (X, Y and Z are uppercase)." ;;
        esac
    done
    if [ -n "$(_release_conf_flat_get "$flat" first_version)" ]; then
        _release_conf_warn "$where: first_version is ignored. The first release is 0.1.0 when release_schema.X is 0 and X.0.0 when it is 1 or more. Remove the line."
    fi
}

# release_conf_schema_x [FILE] -> X, when release_schema has X, Y and Z set.
# Y and Z are the minor and the patch, chosen from the pull requests; "auto" is
# the only value they take, so a file that says anything else is wrong rather
# than a different policy. X is the major, set by hand: a whole number with no
# leading zero. Returns 3, printing nothing, when any of the three is missing:
# that is "no schema yet", which the caller answers with the lines to add or
# with --major/--minor/--patch. A value that is present and wrong dies.
release_conf_schema_x() {
    local f="${1:-}" flat where x y z
    flat="$(release_conf_flat "$f")" || exit 1
    where="$(_release_conf_where "$f")"
    x="$(_release_conf_flat_get "$flat" release_schema.X)"
    y="$(_release_conf_flat_get "$flat" release_schema.Y)"
    z="$(_release_conf_flat_get "$flat" release_schema.Z)"
    if [ -n "$x" ]; then
        case "$x" in
            0) ;;
            [1-9]*) case "$x" in *[!0-9]*) die "$where: release_schema.X must be a whole number, not \"$x\"." ;; esac ;;
            *) die "$where: release_schema.X must be a whole number with no leading zero, not \"$x\"." ;;
        esac
    fi
    [ -z "$y" ] || [ "$y" = auto ] || die "$where: release_schema.Y must be auto, not \"$y\"; the minor is chosen from the pull requests."
    [ -z "$z" ] || [ "$z" = auto ] || die "$where: release_schema.Z must be auto, not \"$z\"; the patch is chosen from the pull requests."
    [ -n "$x" ] && [ -n "$y" ] && [ -n "$z" ] || return 3
    printf '%s' "$x"
}

# release_conf_schema_hint [FILE] [X] -> the lines this file lacks, ready to
# paste. X is the major to suggest (default 0; a caller that knows the last
# tag passes its major). With no FILE, or one that does not exist, the whole of
# what a release.yaml needs for a release.
release_conf_schema_hint() {
    local f="${1:-}" major="${2:-0}" flat="" need_sec=1 k
    if [ -n "$f" ] && [ -f "$f" ]; then
        flat="$(release_conf_flat "$f")" || exit 1
    fi
    printf 'Add these lines to release.yaml (X: the major of your last tag, 0 when there is none):\n'
    if [ -z "$(_release_conf_flat_get "$flat" release_dirs)" ]; then
        printf '  release_dirs: "."\n'
    fi
    if [ -n "$flat" ] && printf '%s\n' "$flat" | grep '^release_schema\.' >/dev/null; then
        need_sec=0
        printf '  (under the existing release_schema:)\n'
    else
        printf '  release_schema:\n'
    fi
    if [ "$need_sec" -eq 1 ] || [ -z "$(_release_conf_flat_get "$flat" release_schema.tag_prefix)" ]; then
        printf '    tag_prefix: v\n'
    fi
    for k in X Y Z; do
        if [ -z "$(_release_conf_flat_get "$flat" "release_schema.$k")" ]; then
            case "$k" in
                X) printf '    X: %s       # Major: manual\n' "$major" ;;
                Y) printf '    Y: auto    # Minor: new features\n' ;;
                Z) printf '    Z: auto    # Patch: fixes and everything else\n' ;;
            esac
        fi
    done
}

# release_conf_keys PREFIX -> the child key names under PREFIX, one per line,
# in file order, so a caller never carries its own list of what a section holds.
release_conf_keys() {
    local prefix="${1:-}" f="${2:-}" flat
    [ -n "$prefix" ] || die "release_conf_keys needs a prefix"
    flat="$(release_conf_flat "$f")" || exit 1
    printf '%s\n' "$flat" | awk -F'\t' -v p="$prefix." '
        index($1, p) == 1 {
            rest = substr($1, length(p) + 1)
            if (index(rest, ".") == 0) { sub(/\[\]$/, "", rest); if (!(rest in seen)) { seen[rest] = 1; print rest } }
        }'
}

# release_conf_list KEY [FILE] -> the items of "KEY:" and "  - value" lines, one
# per line, in file order. Nothing for a key with no list; a caller that needs
# at least one item checks for itself.
release_conf_list() {
    local key="${1:-}" f="${2:-}" flat
    [ -n "$key" ] || die "release_conf_list needs a key"
    flat="$(release_conf_flat "$f")" || exit 1
    printf '%s\n' "$flat" | awk -F'\t' -v k="${key}[]" '$1 == k { print $2 }'
}

# release_conf_repo_slug URL: OWNER/NAME from a git remote URL (https, ssh://
# or scp-style, with or without a trailing .git), or nothing when URL is not
# one: a local path names no GitHub repo.
release_conf_repo_slug() {
    printf '%s\n' "${1:-}" | sed -n -E \
        -e 's#^(https?|ssh|git)://([^/@]+@)?[^/]+(:[0-9]+)?/([^/]+)/([^/]+)$#\4/\5#p' \
        -e 's#^([^/@]+@)?[^/:]+:([^/]+)/([^/]+)$#\2/\3#p' | sed 's#\.git$##' | head -1
}

# _release_conf_relpath_ok PATH: 0 when PATH is a plain relative path inside the
# repo. Both release.aside and the version files are moved or rewritten by the
# release, so a path that leaves the worktree, or names .git, is refused.
_release_conf_relpath_ok() {
    case "$1" in
        ""|.|/*|..|../*|*/..|*/../*|.git|.git/*) return 1 ;;
    esac
    return 0
}

# release_conf_aside [FILE]: the release.aside list, checked. The release moves
# each path into the repo's .git directory and back, so a path that is not a
# plain relative path inside the worktree would move something it must not.
release_conf_aside() {
    local f="${1:-}" items p
    items="$(release_conf_list release.aside "$f")" || return 1
    [ -n "$items" ] || return 0
    while IFS= read -r p; do
        if ! _release_conf_relpath_ok "$p"; then
            err "release.aside: \"$p\" is not allowed. Use a path inside the repo, relative to its top, that is not . or .git and has no .. in it."
            return 1
        fi
        printf '%s\n' "$p"
    done <<< "$items"
}

# release_conf_guards [FILE]: the release.guards list, checked: scripts, relative
# to the top of the repo, that the release runs before it tags (fast checks on
# its own gates). Prints nothing when there is no list. Returns 1, with a
# message, for a path that is not a plain relative path inside the repo.
release_conf_guards() {
    local f="${1:-}" items p
    items="$(release_conf_list release.guards "$f")" || return 1
    [ -n "$items" ] || return 0
    while IFS= read -r p; do
        if ! _release_conf_relpath_ok "$p"; then
            err "release.guards: \"$p\" is not allowed. Use a script path inside the repo, relative to its top, with no .. in it and not under .git."
            return 1
        fi
        printf '%s\n' "$p"
    done <<< "$items"
}

# _release_conf_strict_list KEY [FILE]: the items of the list under KEY. The key
# given a single value is refused: read as a list it would be ignored, and both
# keys that use this are gates, so "ignored" would mean "switched off".
_release_conf_strict_list() {
    local key="$1" f="${2:-}" v
    v="$(release_conf_get "$key" "$f")" || return 1
    if [ -n "$v" ]; then
        err "$key must be a list (\"  ${key#release.}:\" then \"    - item\" lines), not the single value \"$v\"."
        return 1
    fi
    release_conf_list "$key" "$f"
}

# release_conf_maintainers [FILE]: who may release, as GitHub logins. Prints
# nothing when there is no list, which means the repo does not restrict it.
release_conf_maintainers() {
    local f="${1:-}" items p
    items="$(_release_conf_strict_list release.maintainers "$f")" || return 1
    [ -n "$items" ] || return 0
    while IFS= read -r p; do
        case "$p" in
            ''|-*|*[!A-Za-z0-9-]*)
                err "release.maintainers: \"$p\" is not a GitHub login."
                return 1 ;;
        esac
        printf '%s\n' "$p"
    done <<< "$items"
}

# release_conf_macos_checks [FILE]: the commands scripts/macos-checks.sh runs,
# one "SCRIPT [ARG...]" per line. Prints nothing when there is no list.
release_conf_macos_checks() {
    local f="${1:-}" items p
    items="$(_release_conf_strict_list release.macos_checks "$f")" || return 1
    [ -n "$items" ] || return 0
    while IFS= read -r p; do
        if ! _release_conf_relpath_ok "${p%% *}"; then
            err "release.macos_checks: \"$p\" is not allowed. Start it with a script path inside the repo, relative to its top, with no .. in it and not under .git."
            return 1
        fi
        printf '%s\n' "$p"
    done <<< "$items"
}

# release_conf_version_files [FILE]: where the release writes the new version,
# as "KIND<TAB>PATH" lines. KIND is "file" (release.version_file: the file holds
# the version and nothing else), "json" (release.version_json: a JSON file with
# one top-level "version" line) or "json_extra" (each item of the
# release.version_json_extra list: more JSON files of the same form, for a repo
# whose plugins share one version). Printed in that order, so with no
# version_json_extra the output is what it was before the list existed. Prints
# nothing when none is set. Returns 1, with a message, for a path that is not a
# plain relative path inside the repo.
release_conf_version_files() {
    local f="${1:-}" key kind p extra
    for key in version_file version_json; do
        p="$(release_conf_get "release.$key" "$f")" || return 1
        [ -n "$p" ] || continue
        if ! _release_conf_relpath_ok "$p"; then
            err "release.$key: \"$p\" is not allowed. Use a path inside the repo, relative to its top, with no .. in it and not under .git."
            return 1
        fi
        kind="${key#version_}"
        printf '%s\t%s\n' "$kind" "$p"
    done
    extra="$(release_conf_version_json_extra "$f")" || return 1
    [ -n "$extra" ] || return 0
    while IFS= read -r p; do
        printf 'json_extra\t%s\n' "$p"
    done <<< "$extra"
}

# release_conf_version_json_extra [FILE]: the release.version_json_extra list,
# checked, one path per line. Each item is a JSON file with one top-level
# "version" line, rewritten and checked like release.version_json. Prints
# nothing when there is no list. Returns 1, with a message, for a path that is
# not a plain relative path inside the repo, and for the key given a single
# value instead of a list: read as a list, that value would be ignored, and a
# file the release silently skips is the drift this key exists to prevent.
release_conf_version_json_extra() {
    local f="${1:-}" items p
    p="$(release_conf_get release.version_json_extra "$f")" || return 1
    if [ -n "$p" ]; then
        err "release.version_json_extra must be a list (\"  version_json_extra:\" then \"    - path\" lines), not the single value \"$p\"."
        return 1
    fi
    items="$(release_conf_list release.version_json_extra "$f")" || return 1
    [ -n "$items" ] || return 0
    while IFS= read -r p; do
        if ! _release_conf_relpath_ok "$p"; then
            err "release.version_json_extra: \"$p\" is not allowed. Use a path inside the repo, relative to its top, with no .. in it and not under .git."
            return 1
        fi
        printf '%s\n' "$p"
    done <<< "$items"
}
