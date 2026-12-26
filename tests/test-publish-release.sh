#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-publish-release.sh
# Description: scripts/publish-release.sh, which release.yml runs on a tag,
#              against a fake GitHub and a local origin.
# -----------------------------------------------------------------------------
# No tag is pushed anywhere real. The origin is a local bare repository holding
# this checkout, a CHANGELOG section and the tag of its own version; gh is
# tests/fixtures/fake-gh-publish. The properties below are:
#
#   * check refuses a tag that does not match the version files or the
#     changelog, is not on the default branch, or has no green CI; it waits for
#     a run that has not finished
#   * release makes one release with four assets, a draft until they are all
#     there, and never replaces an asset of a published one
#   * formula opens one pull request in the tap, never writes to its main, and
#     hands TAP_TOKEN to the calls on the tap only
#   * both finish after any single call of gh fails, before or after it took
#     effect, and leave what an undisturbed run leaves
#   * release.yml gives contents: write to the release job only and TAP_TOKEN to
#     the formula step only
#
# The fixture is built from the working tree. Usage: tests/test-publish-release.sh
# Needs: git, jq. Exit: 0 all checks passed, 1 a check failed.
# State: a temp directory, removed on exit. The repo is only read.
# Bash 3.2 (macOS /bin/bash) safe.
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016,SC2034  # check() evals the single-quoted conditions, which read these variables
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/publish-release-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
command -v jq >/dev/null 2>&1 || { echo "jq is needed for this test" >&2; exit 1; }

unset RELEASE_CONF RELEASE_BRANCH TAP_TOKEN GH_TOKEN FAKE_FAIL_AT FAKE_FAIL_MODE
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
export RELEASE_REPO="fixture-owner/fixture-repo"
mkdir -p "$HOME" "$T/bin"
git config --global user.name  "release tests"
git config --global user.email "tests@release.invalid"   # env-scan:ignore - .invalid is reserved and unroutable
git config --global init.defaultBranch main
git config --global advice.detachedHead false
cp "$REPO/tests/fixtures/fake-gh-publish" "$T/bin/gh"
chmod +x "$T/bin/gh"
export FAKE_GH="$T/gh" PATH="$T/bin:$PATH"

