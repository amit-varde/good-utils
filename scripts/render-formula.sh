#!/usr/bin/env bash
# =============================================================================
# File:        scripts/render-formula.sh
# =============================================================================
#
# DESCRIPTION: Print the Homebrew formula of gu for one tarball: the template
#   packaging/homebrew/gu.rb.tmpl with its download URL and checksum filled in.
#   scripts/test-formula.sh and the release workflow both use it, so the formula
#   that is tested is the formula that is published.
#
# USAGE:
#   scripts/render-formula.sh --url URL --sha256 HASH [--out FILE]
#   scripts/render-formula.sh -h | --help
#
# OPTIONS:
#   --url URL       https:// or file:// address of gu-<version>.tar.gz. Homebrew
#                   reads the version from it.
#   --sha256 HASH   The 64 lowercase hex digits of the tarball
#   --out FILE      Write the formula to FILE (default: stdout)
#
# EXIT CODES:
#   0 - Rendered
#   1 - Not rendered; the reason is printed and FILE is left as it was
#   2 - Bad usage
#
# OTHER:
#   The URL becomes text inside a Ruby string, so only characters that cannot
#   end the string or start an interpolation are accepted.
#   State: FILE only. It is written under a temporary name and moved into
#   place, so a killed run leaves no partial formula.
#
# =============================================================================
set -uo pipefail

_SELF="${BASH_SOURCE[0]}"
REPO="$(cd "$(dirname "$_SELF")/.." && pwd)" || exit 1
# shellcheck source=../lib/common.bash
source "$REPO/lib/common.bash"
handle_help "$@"

TEMPLATE="$REPO/packaging/homebrew/gu.rb.tmpl"

usage_err() { err "$*"; printf 'Try: scripts/render-formula.sh --help\n' >&2; exit 2; }

URL=""
SHA=""
OUT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --url)      [ $# -gt 1 ] || usage_err "--url needs a value"; URL="$2"; shift ;;
        --url=*)    URL="${1#--url=}" ;;
        --sha256)   [ $# -gt 1 ] || usage_err "--sha256 needs a value"; SHA="$2"; shift ;;
        --sha256=*) SHA="${1#--sha256=}" ;;
        --out)      [ $# -gt 1 ] || usage_err "--out needs a file"; OUT="$2"; shift ;;
        --out=*)    OUT="${1#--out=}" ;;
        -h|--help)  show_help; exit 0 ;;
        *)          usage_err "unknown argument: $1" ;;
    esac
    shift
done
[ -n "$URL" ] || usage_err "--url is required"
[ -n "$SHA" ] || usage_err "--sha256 is required"

case "$URL" in
    https://?*|file:///?*) ;;
    *) die "--url must start with https:// or file://" ;;
esac
case "$URL" in
    *[!A-Za-z0-9._~:/%+-]*) die "--url holds a character that is not allowed in the formula (allowed: letters, digits and . _ ~ : / % + -)" ;;
esac
case "$SHA" in
    *[!0-9a-f]*) die "--sha256 is not lowercase hex" ;;
esac
[ "${#SHA}" -eq 64 ] || die "--sha256 is not 64 digits long"

[ -f "$TEMPLATE" ] || die "no template: $TEMPLATE"
TEXT="$(cat "$TEMPLATE")" || die "cannot read $TEMPLATE"
for mark in @URL@ @SHA256@; do
    case "$TEXT" in
        *"$mark"*) ;;
        *) die "$TEMPLATE has no $mark" ;;
    esac
done
TEXT="${TEXT//@URL@/$URL}"
TEXT="${TEXT//@SHA256@/$SHA}"

if [ -z "$OUT" ]; then
    printf '%s\n' "$TEXT"
    exit 0
fi
TMP_OUT="$OUT.tmp.$$"
trap 'rm -f "$TMP_OUT"' EXIT
printf '%s\n' "$TEXT" > "$TMP_OUT" || die "cannot write $TMP_OUT"
mv -f "$TMP_OUT" "$OUT" || die "cannot write $OUT"
