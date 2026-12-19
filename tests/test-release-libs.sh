#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-release-libs.sh
# Description: the release libraries load together, name nothing that exists
#              only in another repo, and set local paths aside and back safely.
# -----------------------------------------------------------------------------
# lib/release-{backend,git,gh,pr}.bash are sourced by create_release.sh, which
# is imported in the step after this one, and they read variables that script
# sets (NOTES_DIR, DEF, TAG). The tests that run a whole release against a
# fixture therefore arrive with the script. What can be checked now, and what
# this file pins:
#
#   * all six libraries source together under bash, and each defines the
#     entry points the script calls
#   * none of them names a path, command or directory that only exists in the
#     repository they were imported from
#   * release.aside (release.yaml) is read strictly: a path that is empty,
#     absolute, ".", "..", has a ".." component or sits inside .git is refused,
#     because the release moves each listed path into .git and back
#   * the aside round trip: an untracked listed path leaves the worktree (so
#     the clean-tree gate does not see it) and comes back where it was; a
#     tracked path never moves; a path in the way stops the release; nothing
#     moves when there is no list
#
# Usage: tests/test-release-libs.sh
# Exit:  0 all checks passed, 1 a check failed
# Bash 3.2 (macOS /bin/bash) safe: no here-docs, no case inside $( ).
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016,SC2034  # check() evals single-quoted conditions that read these variables
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/release-libs-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"

pass=0
fail=0
check() {
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else echo "  FAIL $1"; fail=$((fail + 1)); fi
}

echo "the libraries load together"
# shellcheck source=lib/common.bash
source "$REPO/lib/common.bash"
loaded=""
for m in release-conf release-tag release-backend release-git release-gh release-pr; do
  # shellcheck disable=SC1090
  if source "$REPO/lib/$m.bash"; then loaded="$loaded $m"; fi
done
check "all six source" '[ "$loaded" = " release-conf release-tag release-backend release-git release-gh release-pr" ]'
for fn in backend_op release_backend_select release_backend_list release_git_gate_worktree \
          release_git_aside_local_paths release_gh_get release_gh_gate_scan release_pr_flow \
          release_pr_restore_aside release_conf_aside release_tag_peel; do
  check "$fn is defined" 'declare -F "$fn" >/dev/null'
done

echo "nothing names another repository's files"
# Each pattern is a path, program or directory that belongs to env, the repo
# these came from. The state directory is .git/gu-release here.
leftovers="$(grep -n -E 'env-release|env-install|\.agents|skills-lock|pin-env-repo|ENV_REPO|ENV_BRANCH|env\.conf|setup-env|SETUP_ENV' \
    "$REPO"/lib/release-*.bash | grep -v 'release-tarball' || true)"
check "no env-only names in the release libraries" '[ -z "$leftovers" ]'
[ -z "$leftovers" ] || printf '       %s\n' "$leftovers"