pass=0
fail=0
out=""
rc=0
check() { # NAME CONDITION
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else
    echo "  FAIL $1"; fail=$((fail + 1))
    [ -z "$out" ] || { echo "       rc=$rc, last lines:"; printf '%s\n' "$out" | tail -12 | sed 's/^/       | /'; }
  fi
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

# --- the fixture repository ---------------------------------------------------
VERSION="$(tr -d '[:space:]' < "$REPO/plugins/gu/VERSION")"
TAG="v$VERSION"
ASSET="gu-$VERSION.tar.gz"
ORIGIN="$T/origin.git"
WORK="$T/work"
git init -q --bare "$ORIGIN"
mkdir -p "$WORK"
( cd "$REPO" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf - ) | tar -xf - -C "$WORK" \
  || { echo "could not copy the checkout" >&2; exit 1; }
printf '# Changelog\n\n## %s\n\n### Features\n- the first release\n\n## v0.0.0\n- an older section\n' "$TAG" > "$WORK/CHANGELOG.md"
# The maintainers list is dropped here and put back by the checks about it.
sed -e 's#^  tap: .*#  tap: fixture-owner/homebrew-tap#' -e '/^  maintainers:/,/^$/d' \
    -e 's#^  ci_reuse_pr_run: .*#  ci_reuse_pr_run: true#' "$WORK/release.yaml" > "$T/release.yaml" \
  && cp "$T/release.yaml" "$WORK/release.yaml"
# The repository ships one plugin now, so release.yaml has no version_json_extra list. The
# fixture adds a second plugin's JSON and the list, to keep covering the key.
SECOND="plugins/second/.claude-plugin/plugin.json"
mkdir -p "$WORK/${SECOND%/*}"
printf '{\n  "name": "second",\n  "version": "%s",\n  "description": "a second plugin"\n}\n' "$VERSION" > "$WORK/$SECOND"
printf '  version_json_extra:\n    - %s\n' "$SECOND" >> "$WORK/release.yaml"
(
  cd "$WORK" || exit 1
  git init -q . && git add -A && git commit -q -m "the fixture" \
    && git remote add origin "$ORIGIN" && git push -q origin main \
    && git tag -a "$TAG" -m "$TAG" && git push -q origin "$TAG" \
    && git fetch -q origin
) || { echo "could not build the fixture" >&2; exit 1; }
SHA="$(git -C "$WORK" rev-parse HEAD)"

# run_json STATUS CONCLUSION [EVENT [BRANCH]] -> one run of CI
run_json() {
  printf '{"workflowName":"ci","headSha":"%s","headBranch":"%s","event":"%s","status":"%s","conclusion":"%s","url":"https://example.invalid/run/7","databaseId":7}' \
    "$SHA" "${4:-main}" "${3:-push}" "$1" "$2"
}
# reset_gh: an empty GitHub with green CI and a tap holding a README only.
reset_gh() {
  rm -rf "$FAKE_GH"; mkdir -p "$FAKE_GH/releases" "$FAKE_GH/tap/main"
  : > "$FAKE_GH/calls"
  echo main-1 > "$FAKE_GH/tap/main/head"
  echo '[]' > "$FAKE_GH/prs.json"
  printf '[%s]' "$(run_json completed success)" > "$FAKE_GH/runs.json"
}
# pub COMMAND [ARGS] -> run the script in the fixture, as a job of the workflow
pub() {
  local cmd="$1"; shift
  rm -f "$FAKE_GH/n"
  out="$(cd "$WORK" && GH_TOKEN=job-token TAP_TOKEN="${TAP_TOKEN_NOW-tap-token}" \
          ./scripts/publish-release.sh "$cmd" "$TAG" "$@" 2>&1)"; rc=$?
}
calls() { wc -l < "$FAKE_GH/calls" | tr -d ' '; }
called() { grep -e "$1" "$FAKE_GH/calls" >/dev/null; }
count() { grep -c -e "$1" "$FAKE_GH/calls" | tr -d ' '; }
forget() { : > "$FAKE_GH/calls"; }
rel_dir() { printf '%s' "$FAKE_GH/releases/1"; }
assets() { ls "$(rel_dir)/assets" 2>/dev/null | LC_ALL=C sort | tr '\n' ' '; }
meta() { jq -r ".$1" "$(rel_dir)/meta.json"; }
sha_of() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 < "$1"; else sha256sum < "$1"; fi | awk '{print $1}'; }
# snapshot: everything on the fake GitHub a user could see
snapshot() {
  local d
  for d in "$FAKE_GH/releases/"*; do
    [ -d "$d" ] || continue
    jq -c '{tag_name, draft, prerelease, notes}' "$d/meta.json"
    ( cd "$d/assets" && for f in *; do [ -f "$f" ] && echo "$f $(cksum < "$f")"; done )
  done
  for d in "$FAKE_GH/tap/"*; do
    echo "branch ${d##*/}"
    [ ! -f "$d/gu.rb" ] || cksum < "$d/gu.rb"
  done
  jq -c '[.[] | {head, base, state}]' "$FAKE_GH/prs.json"
}

# --- check ---------------------------------------------------------------------
echo "== check =="
reset_gh
pub check
check "a good tag with green CI passes" '[ "$rc" -eq 0 ] && has "$out" "ci is green"'
check "and it writes nothing" '! called "release " && ! called "pr " && ! called "-X "'
out="$(cd "$WORK" && ./scripts/publish-release.sh check v1.2 2>&1)"; rc=$?
check "v1.2 is not a release tag" '[ "$rc" -eq 1 ] && has "$out" "not a release tag"'
out="$(cd "$WORK" && ./scripts/publish-release.sh nonsense "$TAG" 2>&1)"; rc=$?
check "an unknown command is bad usage" '[ "$rc" -eq 2 ]'
out="$(cd "$WORK" && ./scripts/publish-release.sh check v99.0.0 2>&1)"; rc=$?
check "a tag origin does not have is refused" '[ "$rc" -eq 1 ] && has "$out" "origin has no tag v99.0.0"'

