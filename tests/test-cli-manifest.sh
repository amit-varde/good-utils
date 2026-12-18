#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-cli-manifest.sh
# Description: packaging/manifest-cli.yaml is tracked and complete, and the
#              reader of package manifests refuses what it should.
# -----------------------------------------------------------------------------
# Why this exists. The tarball holds only what the manifest lists. A library
# left off the list passes every test that runs from a checkout and breaks only
# on a user's machine. The properties below are:
#
#   * release.yaml names the manifest, and it reads cleanly
#   * every listed path is a tracked file
#   * every tracked file under bin/, tools/, gh/, plugins/gu/bin and
#     plugins/gu/libexec is listed, with the licence, the notice, the README and
#     the version file
#   * every file a listed script sources, runs or reads by a path from its own
#     root is listed. A source line this test cannot resolve FAILS it, so a new
#     way of loading a file cannot slip past
#   * nothing that must not ship is listed: identities.yaml, the skills, tests,
#     local secrets
#   * the reader refuses a directory, a pattern, a missing file, a duplicate,
#     an unknown key, and a manifest with no name or no files
#
# The dependency scan is also run on copies of the list with one library taken
# out, so a scan that finds nothing cannot pass.
#
# Usage: tests/test-cli-manifest.sh
# Exit:  0 all checks passed, 1 a check failed
# State: a temp directory, removed on exit. The repo is only read.
# Bash 3.2 (macOS /bin/bash) safe.
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/cli-manifest-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_NOSYSTEM=1 HOME="$T/home"
mkdir -p "$HOME"
# shellcheck source=../lib/common.bash
source "$REPO/lib/common.bash"
# shellcheck source=../lib/release-conf.bash
source "$REPO/lib/release-conf.bash"
# shellcheck source=../lib/release-tarball.bash
source "$REPO/lib/release-tarball.bash"
cd "$REPO" || exit 1

pass=0
fail=0
check() { # NAME CONDITION [DETAIL]
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else echo "  FAIL $1"; fail=$((fail + 1)); [ -z "${3:-}" ] || printf '%s\n' "$3" | sed 's/^/       /'; fi
}
NL='
'
# in_list PATH LIST -> 0 when LIST (one path per line) holds PATH. A case, not
# "printf | grep -q": under pipefail that fails at random.
in_list() { case "$NL$2$NL" in *"$NL$1$NL"*) return 0 ;; esac; return 1; }
without() { printf '%s\n' "$2" | grep -v -x -F "$1"; } # without PATH LIST
is_tracked() { git ls-files --error-unmatch -- "$1" >/dev/null 2>&1; }

