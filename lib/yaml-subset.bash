# shellcheck shell=bash
# =============================================================================
# File:        lib/yaml-subset.bash
# =============================================================================
#
# DESCRIPTION: The one YAML parser in this repo, as an enforced subset.
#   Sourced after lib/common.bash (it calls die from there; setup.sh defines its
#   own die instead). Four callers sit on top of it and each declares the subset
#   it accepts:
#     lib/release-conf.bash    release.yaml, ALLOW_LISTS=0
#     lib/gh-conf.bash         gh/*.yaml, ALLOW_LISTS=1
#     bin/env-scan-commits     identities.yaml, ALLOW_LISTS=1
#     setup.sh                 setup.yaml, ALLOW_LISTS=1
#
#   The second line read lib/branchset-conf.bash until 2026-12-08: no such file
#   has ever existed, and the reader it meant is lib/gh-conf.bash.
#
#   Why a parser at all. This repo's prerequisites are git, curl, gh and
#   sqlite3 - there is no yq, and adding one would mean a tools/install_yq.sh
#   for macOS plus four Linux package managers and an install step in both CI
#   legs, in a repo whose whole value is "clone it onto any machine and it
#   works". So the config files are restricted to a subset awk can read
#   exactly, and the subset is enforced rather than assumed.
#
#   Strict on purpose. Every unparseable line, duplicate key, missing value and
#   stray indent stops the caller with "file:line: what is wrong". A config
#   that read a gate from a typo as empty is the failure this file prevents, so
#   nothing outside the subset is ever skipped.
#
#   Holds no state: the file is re-parsed per call, which validates all of it
#   every time and leaves nothing to go stale.
#
#   Not named init-*, so env.sh's module loop does not source it into shells.
#
# THE SUBSET:
#   * "key: value" at the left margin            -> key
#   * "key:" at the left margin, then
#     "  key: value" indented by two spaces      -> key.child
#   * blank lines, and "#" comment lines
#   * a value may be bare, 'single-quoted' or "double-quoted"
#   * on a bare value, whitespace followed by "#" starts a trailing comment
#
#   With ALLOW_LISTS=1, and only then, one more form:
#   * "key:" with nothing after the colon, then "  - value" lines indented two
#     spaces further, which flatten to one "key[]<TAB>value" line per item, in
#     file order. A left-margin "key:" opens a section or a list depending on
#     what follows it; the two are told apart by the next content line.
#
#   Never accepted, in either subset: tabs, a third level of nesting, anchors,
#   flow collections ({} []), block scalars (| >), duplicate keys, a reopened
#   section, and empty values. `key:` opens a section or a list and `key: ""`
#   is refused, because once the quotes come off the two are the same line.
#
# FUNCTIONS:
#   yaml_subset_parse FILE ALLOW_LISTS   Print "dotted.key<TAB>value" lines, or
#                                        name the offending line on stderr and
#                                        return 3. ALLOW_LISTS is 0 or 1.
#
# EXIT CODES:
#   Never exits on its own. Returns 3 for a file outside the subset and leaves
#   it to the caller - which is a conf library with its own wording - to die.
#
# =============================================================================

if ! declare -F die >/dev/null 2>&1; then
    printf 'ERROR: lib/yaml-subset.bash must be sourced after lib/common.bash\n' >&2
    return 1 2>/dev/null || exit 1
fi