# break_and_check NAME COMMAND-IN-THE-CLONE MESSAGE: tag a changed commit, check
# it, and put the fixture back.
break_and_check() {
  ( cd "$WORK" && eval "$2" && git commit -q -am broken && git push -q origin main \
    && git tag -f -a "$TAG" -m "$TAG" >/dev/null && git push -q -f origin "$TAG" && git fetch -q origin )
  reset_gh; pub check
  want="$3"
  check "$1" '[ "$rc" -eq 1 ] && has "$out" "$want" && ! called "run list"'
  restore
}
restore() {
  ( cd "$WORK" && git reset -q --hard "$SHA" && git push -q -f origin main \
    && git tag -f -a "$TAG" "$SHA" -m "$TAG" >/dev/null && git push -q -f origin "$TAG" && git fetch -q origin )
}
break_and_check "a VERSION that differs is refused" \
  'echo 9.9.9 > plugins/gu/VERSION' "does not match plugins/gu/VERSION"
break_and_check "a plugin.json that differs is refused" \
  "sed 's/\"version\": \"$VERSION\"/\"version\": \"9.9.9\"/' plugins/gu/.claude-plugin/plugin.json > p && cat p > plugins/gu/.claude-plugin/plugin.json && rm p" \
  "does not match plugins/gu/.claude-plugin/plugin.json"
# Each file in release.version_json_extra is checked as well. The fixture adds the list
# itself (see the top of the fixture), because the shipped release.yaml has none.
EXTRA_JSON="$(cd "$WORK" && RELEASE_CONF="$WORK/release.yaml" bash -c \
  'source lib/common.bash && source lib/release-conf.bash && release_conf_version_json_extra')"
check "release.yaml lists at least one version_json_extra file" '[ -n "$EXTRA_JSON" ]'
check "and check named it when it passed" \
  'reset_gh; pub check; [ "$rc" -eq 0 ] && has "$out" "$(printf "%s\n" "$EXTRA_JSON" | head -1)"'
EXTRA_ONE="$(printf '%s\n' "$EXTRA_JSON" | head -1)"
break_and_check "a version_json_extra file that differs is refused" \
  "sed 's/\"version\": \"$VERSION\"/\"version\": \"9.9.9\"/' '$EXTRA_ONE' > p && cat p > '$EXTRA_ONE' && rm p" \
  "does not match $EXTRA_ONE, whose version is 9.9.9"
break_and_check "a version_json_extra file missing from the tag is refused" \
  "git rm -q '$EXTRA_ONE'" \
  "there is no $EXTRA_ONE in $TAG"
break_and_check "a version_json_extra entry with .. is refused" \
  "awk -v item='    - $EXTRA_ONE' '{ print } \$0 == item { print \"    - ../outside.json\" }' release.yaml > r && cat r > release.yaml && rm r" \
  "release.version_json_extra: \"../outside.json\" is not allowed"
break_and_check "a changelog without the section is refused" \
  "printf '# Changelog\n' > CHANGELOG.md" "has no \"## $TAG\" section"
break_and_check "an empty changelog section is refused" \
  "printf '# Changelog\n\n## $TAG\n\n## v0.0.0\n- old\n' > CHANGELOG.md" "has no \"## $TAG\" section"

( cd "$WORK" && git checkout -q -b side && git commit -q --allow-empty -m "not on main" \
  && git tag -f -a "$TAG" -m "$TAG" >/dev/null && git push -q -f origin "$TAG" )
reset_gh; pub check
check "a tag that is not on main is refused" '[ "$rc" -eq 1 ] && has "$out" "is not on main"'
( cd "$WORK" && git checkout -q main && git branch -q -D side )
reset_gh; pub check
check "a tag moved since the run started is refused" '[ "$rc" -eq 1 ] && has "$out" "is checked out"'
restore

