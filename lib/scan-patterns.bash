# shellcheck shell=bash
# =============================================================================
# File:        lib/scan-patterns.bash
# =============================================================================
#
# DESCRIPTION: The one home for the secret / PII patterns this repo scans for.
#   Sourced by bin/env-scan (the scanner behind scripts/scan.sh and the
#   pre-commit hook) and by scripts/lib.sh (the export scrubbers). Keep the
#   definitions here and nowhere else: a copy that drifts is a hole in the gate.
#
#   Deliberately has no dependencies - not even lib/common.bash - because
#   scripts/lib.sh is sourced by scripts that never load the shell library.
#   The ONE exception is lib/main-checkout.bash, a sibling that ships in this
#   directory and is itself dependency-free; blocklist_file needs it to find
#   the repo's main working tree. It is sourced only if it is not already
#   loaded and the file is present, so a partial copy of lib/ degrades to "no
#   worktree fallback" instead of failing the scan.
#   Not named init-*, so env.sh's module loop does not source it into shells.
#
# VARIABLES:
#   SECRET_RE         private-key blocks and well-known token formats
#   ASSIGN_STRICT_RE  key/token/secret assignment whose value contains a digit.
#                     For scanning the repo, where a false positive blocks a
#                     commit, so precision matters more than reach.
#   ASSIGN_RE         the same, without the digit requirement. For scrubbing
#                     your own rc files on export, where dropping one extra
#                     line is cheap and the reason is logged.
#   PATH_RE           absolute home paths, themselves treated as PII
#   PATH_OK_RE        placeholder home paths that are fine to publish
#   EMAIL_RE          email addresses
#   EMAIL_OK_RE       placeholder / machine addresses that are fine to publish
#
# FUNCTIONS:
#   blocklist_file DIR    print the blocklist path for repo DIR, or nothing
#   blocklist_pattern DIR print the terms as one alternation, or nothing.
#                         Returns 2 when a list is there but cannot be used
#
#   A list that cannot be used stops the scan; it never reads as "no terms".
#   The terms are handed to grep as one alternation, and grep rejects all of
#   it for one term that is not a valid extended regex, so a caller that
#   carried on would check nothing while reporting clean. Every caller of
#   blocklist_pattern must check its status.
#
#   DIR's own .blocklist.local wins. When DIR has none and DIR is a LINKED
#   WORKTREE, both fall back to the list in the same repo's main working tree.
#   Only when there is no list in either place do they print nothing, and the
#   blocklist check is then skipped. blocklist.example is a TEMPLATE, never a
#   live blocklist: its placeholder terms (/Users/yourname, your\.name@) are
#   exactly the strings PATH_OK_RE and EMAIL_OK_RE allow on purpose, so using
#   it as a blocklist would flag the documentation it is meant to illustrate.
#
#   Your real terms are per-machine and uncommittable by nature: a public repo
#   cannot carry the list of names it must not mention. So CI cannot check
#   them - the pre-commit hook on your machine is the gate for those, and CI
#   can only check them if you give it the list as a repository secret. See
#   docs/privacy.md.
#
# =============================================================================

SECRET_RE='(-----BEGIN [A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|sk-[A-Za-z0-9_-]{20,}|AIza[0-9A-Za-z_-]{30,}|eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{15,}\.)'

# A literal with a digit inside it; words and $VARS are not secrets.
ASSIGN_STRICT_RE='(key|token|secret|passw(or)?d|passwd|credential|auth|bearer)[A-Za-z0-9_]*[[:space:]]*[=:][[:space:]]*["'"'"']?[A-Za-z0-9_/+.=-]{3,}[0-9][A-Za-z0-9_/+.=-]{3,}'

# No digit required: reaches "password=correcthorsebattery" too.
ASSIGN_RE='(key|token|secret|passw(or)?d|passwd|credential|auth|bearer)[A-Za-z0-9_]*[[:space:]]*[=:][[:space:]]*["'"'"']?[^[:space:]"'"'"'$(]{6,}'

PATH_RE='/Users/[A-Za-z0-9._-]+|/home/[A-Za-z0-9._-]+'
PATH_OK_RE='^/(Users|home)/(username|me|you|yourname|your_name|name|user|USER|someone|runner|ubuntu|ec2-user|\.\.\.)$'
EMAIL_RE='[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
EMAIL_OK_RE='^(git@|first[._]last@|firstname[._]lastname@|\.+@|you@|me@|user@|name@|your[._]?name@|noreply@|[A-Za-z0-9._%+-]*@users\.noreply\.github\.com$|[A-Za-z0-9._%+-]+@openssh\.com$)'

