#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        scripts/check-pr-text.sh
# DESCRIPTION: Scan the text of a pull request (title, body) for what must not
#   reach a public repository: secrets, absolute home paths, personal email
#   addresses and the terms in the blocklist. bin/env-scan reads files and
#   bin/env-scan-commits reads commit messages; a pull request's title and body
#   live only on GitHub, so neither sees them and this does.
#
#   It uses the same patterns as env-scan (lib/scan-patterns.bash), so the two
#   cannot disagree about what a leak is. The matching text is never printed
#   (it may be the secret itself): only the file name, line number and category.
# USAGE:       scripts/check-pr-text.sh FILE...
#              scripts/check-pr-text.sh -          # read standard input
# ENVIRONMENT: SCAN_ROOT  the repo whose .blocklist.local applies (default: this repo)
# EXIT:        0 clean, 1 findings, 2 bad usage or a blocklist that cannot be
#              used (unreadable, or a term that is not a valid regex)
# FAILURE:     a missing blocklist is announced, not hidden: the other categories
#              still run and the summary says the blocklist was skipped.
# STATE:       read-only. Writes one temp file, removed on exit.
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCAN_ROOT="${SCAN_ROOT:-$REPO}"
# shellcheck source=../lib/scan-patterns.bash
. "$REPO/lib/scan-patterns.bash"

[ $# -ge 1 ] || { echo "usage: check-pr-text.sh FILE... (or - for standard input)" >&2; exit 2; }
case "$1" in
    -h|--help) sed -n '3,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
esac

BL="$(blocklist_pattern)" || exit 2   # fail closed; it has said why
nfind=0
nfiles=0
hit() { nfind=$((nfind + 1)); printf '  [%s] %s:%s\n' "$1" "$2" "$3"; }

# scan_re LABEL CATEGORY REGEX [-i] [OK_REGEX]: report each matching line. A line
# whose matches all fit OK_REGEX (documented placeholders) is fine.
scan_re() {
    local label="$1" cat="$2" re="$3" ci="${4:-}" ok="${5:-}" line n text file="$6"
    while IFS= read -r line; do
        n="${line%%:*}"; text="${line#*:}"
        case "$text" in *env-scan:ignore*) continue ;; esac
        if [ -n "$ok" ]; then
            printf '%s\n' "$text" | grep -oE ${ci:+-i} -e "$re" | grep -vE -e "$ok" >/dev/null || continue
        fi
        hit "$cat" "$label" "$n"
    done < <(grep -nE ${ci:+-i} -e "$re" -- "$file" 2>/dev/null)
}

tmp="$(mktemp "${TMPDIR:-/tmp}/check-pr-text.XXXXXX")" || { echo "cannot create a temp file" >&2; exit 2; }
trap 'rm -f "$tmp"' EXIT

for arg in "$@"; do
    if [ "$arg" = "-" ]; then label="<stdin>"; cat > "$tmp"; file="$tmp"
    elif [ -f "$arg" ]; then label="$arg"; file="$arg"
    else echo "check-pr-text: no such file: $arg" >&2; exit 2; fi
    nfiles=$((nfiles + 1))
    scan_re "$label" secret    "$SECRET_RE"        ""  ""            "$file"
    scan_re "$label" assign    "$ASSIGN_STRICT_RE" -i  ""            "$file"
    scan_re "$label" abs-path  "$PATH_RE"          ""  "$PATH_OK_RE" "$file"
    scan_re "$label" email     "$EMAIL_RE"         ""  "$EMAIL_OK_RE" "$file"
    [ -z "$BL" ] || scan_re "$label" blocklist "$BL" -i "" "$file"
done

note=""
[ -n "$BL" ] || note=", no blocklist so no blocklist check"
if [ "$nfind" -eq 0 ]; then
    echo "check-pr-text: clean ($nfiles text(s)$note)"
    exit 0
fi
echo "check-pr-text: $nfind finding(s) in $nfiles text(s)$note. Edit the pull request, then re-run the check."
exit 1