reset_gh; printf '[%s]' "$(run_json completed failure)" > "$FAKE_GH/runs.json"
pub check --wait-ci=60
check "a red run is refused at once, with the way to re-run it" \
  '[ "$rc" -eq 1 ] && has "$out" "concluded failure" && has "$out" "gh run rerun 7" && [ "$(count "run list")" -eq 1 ]'
reset_gh; printf '[%s,%s]' "$(run_json completed cancelled)" "$(run_json completed success)" > "$FAKE_GH/runs.json"
pub check
check "a green run answers whatever ran after it" '[ "$rc" -eq 0 ]'
reset_gh; printf '[%s]' "$(run_json completed success pull_request)" > "$FAKE_GH/runs.json"
pub check --wait-ci=0
check "a pull request's run does not count" '[ "$rc" -eq 1 ] && has "$out" "no green"'
reset_gh; printf '[%s]' "$(run_json completed success push other)" > "$FAKE_GH/runs.json"
pub check --wait-ci=0
check "a run of another branch does not count" '[ "$rc" -eq 1 ] && has "$out" "no green"'
reset_gh
printf '[%s]' "$(run_json in_progress "")" > "$FAKE_GH/runs.json"
printf '[%s]' "$(run_json completed success)" > "$FAKE_GH/runs.next.json"
( cd "$WORK" && sed 's/^  ci_poll_seconds: .*/  ci_poll_seconds: 1/' release.yaml > "$T/fast.yaml" )
export RELEASE_CONF="$T/fast.yaml"
pub check --wait-ci=30
check "a run still going is waited for" '[ "$rc" -eq 0 ] && has "$out" "waiting for ci" && [ "$(count "run list")" -eq 2 ]'
reset_gh; echo '[]' > "$FAKE_GH/runs.json"
printf '[%s]' "$(run_json completed success)" > "$FAKE_GH/runs.next.json"
pub check --wait-ci=30
check "a run not listed yet is waited for" '[ "$rc" -eq 0 ]'
reset_gh; echo '[]' > "$FAKE_GH/runs.json"
pub check --wait-ci=2
check "but not beyond the budget" '[ "$rc" -eq 1 ] && has "$out" "after 2s"'
unset RELEASE_CONF

echo "== who pushed the tag =="
reset_gh; printf '[%s]' "$(run_json completed success)" > "$FAKE_GH/runs.json"
{ cat "$WORK/release.yaml"; printf '  maintainers:\n    - release-maintainer\n'; } > "$T/maint.yaml"
export RELEASE_CONF="$T/maint.yaml"
RELEASE_ACTOR=release-maintainer pub check --wait-ci=0
check "a maintainer's tag is published" '[ "$rc" -eq 0 ] && has "$out" "is a release maintainer"'
RELEASE_ACTOR=someone-else pub check --wait-ci=0
check "another person's tag is refused" '[ "$rc" -eq 1 ] && has "$out" "not in release.maintainers"'
RELEASE_ACTOR="" pub check --wait-ci=0
check "an unknown actor is refused" '[ "$rc" -eq 1 ] && has "$out" "not in release.maintainers"'
unset RELEASE_CONF

# A merge commit whose tree matches the release pull request head may take
# that pull request's green run when release.ci_reuse_pr_run is true.
echo "== merge commit reuses the pull request run =="
restore
( cd "$WORK" && git branch -D release/v0.1.0 >/dev/null 2>&1 || true
  git checkout -q -b release/v0.1.0 \
  && printf 'reuse\n' > REUSE && git add REUSE && git commit -q -m "Release $TAG" \
  && git checkout -q main \
  && git merge -q --no-ff release/v0.1.0 -m "Merge pull request #1" \
  && git push -q origin main release/v0.1.0 \
  && git tag -f -a "$TAG" -m "$TAG" && git push -q -f origin "$TAG" && git fetch -q origin )
