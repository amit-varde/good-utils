# shellcheck shell=bash
# =============================================================================
# File:        lib/gh-conf.bash
# =============================================================================
#
# DESCRIPTION: The one reader for the GitHub governance configs in gh/.
#   Sourced by tools/gh_ruleset.sh (gh/branchset_rules.yaml) and
#   tools/gh_pr_template.sh (gh/pr_templates.yaml), after lib/common.bash (it
#   calls die from there). Keep the reading here and nowhere else: two readers
#   of one config file is two answers to the same question.
#
#   Parses through lib/yaml-subset.bash with ALLOW_LISTS=1, because a ruleset
#   is a list of ref patterns, status checks and bypass actors. Everything else
#   about the subset - two key levels, no tabs, no anchors, no empty values -
#   is the same as release.yaml's, and is enforced, not assumed.
#
#   Strict on purpose, like lib/release-conf.bash and unlike env_conf_get in
#   lib/common.bash. A ruleset that read "enforcement" from a typo as empty
#   would quietly leave a public repo unprotected, which is the failure this
#   file exists to prevent, so every bad line stops the caller.
#
#   FILE is required everywhere, with no default. There are two configs under
#   gh/ and each script owns which one it reads (--conf), so a reader that
#   guessed would be one wrong guess away from applying tag rules from a
#   template config.
#
#   Holds no state: the file is re-parsed per call, which validates all of it
#   every time, so a caller that reads one key still fails on a typo three
#   sections below it.
#
#   Not named init-*, so env.sh's module loop does not source it into shells.
#
# FUNCTIONS:
#   gh_conf_flat FILE           Every setting as "dotted.key<TAB>value"; a list
#                               item is "dotted.key[]<TAB>value", in file order
#   gh_conf_get KEY FILE        The value, or empty when the key is absent
#   gh_conf_require KEY FILE    The value, or die when absent or empty
#   gh_conf_bool KEY FILE       Exit 0 for true, 1 for false, die otherwise
#   gh_conf_list KEY FILE       The list items under KEY, one per line, in order
#   gh_conf_keys PREFIX FILE    Child key names under PREFIX, one per line, in
#                               file order, with the "[]" of a list stripped
#   gh_conf_sections FILE       The left-margin section names, in file order:
#                               the ruleset or template names the config holds
#
#   KEY is the dotted path: "default_branch.enforcement", "bug.source".
#
# EXIT CODES:
#   Never exits on its own; calls die (exit 1) on a bad file, a bad key or a
#   bad value, so the caller stops at the first problem rather than writing a
#   ruleset built from a config it could not read.
#
# =============================================================================

if ! declare -F die >/dev/null 2>&1; then
    printf 'ERROR: lib/gh-conf.bash must be sourced after lib/common.bash\n' >&2
    return 1 2>/dev/null || exit 1
fi

if ! declare -F yaml_subset_parse >/dev/null 2>&1; then
    # shellcheck source=yaml-subset.bash
    source "$(dirname "${BASH_SOURCE[0]}")/yaml-subset.bash"
fi

# The gh/ configs are the subset WITH lists. Passing that explicitly, at the
# only place this file reads a config, keeps the subset a declared property of
# these files rather than a side effect of which parser was handy.
gh_conf_flat() {
    local f="${1:-}"
    [ -n "$f" ] || die "gh_conf_flat needs a file"
    [ -f "$f" ] || die "GitHub config not found: $f"
    yaml_subset_parse "$f" 1 || die "$f is not readable as a GitHub config"
}

# The flattened file is captured first rather than piped: die inside a pipeline
# would only kill the subshell, and a config error has to stop the caller.
gh_conf_get() {
    local key="${1:-}" f="${2:-}" flat
    [ -n "$key" ] || die "gh_conf_get needs a key"
    flat="$(gh_conf_flat "$f")" || exit 1
    printf '%s\n' "$flat" | awk -F'\t' -v k="$key" '$1 == k { print $2 }'
}

gh_conf_require() {
    local key="${1:-}" f="${2:-}" v
    v="$(gh_conf_get "$key" "$f")" || exit 1
    [ -n "$v" ] || die "$f has no value for \"$key\""
    printf '%s' "$v"
}

# gh_conf_bool KEY -> 0 for true, 1 for false. Anything else is a typo, and a
# typo must never read as "off": that is the difference between a protected
# branch and one that only looks protected.
gh_conf_bool() {
    local key="${1:-}" f="${2:-}" v
    v="$(gh_conf_require "$key" "$f")" || exit 1
    case "$v" in
        true)  return 0 ;;
        false) return 1 ;;
        *) die "\"$key\" must be true or false, not \"$v\" ($f)" ;;
    esac
}

# gh_conf_list KEY -> the items of "KEY:" + "  - value", one per line, in file
# order. Empty for a key that has no list, which a caller treats as "no
# patterns given" and checks for itself where the API requires at least one.
gh_conf_list() {
    local key="${1:-}" f="${2:-}" flat
    [ -n "$key" ] || die "gh_conf_list needs a key"
    flat="$(gh_conf_flat "$f")" || exit 1
    printf '%s\n' "$flat" | awk -F'\t' -v k="${key}[]" '$1 == k { print $2 }'
}

# gh_conf_keys PREFIX -> the child key names under PREFIX, one per line, in
# file order, so a caller never carries its own list of what a section holds.
gh_conf_keys() {
    local prefix="${1:-}" f="${2:-}" flat
    [ -n "$prefix" ] || die "gh_conf_keys needs a prefix"
    flat="$(gh_conf_flat "$f")" || exit 1
    printf '%s\n' "$flat" | awk -F'\t' -v p="$prefix." '
        index($1, p) == 1 {
            rest = substr($1, length(p) + 1)
            if (index(rest, ".") == 0) { sub(/\[\]$/, "", rest); print rest }
        }'
}

# gh_conf_sections -> the left-margin names that open a section, in file order.
# This is how --enable-all and --list learn what the config holds without the
# script carrying a second copy of the names.
gh_conf_sections() {
    local f="${1:-}" flat
    flat="$(gh_conf_flat "$f")" || exit 1
    printf '%s\n' "$flat" | awk -F'\t' '
        {
            dot = index($1, ".")
            if (dot == 0) next
            name = substr($1, 1, dot - 1)
            if (name in seen) next
            seen[name] = 1
            print name
        }'
}