# One awk program, so the accepted subset is defined in one place and cannot
# drift between a reader and a validator. ALLOW_LISTS only ever adds the list
# form: with it 0, every line this program accepts and every line it refuses is
# what it accepted and refused before lists existed.
yaml_subset_parse() {
    awk -v file="$1" -v lists="${2:-0}" '
        BEGIN { SQ = sprintf("%c", 39) }       # a single quote, unwritable inside this program
        function fail(msg) {
            printf("%s:%d: %s\n", file, FNR, msg) > "/dev/stderr"
            bad = 1
            exit 3
        }
        # scalar VALUE -> the value, with quotes and any trailing comment
        # removed. Sets QUOTED so the caller can tell an explicitly empty
        # value ("key: \"\"", which is refused) from a key that opens a
        # section ("key:" with nothing after the colon at all).
        function scalar(s) {
            QUOTED = 0
            sub(/^[[:space:]]+/, "", s)
            if (substr(s, 1, 1) == "\"") {
                QUOTED = 1
                s = substr(s, 2)
                if (index(s, "\"") == 0) fail("unterminated double quote")
                return substr(s, 1, index(s, "\"") - 1)
            }
            if (substr(s, 1, 1) == SQ) {
                QUOTED = 1
                s = substr(s, 2)
                if (index(s, SQ) == 0) fail("unterminated single quote")
                return substr(s, 1, index(s, SQ) - 1)
            }
            if (match(s, /[[:space:]]#/)) s = substr(s, 1, RSTART - 1)
            sub(/[[:space:]]+$/, "", s)
            # With lists off, a list item ("  - name") has no colon and is
            # caught by the rule below, so a leading "-" here is only ever a
            # negative number.
            if (s ~ /^[[{&*|>]/) fail("anchors, flow collections and block scalars are not supported here")
            return s
        }
        index($0, "\t") > 0 { fail("tab character; indent with two spaces") }
        /^[[:space:]]*$/    { next }
        /^[[:space:]]*#/    { next }
        {
            indent = match($0, /[^ ]/) - 1
            body = substr($0, indent + 1)

            # A list item, in the subset that has them. Checked before the
            # key rule so the message names the real problem: with lists off
            # this block is skipped and "- one" falls through to "no colon",
            # exactly as it did before lists existed.
            if (lists == 1 && body ~ /^-([[:space:]]|$)/) {
                if (listkey == "") fail("a list item with no \"key:\" above it")
                if (indent != listindent) fail("a list item of \"" listkey "\" is indented " listindent " spaces, not " indent)
                item = scalar(substr(body, 2))
                if (item == "") fail("an empty list item; give it a value or remove the line")
                printf("%s[]\t%s\n", listkey, item)
                next
            }

            # Anything else is "key: value" or "key:", and closes any open list.
            listkey = ""

            if (indent != 0 && indent != 2) fail("indent must be 0 or 2 spaces, not " indent)

            colon = index(body, ":")
            if (colon == 0) fail("no \":\" - every line is \"key: value\" or \"key:\"")
            key = substr(body, 1, colon - 1)
            if (key !~ /^[A-Za-z_][A-Za-z0-9_-]*$/) fail("not a key name: \"" key "\"")
            val = scalar(substr(body, colon + 1))

            if (val == "" && QUOTED) fail("\"" key "\" has an empty value; give it a value or remove the key")
            if (val == "") {
                if (indent == 0) {
                    if (key in opened) fail("section \"" key "\" is already open above")
                    opened[key] = 1
                    section = key
                    # A left-margin "key:" may open a section or a list. Which
                    # one it is, is decided by the next content line: an
                    # indented key clears listkey above, a "- item" uses it.
                    if (lists == 1) {
                        if (key in seen) fail("duplicate key \"" key "\"")
                        seen[key] = 1
                        listkey = key
                        listindent = 2
                    }
                    next
                }
                if (lists != 1) fail("\"" key "\" has no value, and only a left-margin key opens a section")
                if (section == "") fail("\"" key "\" is indented but no section is open above it")
                # An indented "key:" cannot open a third level of keys, so in
                # this subset it only ever opens a list.
                full = section "." key
                if (full in seen) fail("duplicate key \"" full "\"")
                seen[full] = 1
                listkey = full
                listindent = 4
                next
            }
            if (indent == 0) {
                full = key
                section = ""
            } else {
                if (section == "") fail("\"" key "\" is indented but no section is open above it")
                full = section "." key
            }
            if (full in seen) fail("duplicate key \"" full "\"")
            seen[full] = 1
            printf("%s\t%s\n", full, val)
        }
        END { if (bad) exit 3 }
    ' "$1"
}