MERGE_SHA="$(git -C "$WORK" rev-parse HEAD)"
PR_SHA="$(git -C "$WORK" rev-parse release/v0.1.0)"
reset_gh
printf '[{"workflowName":"ci","headSha":"%s","headBranch":"release/v0.1.0","event":"pull_request","status":"completed","conclusion":"success","url":"https://example.invalid/run/pr","databaseId":11}]' "$PR_SHA" > "$FAKE_GH/runs.json"
SHA="$MERGE_SHA"
pub check --wait-ci=0
check "identical trees: the pull request run is enough" \
  '[ "$rc" -eq 0 ] && has "$out" "ci is green" && has "$out" "example.invalid/run/pr"'

( cd "$WORK" && sed 's/^  ci_reuse_pr_run: .*/  ci_reuse_pr_run: false/' release.yaml > "$T/noreuse.yaml" )
export RELEASE_CONF="$T/noreuse.yaml"
pub check --wait-ci=0
check "the key off still wants the run on main" '[ "$rc" -eq 1 ] && has "$out" "no green"'
unset RELEASE_CONF

printf '[{"workflowName":"ci","headSha":"%s","headBranch":"release/v0.1.0","event":"pull_request","status":"completed","conclusion":"failure","url":"https://example.invalid/run/pr","databaseId":11}]' "$PR_SHA" > "$FAKE_GH/runs.json"
pub check --wait-ci=0
check "a red pull request run does not count" '[ "$rc" -eq 1 ] && has "$out" "no green"'

restore
( cd "$WORK" && git branch -D release/v0.1.0 >/dev/null 2>&1 || true
  git checkout -q -b release/v0.1.0 \
  && printf 'reuse\n' > REUSE && git add REUSE && git commit -q -m "Release $TAG" \
  && git checkout -q main \
  && printf 'moved\n' > MAIN_MOVED && git add MAIN_MOVED && git commit -q -m "main moved" \
  && git merge -q --no-ff release/v0.1.0 -m "Merge pull request #2" \
  && git push -q -f origin main release/v0.1.0 \
  && git tag -f -a "$TAG" -m "$TAG" && git push -q -f origin "$TAG" && git fetch -q origin )
MERGE_SHA="$(git -C "$WORK" rev-parse HEAD)"
PR_SHA="$(git -C "$WORK" rev-parse release/v0.1.0)"
SHA="$MERGE_SHA"
printf '[{"workflowName":"ci","headSha":"%s","headBranch":"release/v0.1.0","event":"pull_request","status":"completed","conclusion":"success","url":"https://example.invalid/run/pr","databaseId":11}]' "$PR_SHA" > "$FAKE_GH/runs.json"
pub check --wait-ci=0
check "a different tree does not take the pull request run" '[ "$rc" -eq 1 ] && has "$out" "no green"'
restore
( cd "$WORK" && git checkout -q main && git branch -D release/v0.1.0 >/dev/null 2>&1 || true
  git push -q origin --delete release/v0.1.0 >/dev/null 2>&1 || true )
SHA="$(git -C "$WORK" rev-parse HEAD)"

# --- release -------------------------------------------------------------------
echo "== release =="
reset_gh
pub release
check "the release is made" '[ "$rc" -eq 0 ] && [ "$(meta draft)" = false ]'
check "with the four assets" '[ "$(assets)" = "VERSION $ASSET $ASSET.sha256 install.sh " ]'
"$WORK/scripts/build-tarball.sh" --ref "$SHA" --out "$T/built" >/dev/null 2>&1
check "the tarball is the one build-tarball.sh makes" 'cmp -s "$T/built/$ASSET" "$(rel_dir)/assets/$ASSET"'
check "the checksum is the tarball's" '[ "$(awk "{print \$1}" "$(rel_dir)/assets/$ASSET.sha256")" = "$(sha_of "$(rel_dir)/assets/$ASSET")" ]'
check "VERSION holds the version" '[ "$(cat "$(rel_dir)/assets/VERSION")" = "$VERSION" ]'
check "install.sh is the tagged one" 'cmp -s "$WORK/install.sh" "$(rel_dir)/assets/install.sh"'
check "the notes are the changelog section" '[ "$(meta notes)" = "$(printf "### Features\n- the first release")" ]'
check "it was a draft until every asset was there" \
  '[ "$(grep -n -e "release edit" "$FAKE_GH/calls" | cut -d: -f1)" -gt "$(grep -n -e "release upload" "$FAKE_GH/calls" | tail -1 | cut -d: -f1)" ] && called "release create .*--draft"'
