#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        scripts/sync-libexec-libs.sh
# DESCRIPTION: Keep plugins/gu/libexec/lib/ identical to the top-level lib/.
#   A plugin is installed as a copy of plugins/gu alone, so gu cannot reach the
#   repo's lib/. The few libraries gu needs are therefore kept inside the
#   plugin. lib/ is the source of truth; this script copies from it.
#   The list of files lives in scripts/libexec-libs.list, not in this script.
# USAGE:       scripts/sync-libexec-libs.sh [--check]
#   (no flag)  copy every listed file from lib/ into plugins/gu/libexec/lib/
#   --check    change nothing; exit 1 and name each file that differs or is missing
# EXIT:        0 in step, 1 a file differs, is missing or is not listed in the
#              destination, 2 bad usage or an unreadable list
# STATE:       writes only under plugins/gu/libexec/lib/. Re-running is safe; it
#              stops half way only if the disk fails, and a re-run finishes it.
# -----------------------------------------------------------------------------
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIST="$ROOT/scripts/libexec-libs.list"
DEST="$ROOT/plugins/gu/libexec/lib"

mode=write
case "${1:-}" in
  "") ;;
  --check) mode=check ;;
  -h|--help) sed -n '2,15p' "${BASH_SOURCE[0]}"; exit 0 ;;
  *) echo "usage: $0 [--check]" >&2; exit 2 ;;
esac
[ -r "$LIST" ] || { echo "cannot read $LIST" >&2; exit 2; }

rc=0
listed=""
while IFS= read -r name; do
  case "$name" in ''|'#'*) continue ;; esac
  listed="$listed $name"
  src="$ROOT/lib/$name"
  [ -f "$src" ] || { echo "listed but not in lib/: $name" >&2; rc=1; continue; }
  if [ "$mode" = write ]; then
    mkdir -p "$DEST" && cp "$src" "$DEST/$name" || { echo "cannot copy $name" >&2; rc=1; }
  elif ! cmp -s "$src" "$DEST/$name"; then
    echo "differs or missing: plugins/gu/libexec/lib/$name (run scripts/sync-libexec-libs.sh)" >&2
    rc=1
  fi
done < "$LIST"

# A file in the destination that the list does not name would drift unseen.
if [ -d "$DEST" ]; then
  for f in "$DEST"/*; do
    [ -e "$f" ] || continue
    case " $listed " in *" ${f##*/} "*) ;; *) echo "not listed: plugins/gu/libexec/lib/${f##*/}" >&2; rc=1 ;; esac
  done
fi
[ "$rc" = 0 ] && [ "$mode" = check ] && echo "libexec/lib is in step with lib/"
exit "$rc"