echo "release.aside is read strictly"
conf() { # conf FILE LINES... : a release.yaml with a release.aside list
  local f="$1"; shift
  { printf 'release:\n  workflow: ci\n'; if [ $# -gt 0 ]; then printf '  aside:\n'; for p in "$@"; do printf '    - %s\n' "$p"; done; fi; } > "$f"
}
conf "$T/none.yaml"
check "no list gives nothing, and succeeds" '[ -z "$(release_conf_aside "$T/none.yaml")" ] && release_conf_aside "$T/none.yaml" >/dev/null'
conf "$T/ok.yaml" .local-tool tools/cache
check "a list reads in file order" '[ "$(release_conf_aside "$T/ok.yaml" | tr "\n" " ")" = ".local-tool tools/cache " ]'
for bad in /etc/passwd .. ../x a/../b . .git .git/hooks a/..; do
  conf "$T/bad.yaml" "$bad"
  check "refused: $bad" '! release_conf_aside "$T/bad.yaml" >/dev/null 2>&1'
done
conf "$T/mixed.yaml" .fine ../nope
check "one bad path refuses the whole list" '! release_conf_aside "$T/mixed.yaml" >/dev/null 2>&1'

echo "the repo is read from origin's URL"
for row in "https://github.com/an-owner/a-repo.git|an-owner/a-repo" "https://github.com/an-owner/a-repo|an-owner/a-repo" \
           "git@github.com:an-owner/a-repo.git|an-owner/a-repo" "ssh://git@github.com/an-owner/a-repo.git|an-owner/a-repo" \
           "ssh://git@github.com:22/an-owner/a-repo|an-owner/a-repo" "https://user@github.com/an-owner/a-repo.git|an-owner/a-repo"; do
  url="${row%%|*}"; want="${row##*|}"
  check "$url" '[ "$(release_conf_repo_slug "$url")" = "$want" ]'
done
check "a local path names no repo"      '[ -z "$(release_conf_repo_slug /tmp/some/origin.git)" ]'
check "a relative path names no repo"   '[ -z "$(release_conf_repo_slug ../origin.git)" ]'
check "an empty URL names no repo"      '[ -z "$(release_conf_repo_slug "")" ]'

echo "the version files and guards are read strictly"
printf 'release:\n  version_file: plugins/x/VERSION\n  version_json: plugins/x/plugin.json\n  guards:\n    - tests/guard-one.sh\n' > "$T/vf.yaml"
check "the version files read as KIND and PATH" \
      '[ "$(release_conf_version_files "$T/vf.yaml" | tr "\t\n" "=|")" = "file=plugins/x/VERSION|json=plugins/x/plugin.json|" ]'
check "the guards read"                 '[ "$(release_conf_guards "$T/vf.yaml")" = tests/guard-one.sh ]'
check "no version files gives nothing"  '[ -z "$(release_conf_version_files "$T/none.yaml")" ]'
check "no guards gives nothing"         '[ -z "$(release_conf_guards "$T/none.yaml")" ]'
for bad in /etc/VERSION ../VERSION a/../VERSION .git/VERSION; do
  printf 'release:\n  version_file: %s\n' "$bad" > "$T/vbad.yaml"
  check "version_file refused: $bad" '! release_conf_version_files "$T/vbad.yaml" >/dev/null 2>&1'
  printf 'release:\n  guards:\n    - %s\n' "$bad" > "$T/gbad.yaml"
  check "a guard refused: $bad" '! release_conf_guards "$T/gbad.yaml" >/dev/null 2>&1'
done

echo "release.version_json_extra is an optional list of more JSON version files"
check "no version_json_extra gives nothing" \
      '[ -z "$(release_conf_version_json_extra "$T/vf.yaml")" ] && [ -z "$(release_conf_version_json_extra "$T/none.yaml")" ]'
printf 'release:\n  version_file: plugins/x/VERSION\n  version_json: plugins/x/plugin.json\n  version_json_extra:\n    - plugins/y/plugin.json\n    - plugins/z/plugin.json   # a trailing comment\n' > "$T/vx.yaml"
check "the extra files read as json_extra, after the others, in order" \
      '[ "$(release_conf_version_files "$T/vx.yaml" | tr "\t\n" "=|")" = "file=plugins/x/VERSION|json=plugins/x/plugin.json|json_extra=plugins/y/plugin.json|json_extra=plugins/z/plugin.json|" ]'
check "and as a list of their own" \
      '[ "$(release_conf_version_json_extra "$T/vx.yaml" | tr "\n" "|")" = "plugins/y/plugin.json|plugins/z/plugin.json|" ]'
printf 'release:\n  version_json_extra:\n    - plugins/y/plugin.json\n' > "$T/vxonly.yaml"
check "the list works without the other two keys" \
      '[ "$(release_conf_version_files "$T/vxonly.yaml" | tr "\t\n" "=|")" = "json_extra=plugins/y/plugin.json|" ]'
printf 'release:\n  version_json_extra: plugins/y/plugin.json\n' > "$T/vxscalar.yaml"
release_conf_version_files "$T/vxscalar.yaml" >/dev/null 2>"$T/vxscalar.err"; rc=$?
check "a single value instead of a list is refused, saying so" \
      '[ "$rc" -ne 0 ] && grep "must be a list" "$T/vxscalar.err" >/dev/null'
for bad in /etc/plugin.json ../plugin.json a/../plugin.json .git/plugin.json ..; do
  printf 'release:\n  version_json_extra:\n    - plugins/y/plugin.json\n    - %s\n' "$bad" > "$T/vxbad.yaml"
  release_conf_version_files "$T/vxbad.yaml" >/dev/null 2>"$T/vxbad.err"; rc=$?
  check "version_json_extra refused: $bad" \
        '[ "$rc" -ne 0 ] && grep "release.version_json_extra: \"$bad\" is not allowed" "$T/vxbad.err" >/dev/null'
done

echo "the aside round trip"
R="$T/repo"; mkdir -p "$R"
git -C "$R" init -q -b main
printf 'tracked\n' > "$R/keep.txt"; mkdir -p "$R/tools"; printf 'tracked\n' > "$R/tools/tracked.txt"
git -C "$R" add -A
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@users.noreply.github.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@users.noreply.github.com \
  git -C "$R" commit -q -m base
printf 'local\n' > "$R/.local-tool"; mkdir -p "$R/tools/cache"; printf 'local\n' > "$R/tools/cache/blob"
conf "$T/aside.yaml" .local-tool tools/cache keep.txt tools/tracked.txt not-there
export RELEASE_CONF="$T/aside.yaml" NOTES_DIR="$R/.git/gu-release"
mkdir -p "$NOTES_DIR"
check "before: the untracked paths make the worktree dirty" '[ -n "$(git -C "$R" status --porcelain)" ]'
( cd "$R" && release_git_aside_local_paths ) >/dev/null 2>&1; rc=$?
check "set aside succeeds" '[ "$rc" -eq 0 ]'
check "the worktree is clean" '[ -z "$(git -C "$R" status --porcelain)" ]'
check "the untracked paths are under .git" '[ -f "$NOTES_DIR/aside/.local-tool" ] && [ -f "$NOTES_DIR/aside/tools/cache/blob" ]'
check "tracked paths never move" '[ -f "$R/keep.txt" ] && [ -f "$R/tools/tracked.txt" ] && [ ! -e "$NOTES_DIR/aside/keep.txt" ]'
( cd "$R" && release_pr_restore_aside ) >/dev/null 2>&1; rc=$?
check "restore succeeds" '[ "$rc" -eq 0 ]'
check "the paths are back where they were" '[ "$(cat "$R/.local-tool")" = local ] && [ "$(cat "$R/tools/cache/blob")" = local ]'
check "the aside directory is gone" '[ ! -e "$NOTES_DIR/aside" ]'
( cd "$R" && release_pr_restore_aside ) >/dev/null 2>&1; rc=$?
check "restore with nothing aside is a no-op" '[ "$rc" -eq 0 ]'

echo "a path in the way stops the release"
mkdir -p "$NOTES_DIR/aside"; printf 'old\n' > "$NOTES_DIR/aside/.local-tool"
( cd "$R" && release_git_aside_local_paths ) >/dev/null 2>&1; rc=$?
check "set aside refuses when the destination exists" '[ "$rc" -ne 0 ]'
check "and the local file stays where it is" '[ "$(cat "$R/.local-tool")" = local ]'
rm -rf "$NOTES_DIR/aside"

echo "restore never overwrites"
mkdir -p "$NOTES_DIR/aside"; printf 'aside copy\n' > "$NOTES_DIR/aside/.local-tool"
( cd "$R" && release_pr_restore_aside ) >/dev/null 2>&1; rc=$?
check "a path already in the worktree is left alone" '[ "$rc" -eq 0 ] && [ "$(cat "$R/.local-tool")" = local ]'
rm -rf "$NOTES_DIR/aside"

echo "no list moves nothing"
conf "$T/empty.yaml"
export RELEASE_CONF="$T/empty.yaml"
( cd "$R" && release_git_aside_local_paths ) >/dev/null 2>&1; rc=$?
check "set aside with no list succeeds and moves nothing" '[ "$rc" -eq 0 ] && [ -f "$R/.local-tool" ] && [ ! -e "$NOTES_DIR/aside" ]'

echo "a bad list stops the release before anything moves"
conf "$T/badlist.yaml" .local-tool ../outside
export RELEASE_CONF="$T/badlist.yaml"
( cd "$R" && release_git_aside_local_paths ) >/dev/null 2>&1; rc=$?
check "set aside dies on a bad list" '[ "$rc" -ne 0 ] && [ -f "$R/.local-tool" ]'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