# norm PATH -> PATH with "." and ".." resolved, without touching the disk
norm() {
  local IFS=/ part out=""
  for part in $1; do
    case "$part" in
      ""|.) ;;
      ..) case "$out" in */*) out="${out%/*}" ;; *) out="" ;; esac ;;
      *) out="${out:+$out/}$part" ;;
    esac
  done
  printf '%s' "$out"
}

# source_args FILE -> "line<TAB>the rest of the line" for every . or source
# command in FILE: at the start of a line, or after ; & | { ( then else do.
source_args() {
  awk '
    /^[[:space:]]*#/ { next }
    {
      line = $0
      while (match(line, /(^|[;&|{(]|[[:space:]](then|else|do)[[:space:]])[[:space:]]*(\.|source)[[:space:]]+/)) {
        line = substr(line, RSTART + RLENGTH)
        # a quoted or variable path, or a plain script name; anything else is
        # a jq or awk "." inside a program string
        if (line ~ /^["$\/]/ || line ~ /^[A-Za-z0-9_.\/-]+\.(sh|bash)/) print FNR "\t" line
      }
    }
  ' "$1"
}

is_script() {
  case "$1" in bin/*|tools/*|plugins/gu/bin/*|*.sh|*.bash) return 0 ;; esac
  return 1
}

# deps LIST -> one line per problem: a file a listed script needs that LIST
# does not hold, or a source command that cannot be resolved. Also writes the
# number of source commands it looked at to $T/seen.
deps() {
  local list="$1" f num rest suffix base target dir ref seen=0
  while IFS= read -r f; do
    [ -n "$f" ] && is_script "$f" && [ -f "$f" ] || continue
    dir="$(dirname "$f")"
    while IFS=$'\t' read -r num rest; do
      [ -n "$num" ] || continue
      seen=$((seen + 1))
      # gu loads cmd/<verb>.sh by name; every file there is required by the
      # directory rule below instead.
      if [ "$f" = plugins/gu/bin/gu ]; then case "$rest" in '"$f"'*) continue ;; esac; fi
      suffix="$(printf '%s\n' "$rest" | awk 'match($0, /\/[A-Za-z0-9_.\/-]*\.(sh|bash)/) { print substr($0, RSTART + 1, RLENGTH - 1) }')"
      if [ -z "$suffix" ]; then echo "$f:$num: cannot tell what this sources: $rest"; continue; fi
      case "$rest" in
        '"$BU/'*|'"$ENV_DIR/'*)               base="" ;;
        '"$GU_HOME/'*|'"$root/'*|'"$here/'*)  base=plugins/gu/libexec ;;
        *)                                    base="$dir" ;;
      esac
      target="$(norm "$base/$suffix")"
      in_list "$target" "$list" || echo "$f:$num: sources $target, which is not listed"
    done <<EOF_SOURCES
$(source_args "$f")
EOF_SOURCES
    # files run or read, not sourced: "$BU/bin/run-cmd", "$GU_HOME/pretty.awk"
    for ref in $(grep -v '^[[:space:]]*#' "$f" | grep -oE '\$\{?(BU|ENV_DIR|GU_HOME)\}?/[A-Za-z0-9_./-]+'); do
      case "$ref" in *GU_HOME*) base=plugins/gu/libexec ;; *) base="" ;; esac
      target="$(norm "$base/${ref#*/}")"
      [ -f "$target" ] && is_tracked "$target" || continue
      in_list "$target" "$list" || echo "$f: uses $target, which is not listed"
    done
  done <<EOF_LIST
$list
EOF_LIST
  echo "$seen" > "$T/seen"
}

echo "== the manifest reads =="
MANIFEST="$(release_conf_get release.tarball_manifest "$REPO/release.yaml")"
check "release.yaml names packaging/manifest-cli.yaml" '[ "$MANIFEST" = packaging/manifest-cli.yaml ]' "$MANIFEST"
# The working tree's manifest, checked against the index: the test must see a
# change before it is committed, so it reads the file and not a commit.
flat="$(yaml_subset_parse "$REPO/$MANIFEST" 1)"; rc=$?
check "it is in the accepted YAML subset" '[ "$rc" -eq 0 ]'
NAME="$(printf '%s\n' "$flat" | awk -F'\t' '$1 == "name" { print $2 }')"
LIST="$(printf '%s\n' "$flat" | awk -F'\t' '$1 == "files[]" { print $2 }')"
check "the package is named gu" '[ "$NAME" = gu ]' "$NAME"
check "no other keys" '[ -z "$(printf "%s\n" "$flat" | awk -F"\t" "\$1 != \"name\" && \$1 != \"files[]\"")" ]'

echo "== tracked, and complete =="
bad=""
for f in $LIST; do
  release_tarball_path_ok "$f" && is_tracked "$f" && [ -f "$f" ] || bad="$bad$f$NL"
done
check "every listed path is a tracked file" '[ -z "$bad" ]' "$bad"
dups="$(printf '%s\n' "$LIST" | sort | uniq -d)"
check "no path is listed twice" '[ -z "$dups" ]' "$dups"
bad=""
# spawn and wt-new are links to plugins/gu/scripts/spawn, which needs scripts/ and config/
# beside it; the tarball has neither, so they stay out (packaging/manifest-cli.yaml says so).
for f in $(git ls-files bin tools gh plugins/gu/bin plugins/gu/libexec) LICENSE NOTICE README.md plugins/gu/VERSION; do
  case $f in plugins/gu/bin/spawn|plugins/gu/bin/wt-new) continue ;; esac
  in_list "$f" "$LIST" || bad="$bad$f$NL"
done
check "every file of the shipped directories is listed" '[ -z "$bad" ]' "$bad"
bad=""
for f in $LIST; do
  case "$f" in
    identities.yaml|*/identities.yaml|tests/*|plugins/gu/skills/*|*.blocklist*|.env|*/.env|*.env) bad="$bad$f$NL" ;;
  esac
