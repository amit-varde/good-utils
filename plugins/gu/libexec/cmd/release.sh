# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: release [repo] [--target BRANCH] - last tag, what merged since, grouped notes draft and the suggested next version
# shellcheck source=../release-notes.bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/../release-notes.bash"

# Advisory lines, printed as "WARN <name>: <why>". None of them stops `gu release`;
# the skill reads them and decides. They read origin/<target>, the commit a tag
# would land on, never the working tree.

# release_warn_default_branch TOP TARGET -> a WARN default-branch line, or nothing.
# A release belongs on main (or master). Fires when the target is anything else,
# or when origin/HEAD - the branch GitHub serves by default - is a working branch
# (feature/*, claude/*, fix/*), even if --target main was given.
release_warn_default_branch() {
  local top="$1" target="$2" head why=""
  head=$(G "$top" symbolic-ref --short refs/remotes/origin/HEAD | sed 's#^origin/##')
  [ -n "$head" ] || head=$(G "$top" ls-remote --symref origin HEAD | sed -n 's#^ref: refs/heads/\([^[:space:]]*\).*#\1#p')
  case "$target" in main|master) ;; *) why="the target is $target, not main or master" ;; esac
  case "$head" in feature/*|claude/*|fix/*)
    why="${why:+$why; }origin's default branch is $head, a working branch" ;;
  esac
  [ -z "$why" ] || echo "WARN default-branch: $why. Make main the repo's default branch before tagging"
}

# release_warn_no_ci TOP REF -> a WARN no-ci line when REF has no workflow file.
release_warn_no_ci() {
  G "$1" ls-tree --name-only "$2" .github/workflows/ | grep -qE '\.ya?ml$' \
    || echo "WARN no-ci: $2 has no .github/workflows/*.yml, so nothing checks the commit you would tag"
}

# release_version_files TOP REF -> "path=value", one per version file REF holds.
# grep, sed and awk only: this runs on hosts whose newest python is 3.6, so no
# toml or json module. The files, at the root unless shown:
#   pyproject.toml [project].version     Cargo.toml [package].version
#   package.json "version"               VERSION (its first line)
#   __version__ in src/*/__init__.py or */__init__.py
# A file that holds no version (an __init__.py without __version__, a
# version.workspace = true) is left out rather than reported empty.
release_version_files() {
  local top="$1" ref="$2" f v
  G "$top" ls-tree -r --name-only "$ref" \
    | grep -E '^(pyproject\.toml|package\.json|Cargo\.toml|VERSION|src/[^/]+/__init__\.py|[^/]+/__init__\.py)$' \
    | while IFS= read -r f; do
        case "$f" in
          pyproject.toml) v=$(G "$top" show "$ref:$f" | release_toml_version project) ;;
          Cargo.toml)     v=$(G "$top" show "$ref:$f" | release_toml_version package) ;;
          package.json)   v=$(G "$top" show "$ref:$f" | awk '
                            match($0, /"version"[[:space:]]*:[[:space:]]*"[^"]*"/) {
                              s = substr($0, RSTART, RLENGTH); sub(/^"version"[[:space:]]*:[[:space:]]*"/, "", s)
                              sub(/"$/, "", s); print s; exit }') ;;
          VERSION)        v=$(G "$top" show "$ref:$f" | sed -n '1{s/^[[:space:]]*//;s/[[:space:]]*$//;p;}') ;;
          *)              v=$(G "$top" show "$ref:$f" | awk -v q="'" '
                            /^__version__[[:space:]]*=/ && match($0, "\"[^\"]*\"|" q "[^" q "]*" q) {
                              print substr($0, RSTART + 1, RLENGTH - 2); exit }') ;;
        esac
        [ -z "$v" ] || printf '%s=%s\n' "$f" "$v"
      done
}

# release_toml_version SECTION < file -> the quoted version = "..." in [SECTION].
release_toml_version() {
  awk -v want="[$1]" -v q="'" '
    /^[[:space:]]*\[/ { s = $0; gsub(/[[:space:]]/, "", s); sub(/\].*/, "]", s); in_s = (s == want); next }
    in_s && /^[[:space:]]*version[[:space:]]*=/ && match($0, "\"[^\"]*\"|" q "[^" q "]*" q) {
      print substr($0, RSTART + 1, RLENGTH - 2); exit }'
}

main() {
  local repo="" target="" a
  while [ $# -gt 0 ]; do case "$1" in --target) target="$2"; shift ;; *) repo="$1" ;; esac; shift; done
  local top; top=$(resolve_repo "$repo"); cd "$top" || exit 1
  [ -n "$target" ] || target=$(default_branch "$top")
  G "$top" fetch --quiet --tags origin 2>/dev/null
  local last; last=$(git describe --tags --abbrev=0 "origin/$target" 2>/dev/null)
  kv target "origin/$target @ $(git rev-parse --short "origin/$target")"
  kv last-tag "${last:-none}$( [ -n "$last" ] && echo " ($(git log -1 --format=%cs "$last"))")"
  kv recent-tags "$(git tag --sort=-creatordate | head -5 | tr '\n' ' ')"
  release_warn_default_branch "$top" "$target"
  release_warn_no_ci "$top" "origin/$target"
  local vfiles nver
  vfiles=$(release_version_files "$top" "origin/$target")
  kv version-files "$( [ -n "$vfiles" ] && printf '%s\n' "$vfiles" | tr '\n' ' ' | sed 's/ $//' || echo none)"
  nver=$(printf '%s\n' "$vfiles" | sed -n 's/^[^=]*=//p' | sort -u | grep -c .)
  [ "$nver" -le 1 ] || echo "WARN version-mismatch: the version files disagree ($(printf '%s\n' "$vfiles" | tr '\n' ' ' | sed 's/ $//')). Make them one version before tagging"
  local range="origin/$target"; [ -n "$last" ] && range="$last..origin/$target"
  local subjects; subjects=$(git log --format='%s' --no-merges "$range")
  kv commits-since "$(printf '%s\n' "$subjects" | grep -c .)"
  [ -n "$subjects" ] || { echo "nothing to release"; return; }

  local since=""; [ -n "$last" ] && since="merged:>=$(git log -1 --format=%cs "$last")"
  local prs; prs=$(ghq pr list --state merged --base "$target" --limit 200 ${since:+--search "$since"} \
      --json number,title,labels --jq '.[] | "\(.number)|\(.title)|\([.labels[].name]|join(","))"' 2>/dev/null)
  [ -n "$prs" ] || prs=$(printf '%s\n' "$subjects" | sed 's/^/-|/; s/$/|/')   # no gh: fall back to commit subjects
  local settings prefix x suggested ver reason rc breaking src
  settings="$(release_notes_settings "$top")" || return 1
  prefix="${settings%% *}"; x="${settings#* }"
  src="release_schema.X in release.yaml"
  if [ "$x" = none ]; then
    # No release.yaml, or no X, Y and Z in it: no version is suggested, because
    # the major is chosen by hand and there is nothing here to read it from.
    kv suggested "(none) - no version can be suggested: ${top##*/}'s release.yaml has no release_schema with X, Y and Z"
    release_notes_hint "$top" "$(release_notes_major_of "$last" "$prefix")" | sed 's/^/  /'
  elif suggested="$(release_notes_next "$last" "$prefix" "$x" "$prs")"; then
    ver="${suggested%% *}"
    reason="${suggested#* }"
    kv suggested "$prefix$ver ($reason)"
    breaking="$(release_notes_breaking "$prs")"
    [ -z "$breaking" ] || printf 'WARN breaking-no-major: these breaking changes are not features, so they carry no major bump (only release_schema.X changes the major): %s\n' \
      "$(printf '%s\n' "$breaking" | sed 's/^- //' | tr '\n' ';' | sed 's/;$//; s/;/; /g')"
    [ -z "$vfiles" ] || printf '%s\n' "$vfiles" | sed 's/^[^=]*=//' | grep -qxF "$ver" \
      || echo "WARN version-not-bumped: no version file says $ver. Bump them to $ver, or tag the version they hold"
  else
    rc=$?
    kv suggested "(none) - $(release_notes_next_error "$rc" "$last" "$prefix" "$x" "$src")"
  fi
  echo "--- notes draft"
  release_notes_render "$prs"
}