CLEAN_RELEASE="$(snapshot)"; RELEASE_CALLS="$(calls)"
jq '.draft = true | .notes = "stale"' "$(rel_dir)/meta.json" > "$T/meta" && cp "$T/meta" "$(rel_dir)/meta.json"
printf 'old bytes\n' > "$(rel_dir)/assets/$ASSET"; pub release
check "a draft left by an earlier run is rebuilt, notes and assets" '[ "$rc" -eq 0 ] && [ "$(snapshot)" = "$CLEAN_RELEASE" ]'
forget; pub release
check "a second run changes nothing" '[ "$rc" -eq 0 ] && [ "$(snapshot)" = "$CLEAN_RELEASE" ] && ! called "release create" && ! called "release upload" && ! called "release edit"'

rm "$(rel_dir)/assets/VERSION"; forget; pub release
check "a published release gets what it lacks, and only that" \
  '[ "$rc" -eq 0 ] && [ "$(count "release upload")" -eq 1 ] && [ "$(snapshot)" = "$CLEAN_RELEASE" ]'
printf 'other bytes\n' > "$(rel_dir)/assets/$ASSET"; rm "$(rel_dir)/assets/$ASSET.sha256"; forget; pub release
check "a published tarball is never replaced" '[ "$rc" -eq 0 ] && [ "$(cat "$(rel_dir)/assets/$ASSET")" = "other bytes" ] && has "$out" "published one stays"'
check "and a missing checksum is made from it" '[ "$(awk "{print \$1}" "$(rel_dir)/assets/$ASSET.sha256")" = "$(sha_of "$(rel_dir)/assets/$ASSET")" ]'
printf '%064d  %s\n' 0 "$ASSET" > "$(rel_dir)/assets/$ASSET.sha256"; forget; pub release
check "a checksum that does not match is reported, not overwritten" '[ "$rc" -eq 1 ] && has "$out" "does not match" && ! called "release upload"'
rm "$(rel_dir)/assets/$ASSET"; forget; pub release
check "nor is a tarball uploaded beside a checksum that is not its own" '[ "$rc" -eq 1 ] && ! called "release upload"'

reset_gh; pub release
echo install.sh > "$(rel_dir)/starter"; forget; pub release
check "an upload that never finished is done again" '[ "$rc" -eq 0 ] && [ "$(count "release upload")" -eq 1 ] && called "release upload $TAG .*install.sh"'
mkdir -p "$FAKE_GH/releases/2/assets"; cp "$(rel_dir)/meta.json" "$FAKE_GH/releases/2/meta.json"
forget; pub release
check "two releases for one tag stop the run" '[ "$rc" -eq 1 ] && has "$out" "has 2 releases" && ! called "release upload"'

sed 's/^  draft: false/  draft: true/' "$WORK/release.yaml" > "$T/draft.yaml"
export RELEASE_CONF="$T/draft.yaml"
reset_gh; pub release
check "release.draft leaves it a draft with its assets" '[ "$rc" -eq 0 ] && [ "$(meta draft)" = true ] && [ "$(assets)" = "VERSION $ASSET $ASSET.sha256 install.sh " ]'
forget; pub formula
check "and no formula is offered for a draft" '[ "$rc" -eq 0 ] && ! called "pr create"'
unset RELEASE_CONF

# --- formula --------------------------------------------------------------------
echo "== formula =="
reset_gh; pub release; forget
pub formula
check "a pull request is opened" '[ "$rc" -eq 0 ] && [ "$(jq length "$FAKE_GH/prs.json")" -eq 1 ] && [ "$(jq -r ".[0].head" "$FAKE_GH/prs.json")" = "gu-$VERSION" ]'
"$WORK/scripts/render-formula.sh" --url "https://github.com/$RELEASE_REPO/releases/download/$TAG/$ASSET" \
  --sha256 "$(sha_of "$(rel_dir)/assets/$ASSET")" > "$T/expected.rb"