done
check "nothing that must not ship is listed" '[ -z "$bad" ]' "$bad"

echo "== every file a script needs is listed =="
problems="$(deps "$LIST")"
check "sources and file references all resolve to listed files" '[ -z "$problems" ]' "$problems"
seen="$(cat "$T/seen")"
check "the scan looked at the source commands it should ($seen, at least 30)" '[ "$seen" -ge 30 ]'
# Take one needed file out at a time: the scan has to name it.
for gone in lib/common.bash lib/term-colors.bash lib/main-checkout.bash lib/yaml-subset.bash \
            lib/scan-patterns.bash lib/gh-conf.bash bin/run-cmd gh/pr_templates.yaml \
            plugins/gu/libexec/lib.sh plugins/gu/libexec/lib/yaml-subset.bash \
            plugins/gu/libexec/release-notes.bash plugins/gu/libexec/cmd/lock.sh \
            plugins/gu/libexec/hooks/guard-hook.sh plugins/gu/libexec/pretty.awk; do
  problems="$(deps "$(without "$gone" "$LIST")")"
  check "without $gone the scan says so" 'case "$problems" in *" $gone, which is not listed"*) true ;; *) false ;; esac' "$problems"
done

echo "== the reader refuses what it should =="
R="$T/repo"; mkdir -p "$R/dir" && git -C "$R" init -q -b main
printf 'a\n' > "$R/a.txt"; printf 'b\n' > "$R/dir/b.txt"
man() { printf '%s\n' "$@" > "$R/m.yaml"; }
MAIL='tests@cli.invalid' # env-scan:ignore - .invalid is reserved and unroutable
save() {
  git -C "$R" add -A
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL="$MAIL" GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL="$MAIL" \
    git -C "$R" commit -q --allow-empty -m t
}
load() { ( cd "$R" && release_tarball_manifest_load HEAD m.yaml && printf '%s:%s' "$TARBALL_MANIFEST_NAME" "${TARBALL_MANIFEST_FILES[*]}" ) 2>&1; }
refused() { # NAME EXPECTED-TEXT LINE...
  local name="$1" want="$2" out rc; shift 2
  man "$@"; save
  out="$(load)"; rc=$?
  check "$name" '[ "$rc" -ne 0 ] && case "$out" in *"$want"*) true ;; *) false ;; esac' "rc=$rc: $out"
}
man 'name: pkg' 'files:' '  - a.txt' '  - dir/b.txt'; save
out="$(load)"; rc=$?
check "a good manifest loads its name and files" '[ "$rc" -eq 0 ] && [ "$out" = "pkg:a.txt dir/b.txt" ]' "rc=$rc: $out"
man 'name: other' 'files:' '  - a.txt'   # not committed
out="$(load)"
check "it reads the commit, not the working tree" '[ "$out" = "pkg:a.txt dir/b.txt" ]' "$out"
refused "a directory is refused"        "is not a file in" 'name: pkg' 'files:' '  - dir'
refused "a pattern is refused"          "is not a file path" 'name: pkg' 'files:' '  - "*.txt"'
refused "pathspec magic is refused"     "is not a file path" 'name: pkg' 'files:' '  - ":(top)a.txt"'
refused "a path out of the repo is refused" "is not a file path" 'name: pkg' 'files:' '  - ../a.txt'
refused "a missing file is refused"     "is not a file in" 'name: pkg' 'files:' '  - gone.txt'
refused "a duplicate is refused"        "listed twice" 'name: pkg' 'files:' '  - a.txt' '  - a.txt'
refused "an unknown key is refused"     "not a known key" 'name: pkg' 'extra: x' 'files:' '  - a.txt'
refused "no name is refused"            "needs a name" 'files:' '  - a.txt'
refused "a name with a slash is refused" "needs a name" 'name: a/b' 'files:' '  - a.txt'
refused "no files is refused"           "lists no files" 'name: pkg'
refused "a broken line is refused"      "not a readable manifest" 'name pkg'
out="$( (cd "$R" && release_tarball_manifest_load HEAD nothing.yaml) 2>&1)"; rc=$?
check "a manifest that is not in the commit is refused" '[ "$rc" -ne 0 ] && case "$out" in *"no nothing.yaml in HEAD"*) true ;; *) false ;; esac' "$out"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