# Finding a repo's main working tree is lib/main-checkout.bash's job. Source it
# rather than keeping a second copy of that one-liner, which would be free to
# drift. Guarded both ways: skip it when already loaded, and tolerate its
# absence so this file still answers without the worktree fallback.
if ! command -v main_checkout_path >/dev/null 2>&1; then
    _scan_patterns_dir="$(dirname "${BASH_SOURCE[0]}")"
    if [ -f "$_scan_patterns_dir/main-checkout.bash" ]; then
        # shellcheck source=main-checkout.bash
        . "$_scan_patterns_dir/main-checkout.bash"
    fi
    unset _scan_patterns_dir
fi

# blocklist_file [DIR]: the live blocklist for repo DIR, or nothing when neither
# DIR nor the main working tree of DIR's repo has one.
# DIR defaults to $SCAN_ROOT, which each caller sets to the repo it means.
#
# Do NOT fall back to $BU here: $BU is exported into every login shell by
# env.sh and may point at a DIFFERENT checkout than the one being scanned.
# The worktree fallback below is not that mistake. git resolves the main working
# tree from DIR itself, so it can only ever reach the SAME repo as DIR - never
# whichever checkout a login shell happens to point at.
#
# Why the fallback exists: .blocklist.local is git-ignored, by necessity, so it
# does not travel into a linked worktree. Without this, every worktree scanned
# with its own path silently skipped the whole blocklist category - and the
# working rules say to do all work in a worktree, so that was the normal case,
# not the edge case. It fails closed: the fallback can only ever ADD terms to
# check, never drop one, and DIR's own list still wins when it has one.
blocklist_file() {
    local dir="${1:-${SCAN_ROOT:-}}"
    local main
    [ -n "$dir" ] || return 0
    if [ -f "$dir/.blocklist.local" ]; then
        printf '%s\n' "$dir/.blocklist.local"
        return 0
    fi
    command -v main_checkout_path >/dev/null 2>&1 || return 0
    main="$(main_checkout_path "$dir")"
    [ -n "$main" ] || return 0
    [ "$main" != "$dir" ] || return 0
    [ -f "$main/.blocklist.local" ] && printf '%s\n' "$main/.blocklist.local"
    return 0
}

# blocklist_pattern [DIR]: the terms as one ERE alternation, or nothing.
# Returns 2, printing nothing on stdout, when the list cannot be read or a term
# is not a valid ERE. stderr then names the file and the line numbers, never a
# term: the terms are the private names, and CI logs on a public repo are public.
# Each term is compiled on its own, so that the lines can be named and so that
# a term such as "name\" cannot turn the "|" after it into a literal.
# A trailing carriage return is dropped: a list with CRLF line endings (an
# editor on Windows, or a CI secret pasted that way) would otherwise hold terms
# that match no LF line, and the scan would report clean.
blocklist_pattern() {
    local f line n=0 rc bad="" pat="" skip_re='^[[:space:]]*(#|$)'
    f="$(blocklist_file "${1:-}")"
    [ -n "$f" ] || return 0
    if [ ! -r "$f" ]; then
        printf 'blocklist: cannot read %s\n' "$f" >&2
        return 2
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        line="${line%$'\r'}"
        [[ $line =~ $skip_re ]] && continue
        # No input, so the status is 1 for a usable term and 2 for one grep
        # cannot compile. grep's own message is dropped: it may quote the term.
        rc=0
        grep -iE -e "$line" </dev/null >/dev/null 2>&1 || rc=$?
        if [ "$rc" -gt 1 ]; then bad="$bad $n"; continue; fi
        pat="${pat:+$pat|}$line"
    done < "$f"
    if [ -n "$bad" ]; then
        printf 'blocklist: %s: not a valid extended regex on line(s):%s\n' "$f" "$bad" >&2
        printf 'blocklist: fix or remove them; no term can be checked until then.\n' >&2
        return 2
    fi
    [ -n "$pat" ] || return 0
    # Valid terms can still be too much for grep once joined.
    rc=0
    grep -iE -e "$pat" </dev/null >/dev/null 2>&1 || rc=$?
    if [ "$rc" -gt 1 ]; then
        printf 'blocklist: %s: the terms cannot be used together as one regex\n' "$f" >&2
        return 2
    fi
    printf '%s\n' "$pat"
}