check "the branch holds the rendered formula" 'cmp -s "$T/expected.rb" "$FAKE_GH/tap/gu-$VERSION/gu.rb"'
check "main is untouched" '[ ! -f "$FAKE_GH/tap/main/gu.rb" ] && [ "$(cat "$FAKE_GH/tap/main/head")" = main-1 ]'
check "no write names main" '! called "branch=main" && ! called "PATCH repos/fixture-owner/homebrew-tap/git/refs/heads/main"'
check "the tap is reached with TAP_TOKEN" '! grep -e "homebrew-tap" "$FAKE_GH/calls" | grep -v "^tap-token" >/dev/null'
check "and this repository without it" '! grep -e "^tap-token" "$FAKE_GH/calls" | grep -v "homebrew-tap" >/dev/null && [ ! -f "$FAKE_GH/leaks" ]'
check "the output never shows a token" '! has "$out" "tap-token" && ! has "$out" "job-token"'
check "the commit is signed as release.yaml says" '[ "$(cat "$FAKE_GH/last-author")" = "github-actions[bot]" ]'
CLEAN_ALL="$(snapshot)"
forget; pub formula
check "a second run changes nothing" '[ "$rc" -eq 0 ] && [ "$(snapshot)" = "$CLEAN_ALL" ] && has "$out" "open already" && ! called "-X "'
echo "  # edited by hand" >> "$FAKE_GH/tap/gu-$VERSION/gu.rb"; forget; pub formula
check "an edit on an open pull request survives" '[ "$rc" -eq 0 ] && ! called "-X " && grep "edited by hand" "$FAKE_GH/tap/gu-$VERSION/gu.rb" >/dev/null'
sed 's/sha256 ".*"/sha256 "stale"/' "$T/expected.rb" > "$FAKE_GH/tap/gu-$VERSION/gu.rb"; forget; pub formula
check "an open pull request with another checksum is corrected" '[ "$rc" -eq 0 ] && cmp -s "$T/expected.rb" "$FAKE_GH/tap/gu-$VERSION/gu.rb" && ! called "pr create"'

jq '.[0].state = "closed"' "$FAKE_GH/prs.json" > "$T/prs" && cp "$T/prs" "$FAKE_GH/prs.json"
echo leftover > "$FAKE_GH/tap/gu-$VERSION/gu.rb"; forget; pub formula
check "without an open pull request the branch starts again from main" \
  '[ "$rc" -eq 0 ] && called "PATCH" && cmp -s "$T/expected.rb" "$FAKE_GH/tap/gu-$VERSION/gu.rb" && called "pr create"'
jq '.[1].isCrossRepository = true' "$FAKE_GH/prs.json" > "$T/prs" && cp "$T/prs" "$FAKE_GH/prs.json"
forget; pub formula
check "a fork's pull request with the same branch name is not ours" '[ "$rc" -eq 0 ] && called "pr create"'

reset_gh; pub release; cp "$T/expected.rb" "$FAKE_GH/tap/main/gu.rb"; forget; pub formula
check "a tap that has the formula is left alone" '[ "$rc" -eq 0 ] && has "$out" "already has" && ! called "-X " && ! called "pr "'
sed "s/gu-$VERSION.tar.gz/gu-99.0.0.tar.gz/" "$T/expected.rb" > "$FAKE_GH/tap/main/gu.rb"; forget; pub formula
check "an old tag never takes the tap back" '[ "$rc" -eq 0 ] && has "$out" "newer" && ! called "-X " && ! called "pr "'
sed "s/gu-$VERSION.tar.gz/gu-0.0.1.tar.gz/" "$T/expected.rb" > "$FAKE_GH/tap/main/gu.rb"; forget; pub formula
check "an older formula in the tap is replaced by pull request" '[ "$rc" -eq 0 ] && cmp -s "$T/expected.rb" "$FAKE_GH/tap/gu-$VERSION/gu.rb" && called "pr create"'

reset_gh; pub release; BEFORE="$(snapshot)"; forget
TAP_TOKEN_NOW="" pub formula
check "without TAP_TOKEN it fails and the release stays" '[ "$rc" -eq 1 ] && has "$out" "TAP_TOKEN is not set" && [ "$(snapshot)" = "$BEFORE" ]'
: > "$FAKE_GH/tap-hidden"; pub formula
check "a token that cannot see the tap says so" '[ "$rc" -eq 1 ] && has "$out" "cannot see fixture-owner/homebrew-tap" && [ "$(snapshot)" = "$BEFORE" ]'
reset_gh; pub formula
check "no release, no formula" '[ "$rc" -eq 1 ] && has "$out" "there is no release"'
sed '/^  tap: /d' "$WORK/release.yaml" > "$T/notap.yaml"
export RELEASE_CONF="$T/notap.yaml"
reset_gh; pub release; forget; pub formula
check "without release.tap there is nothing to do" '[ "$rc" -eq 0 ] && [ "$(calls)" -eq 0 ]'
unset RELEASE_CONF

# --- every single failure -------------------------------------------------------
echo "== a failed call, then a re-run =="
reset_gh; pub release; forget; pub formula; FORMULA_CALLS="$(calls)"
# survive COMMAND CALLS EXPECTED SETUP: fail each call in turn, run again, and
# compare with what an undisturbed run leaves.
survive() {
  local i mode bad=""
  i=1
  while [ "$i" -le "$2" ]; do
    for mode in before after; do
      reset_gh; [ -z "$4" ] || pub "$4"
      export FAKE_FAIL_AT="$i" FAKE_FAIL_MODE="$mode"; pub "$1"
      unset FAKE_FAIL_AT FAKE_FAIL_MODE
      pub "$1"
      { [ "$rc" -eq 0 ] && [ "$(snapshot)" = "$3" ]; } || bad="$bad $i/$mode"
    done
    i=$((i + 1))
  done
  total="$2"
  check "$1 recovers from a failure at any of its $total calls$bad" '[ -z "$bad" ] && [ "$total" -gt 3 ]'
}
survive release "$RELEASE_CALLS" "$CLEAN_RELEASE" ""
survive formula "$FORMULA_CALLS" "$CLEAN_ALL" release

# --- the workflow ---------------------------------------------------------------
echo "== release.yml =="
out=""
WF="$REPO/.github/workflows/release.yml"
# job NAME -> the lines of that job
job() { awk -v j="  $1:" '$0 == j { on = 1; next } on && /^  [^ #]/ { on = 0 } on' "$WF"; }
code() { grep -v '^[[:space:]]*#' "$WF"; }
check "it runs on v* tags only" 'code | grep -x "    tags: \[\"v\*\"\]" >/dev/null && ! code | grep -e "branches:" -e "pull_request" -e "workflow_dispatch" >/dev/null'
check "contents: write once, on the release job" '[ "$(code | grep -c "contents: write")" -eq 1 ] && job release | grep "contents: write" >/dev/null'
check "TAP_TOKEN once, in the formula job" '[ "$(code | grep -c "secrets.TAP_TOKEN")" -eq 1 ] && job formula | grep "secrets.TAP_TOKEN" >/dev/null'
check "the jobs run in order" 'job release | grep "needs: check" >/dev/null && job formula | grep "needs: release" >/dev/null'
check "each job runs its command" 'for j in check release formula; do job $j | grep "publish-release.sh $j " >/dev/null || exit 1; done'
check "the check job is told who pushed the tag" 'job check | grep -F "RELEASE_ACTOR: \${{ github.actor }}" >/dev/null'
check "the tag reaches a script through the environment only" '! code | grep "run:.*\${{" >/dev/null'
check "the workflow create_release.sh leaves the release to exists" \
  '[ -f "$REPO/.github/workflows/$(sed -n "s/^  publish_workflow: *//p" "$REPO/release.yaml")" ]'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
