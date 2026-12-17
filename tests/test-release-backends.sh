#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-release-backends.sh
# Description: create_release.sh picks its backend as release.yaml says, falls
#              back only when a program cannot run, and releases under each one.
# -----------------------------------------------------------------------------
# A release is performed by git_homebrew, git_local (both git) or gh (GitHub's
# API, no git). This drives create_release.sh against the same fixture as
# tests/test-create-release.sh - a local bare origin and a fake gh - with
# STUB PROGRAMS standing in for the git of each backend, so every row of the
# fallback table in docs/release.md is checked by what actually ran:
#
#   Homebrew git runs                          -> used
#   Homebrew git cannot run                    -> gh offered, default No -> git_local
#   the same with -y                           -> -y does not accept it -> git_local
#   git breaks mid-run                         -> checked again before the merge and the tag
#   a tool that runs but refuses               -> stops, no fallback
#   --backend NAME                             -> only that one
#   nothing can run / no gh program            -> every path tried is listed
#
# plus a whole release under each backend, a release started by one backend and
# finished by another, and what is particular to gh: the changelog is scanned
# before upload, the commit GitHub makes is checked against identities.yaml,
# and nothing touches the local checkout or git.
#
# The stubs are wrappers over the real git that log every call and can be told
# to fail (a file next to each, see mkstub). Runs have no controlling terminal
# (perl setsid), so a question is answered by its default, which is the point of
# "default is No". NOT covered: answering "yes" to the gh offer at a prompt,
# which needs a terminal; --backend gh is the explicit yes and is tested.
#
# UNVERIFIED, and unverifiable here: the identity GitHub assigns to a commit or
# tag made through the real API. The fake gh answers with an identity the test
# chooses, so what is tested is that the check reads it and refuses a wrong one.
#
# Usage: tests/test-release-backends.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016,SC2034  # check() evals the single-quoted conditions, which read these variables
set -uo pipefail

# shellcheck source=fixtures/release-harness.bash
source "$(dirname "${BASH_SOURCE[0]}")/fixtures/release-harness.bash"

command -v perl >/dev/null 2>&1 || { echo "  skip  perl is not installed (needed to run without a terminal)"; exit 0; }

# ---- the stub programs ------------------------------------------------------
# mkstub NAME -> $T/stubs/NAME/git, which logs its arguments to $T/stubs/NAME.calls
# and then runs the real git, unless $T/stubs/NAME.mode says otherwise:
#   broken            `--version` fails like the Xcode stub: exit 69
#   broken_from=N     `--version` fails from its Nth call on (counted in NAME.count)
#   refuse_push       `git push` exits 1, as a server rejecting it would
STUBS="$T/stubs"
mkdir -p "$STUBS"
mkstub() {
  local name="$1"
  mkdir -p "$STUBS/$name"
  : > "$STUBS/$name.calls"; : > "$STUBS/$name.mode"; : > "$STUBS/$name.count"
  cat > "$STUBS/$name/git" <<STUB_EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$STUBS/$name.calls"
mode="\$(cat "$STUBS/$name.mode")"
if [ "\${1:-}" = --version ]; then
  n=\$(( \$(cat "$STUBS/$name.count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$STUBS/$name.count"
  case "\$mode" in
    *broken_from=*) from="\${mode##*broken_from=}"; from="\${from%% *}"; [ "\$n" -lt "\$from" ] || fail=1 ;;
    *broken*) fail=1 ;;
  esac
  if [ "\${fail:-0}" = 1 ]; then
    echo 'Agreeing to the Xcode license requires admin privileges, please run "sudo xcodebuild -license" and then retry this command.' >&2
    exit 69
  fi
fi
case "\$mode" in *refuse_push*) [ "\${1:-}" = push ] && { echo "remote: rejected by a hook" >&2; exit 1; } ;; esac
exec "$REAL_GIT" "\$@"
STUB_EOF
  chmod +x "$STUBS/$name/git"
}
mkstub homebrew
mkstub local
HB="$STUBS/homebrew/git"; LC="$STUBS/local/git"
GH_FAKE="$T/bin/gh"
stub_mode() { printf '%s\n' "$2" > "$STUBS/$1.mode"; : > "$STUBS/$1.count"; }
stub_reset() { for n in homebrew local; do : > "$STUBS/$n.calls"; : > "$STUBS/$n.mode"; : > "$STUBS/$n.count"; done; }
stub_calls() { wc -l < "$STUBS/$1.calls" | tr -d ' '; }

# ---- the release.yaml under test --------------------------------------------
# The fixture's release.yaml minus the shipped block, plus one that points at the
# stubs. $1 is the order, space separated; the paths are the stubs and, for the
# first of each list, a path that is not there.
write_conf() {
  local file="$1" order="$2" n
  {
    cat "$WORK/release.yaml" | awk '/^release:/ { exit } { print }'
    echo "release_backend:"
    echo "  order:"
    for n in $order; do echo "    - $n"; done
    echo "  git_homebrew:"; echo "    - $T/stubs/missing/git"; echo "    - $HB"
    echo "  gh:";           echo "    - $T/stubs/missing/gh";  echo "    - $GH_FAKE"
    echo "  git_local:";    echo "    - $LC"
    echo
    awk '/^release:/ { p = 1 } p { print }' "$WORK/release.yaml"
  } > "$file"
}
fresh || exit 1
write_conf "$T/backends.yaml" "git_homebrew gh git_local"

# relb ARGS... : one run with no controlling terminal, so a prompt takes its
# default, reading $CONF (default: the three-backend order above).
CONF="$T/backends.yaml"
relb() {
  ( cd "$WORK" && perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' env RELEASE_CONF="$CONF" ./create_release.sh "$@" ) 2>&1
}
fresh_b() { fresh || exit 1; stub_reset; CONF="$T/backends.yaml"; : > "$T/gh/api-fail"; : > "$T/gh/api-identity"; }
api_posts() { grep -c -- '-X POST' "$T/gh.calls" | tr -d ' '; }
origin_tag_type() { git --git-dir="$BARE" cat-file -t "refs/tags/$1" 2>/dev/null; }
origin_has_branch() { git --git-dir="$BARE" show-ref --verify --quiet "refs/heads/$1"; }

echo "the config is read strictly, and --list-backends says what each path does"
fresh_b
stub_mode homebrew broken
out="$(relb --list-backends)"; rc=$?
check "it lists the order"                      '[ "$rc" -eq 0 ] && contains "$out" "order: git_homebrew, gh, git_local"'
check "a path that is not there says so"        'contains "$out" "$T/stubs/missing/git: not found"'
check "a program that fails says how"           'contains "$out" "$HB: exit 69: Agreeing to the Xcode license"'
check "a program that runs says so"             'contains "$out" "$LC: runs" && contains "$out" "$GH_FAKE: runs"'
check "and nothing was started"                 '! called "pr " && [ -z "$(local_tags)" ]'

CONF="$T/legacy.yaml"; cp "$WORK/release.yaml" "$CONF"
out="$(relb --list-backends)"; rc=$?
check "with no release_backend block it is git_local from PATH, as before" \
      '[ "$rc" -eq 0 ] && contains "$out" "no release_backend block" && contains "$out" "order: git_local"'
CONF="$T/backends.yaml"

bad_conf() { # NAME "yaml lines for the block" -> runs --list-backends on it
  { awk '/^release:/ { exit } { print }' "$WORK/release.yaml"; printf '%s\n' "release_backend:" "$2"; echo; awk '/^release:/ { p = 1 } p { print }' "$WORK/release.yaml"; } > "$T/bad-$1.yaml"
  CONF="$T/bad-$1.yaml" relb --list-backends
}
out="$(bad_conf name "  order:
    - nonsense
  gh:
    - $GH_FAKE
")"; rc=$?
check "a backend that does not exist is refused"   '[ "$rc" -ne 0 ] && contains "$out" "\"nonsense\", which is not a backend"'
out="$(bad_conf dup "  order:
    - git_local
    - git_local
  git_local:
    - $LC
  gh:
    - $GH_FAKE
")"; rc=$?
check "a backend listed twice is refused"          '[ "$rc" -ne 0 ] && contains "$out" "twice"'
out="$(bad_conf rel "  order:
    - git_local
  git_local:
    - git
  gh:
    - $GH_FAKE
")"; rc=$?
check "a relative path is refused"                 '[ "$rc" -ne 0 ] && contains "$out" "not an absolute path"'
out="$(bad_conf nogh "  order:
    - git_local
  git_local:
    - $LC
")"; rc=$?
check "no gh paths is refused, even with gh not in the order" '[ "$rc" -ne 0 ] && contains "$out" "release_backend.gh has no paths"'
out="$(bad_conf key "  order:
    - git_local
  git_locall:
    - $LC
  git_local:
    - $LC
  gh:
    - $GH_FAKE
")"; rc=$?
check "a misspelt key is refused, not ignored"     '[ "$rc" -ne 0 ] && contains "$out" "git_locall is not a backend"'
out="$(relb --backend nonsense --list-backends)"; rc=$?
check "--backend with a name that does not exist is refused" '[ "$rc" -ne 0 ] && contains "$out" "not a backend"'

echo "row: Homebrew git runs, so it is used"
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
out="$(relb $FAST -n)"; rc=$?
check "the preflight prints the program it chose"  '[ "$rc" -eq 0 ] && contains "$out" "backend: git_homebrew (git: $HB"'
check "the git that ran is that one"               '[ "$(stub_calls homebrew)" -gt 3 ] && [ "$(stub_calls local)" -eq 0 ]'
check "and the gh in use is the first that runs, not the missing one" 'contains "$out" "gh: $GH_FAKE"'

echo "row: Homebrew git cannot run: gh is offered, the default is No, and git_local is used"
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
stub_mode homebrew broken
out="$(relb $(echo "$FAST" | sed 's/-y //') -n)"; rc=$?
check "it runs, with git_local"                    '[ "$rc" -eq 0 ] && contains "$out" "backend: git_local"'
check "gh was offered, listing what it skips"      'contains "$out" "Release with the gh backend and skip those checks?" || contains "$out" "SKIPS"'
check "the offer names the worktree gate, the gate guards and the README check" \
      'contains "$out" "worktree gate" && contains "$out" "gate guards" && contains "$out" "README check"'
check "the default (no terminal) was No: gh did not run the release" '[ "$(api_posts)" -eq 0 ] && ! contains "$out" "backend: gh"'
check "the broken program was tried and reported" 'contains "$out" "$HB: exit 69"'

echo "row: the same with -y: -y does not accept skipped checks"
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
stub_mode homebrew broken
out="$(relb $FAST -n)"; rc=$?
check "it says -y does not accept them"            'contains "$out" "-y does not accept skipped checks"'
check "and goes to git_local"                      '[ "$rc" -eq 0 ] && contains "$out" "backend: git_local" && ! contains "$out" "backend: gh"'

echo "row: git breaks mid-run: checked again before the merge"
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
stub_mode homebrew broken_from=2
out="$(relb $FAST)"; rc=$?
check "the broken tool is reported and the next one takes over" \
      '[ "$rc" -eq 0 ] && contains "$out" "the git_homebrew backend stopped running" && contains "$out" "continuing with the git_local backend instead of git_homebrew"'
check "the pull request was merged by the run that carried on" 'called "pr merge" && [ -n "$(local_tags)" ]'
check "git_local did the git work after the switch" '[ "$(stub_calls local)" -gt 1 ]'

echo "row: git breaks mid-run: checked again before the tag"
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
stub_mode homebrew broken_from=3
out="$(relb $FAST)"; rc=$?
check "the merge was done by the first backend, the tag by the next" \
      '[ "$rc" -eq 0 ] && called "pr merge" && contains "$out" "continuing with the git_local backend instead of git_homebrew" && [ "$(local_tags)" = "v0.1.0 " ]'
check "the tag is the merge commit"               '[ "$(git -C "$WORK" rev-parse "v0.1.0^{commit}")" = "$(git -C "$WORK" rev-parse origin/main)" ]'

echo "row: a tool that runs but refuses never falls back"
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
stub_mode homebrew refuse_push
out="$(relb $FAST)"; rc=$?
check "the push of the release branch is refused and the run stops" '[ "$rc" -ne 0 ] && contains "$out" "could not push release/v0.1.0"'
check "another backend was not tried to get round it" \
      '! contains "$out" "continuing with" && ! contains "$out" "backend: git_local" && [ "$(stub_calls local)" -eq 0 ] && [ "$(api_posts)" -eq 0 ]'
check "nothing was merged or tagged"              '! called "pr merge" && [ -z "$(local_tags)" ] && [ -z "$(remote_tags)" ]'

echo "row: --backend NAME uses only that one"
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
stub_mode homebrew broken
out="$(relb $FAST -n --backend git_homebrew)"; rc=$?
check "git_homebrew broken, asked for by name: it stops" '[ "$rc" -ne 0 ] && contains "$out" "no release backend can run (order: git_homebrew)"'
check "it did not try git_local or gh"             '[ "$(stub_calls local)" -eq 0 ] && ! contains "$out" "backend: git_local" && ! contains "$out" "SKIPS"'
: > "$STUBS/homebrew.calls"
out="$(relb $FAST -n --backend git_local)"; rc=$?
check "--backend git_local uses git_local though git_homebrew comes first" \
      '[ "$rc" -eq 0 ] && contains "$out" "backend: git_local" && [ "$(stub_calls homebrew)" -eq 0 ]'
out="$(relb $FAST -n --backend gh)"; rc=$?
check "--backend gh is the explicit yes: it prints what it skips and goes on" \
      '[ "$rc" -eq 0 ] && contains "$out" "because --backend gh was given" && contains "$out" "worktree gate" && contains "$out" "backend: gh"'

echo "row: nothing can run, or no gh program: every path tried is listed"
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
stub_mode homebrew broken; stub_mode local broken
out="$(relb $FAST -n)"; rc=$?
check "no git runs and gh is declined: it stops" '[ "$rc" -ne 0 ] && contains "$out" "no release backend can run"'
check "every git path tried is listed with its error" \
      'contains "$out" "$T/stubs/missing/git: not found" && contains "$out" "$HB: exit 69" && contains "$out" "$LC: exit 69"'
check "gh is listed as offered and not accepted"   'contains "$out" "gh backend: offered and not accepted"'
check "it names the ways out"                      'contains "$out" "brew install git" && contains "$out" "--backend gh"'
check "and nothing was created"                    '! called "pr create" && [ -z "$(local_tags)" ]'
stub_reset
{ awk '/^release:/ { exit } { print }' "$WORK/release.yaml"; printf '%s\n' "release_backend:" "  order:" "    - git_local" "  git_local:" "    - $LC" "  gh:" "    - $T/stubs/missing/gh" "    - /nonexistent/gh"; echo; awk '/^release:/ { p = 1 } p { print }' "$WORK/release.yaml"; } > "$T/nogh.yaml"
CONF="$T/nogh.yaml"
out="$(relb $FAST -n)"; rc=$?
check "no gh program at all: it stops and lists the paths" \
      '[ "$rc" -ne 0 ] && contains "$out" "no gh program runs" && contains "$out" "$T/stubs/missing/gh: not found" && contains "$out" "/nonexistent/gh: not found"'
CONF="$T/backends.yaml"

echo "a release under each backend: git_homebrew"
for b in git_homebrew git_local; do
  [ "$b" = git_homebrew ] && stubn=homebrew || stubn=local
  fresh_b; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  out="$(relb $FAST --backend "$b")"; rc=$?
  check "$b: -y stops at the push, with the tag local" \
        '[ "$rc" -eq 0 ] && contains "$out" "backend: $b" && [ "$(local_tags)" = "v0.1.0 " ] && [ -z "$(remote_tags)" ]'
  out="$(relb $FAST --backend "$b" --allow-push)"; rc=$?
  check "$b: --allow-push finishes it" \
        '[ "$rc" -eq 0 ] && [ "$(remote_tags)" = "v0.1.0 " ] && called "release create v0.1.0" && [ "$(origin_tag_type v0.1.0)" = tag ]'
  check "$b: the merge commit carries the changelog" 'git -C "$WORK" grep -q "^## v0.1.0$" v0.1.0 -- CHANGELOG.md'
  check "$b: only that backend's git ran" '[ "$(stub_calls $stubn)" -gt 5 ]'
done

echo "a release under the gh backend: no git, no local checkout"
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
stub_mode homebrew broken; stub_mode local broken      # no git runs at all
head_before="$(git -C "$WORK" rev-parse HEAD)"
out="$(relb $FAST --backend gh)"; rc=$?
check "-y stops before the tag is public"        '[ "$rc" -eq 0 ] && contains "$out" "backend: gh" && contains "$out" "It is not public yet" && [ -z "$(remote_tags)" ]'
check "it said what the gh backend skips"        'contains "$out" "the worktree gate does not run" && contains "$out" "gate guards skipped" && contains "$out" "README check skipped"'
check "the secret scan and lint ran on a downloaded copy" 'contains "$out" "env-scan is clean over the downloaded copy"'
check "the changelog was scanned before upload and its commit checked" \
      'contains "$out" "committed CHANGELOG.md on release/v0.1.0 through the API" && contains "$out" "identity allow list"'
check "the release branch is on origin and the pull request was merged" 'origin_has_branch release/v0.1.0 && called "pr merge"'
check "the checkout was not touched"             '[ "$(git -C "$WORK" rev-parse HEAD)" = "$head_before" ] && [ "$(git -C "$WORK" rev-parse --abbrev-ref HEAD)" = main ] && [ -z "$(local_tags)" ]'
check "no git program was run"                   '[ "$(stub_calls homebrew)" -le 1 ] && [ "$(stub_calls local)" -le 1 ]'
check "the tag object is made and recorded, with no ref"  '[ -s "$WORK/.git/gu-release/tag-obj-v0.1.0" ]'
out="$(relb $FAST --backend gh --allow-push)"; rc=$?
check "a re-run publishes it: --allow-push"      '[ "$rc" -eq 0 ] && [ "$(remote_tags)" = "v0.1.0 " ] && called "release create v0.1.0"'
check "the tag on origin is annotated and is the merge commit" \
      '[ "$(origin_tag_type v0.1.0)" = tag ] && [ "$(git --git-dir="$BARE" rev-parse "v0.1.0^{commit}")" = "$(git --git-dir="$BARE" rev-parse main)" ]'
check "and its message is the release notes"     'git --git-dir="$BARE" cat-file -p refs/tags/v0.1.0 | grep "a feature" >/dev/null'
check "the changelog on main has the section"    'git --git-dir="$BARE" show main:CHANGELOG.md | grep -x "## v0.1.0" >/dev/null'
out="$(relb $FAST --backend gh --version v0.1.0)"; rc=$?
check "a second run is a no-op"                  '[ "$rc" -eq 0 ] && contains "$out" "already released"'

echo "one backend finishes another's release"
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
out="$(relb $FAST --backend gh)"; rc=$?
check "gh stops at the push, nothing public"     '[ "$rc" -eq 0 ] && [ -z "$(remote_tags)" ]'
out="$(relb $FAST --backend git_local --allow-push)"; rc=$?
check "git_local picks the merged release up, tags and publishes it" \
      '[ "$rc" -eq 0 ] && contains "$out" "is merged, but nothing is tagged" && [ "$(remote_tags)" = "v0.1.0 " ] && called "release create v0.1.0"'
check "and the checkout is on main at the merge commit" '[ "$(git -C "$WORK" rev-parse --abbrev-ref HEAD)" = main ] && [ "$(git -C "$WORK" rev-parse HEAD)" = "$(git -C "$WORK" rev-parse origin/main)" ]'
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
out="$(relb $FAST --backend git_local)"; rc=$?
check "git_local stops at the push with a local tag" '[ "$rc" -eq 0 ] && [ "$(local_tags)" = "v0.1.0 " ] && [ -z "$(remote_tags)" ]'
out="$(relb $FAST --backend gh --allow-push)"; rc=$?
check "gh finishes it from the same state" '[ "$rc" -eq 0 ] && [ "$(remote_tags)" = "v0.1.0 " ] && called "release create v0.1.0"'

echo "the gh backend: what it checks for itself"
fresh_b; green
printf '2|fix: AKIAIOSFODNN7EXAMPLE was committed|\n' > "$T/gh/prs"   # env-scan:ignore - the planted leak this check is about
out="$(relb $FAST --backend gh)"; rc=$?
check "a secret in the changelog is refused before upload" \
      '[ "$rc" -ne 0 ] && contains "$out" "Nothing was uploaded" && ! origin_has_branch release/v0.1.0 && ! called "pr create"'

fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
printf 'Someone Else <someone@elsewhere.invalid>\n' > "$T/gh/api-identity"   # env-scan:ignore - .invalid is reserved; the planted wrong identity
out="$(relb $FAST --backend gh)"; rc=$?
check "a commit identity that CI would refuse stops the release" \
      '[ "$rc" -ne 0 ] && contains "$out" "identity that CI'"'"'s identity check refuses"'
check "before the pull request, the merge or the tag" '! called "pr create" && ! called "pr merge" && [ -z "$(remote_tags)" ] && ! contains "$out" "someone@elsewhere"'
: > "$T/gh/api-identity"

fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
printf 'unreadable\n' > "$T/gh/api-identity"
out="$(relb $FAST --backend gh)"; rc=$?
check "an identity that cannot be read back is reported, and CI decides" \
      '[ "$rc" -eq 0 ] && contains "$out" "commit identity NOT verified" && called "pr merge"'
: > "$T/gh/api-identity"

fresh_b
printf 'AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE\n' > "$WORK/leak.env.example"   # env-scan:ignore - the planted leak this check is about
push_here "plant a leak"
green
printf '2|feat: a feature|\n' > "$T/gh/prs"
out="$(relb $FAST --backend gh)"; rc=$?
check "the scan gate runs on the downloaded copy and refuses a leak" \
      '[ "$rc" -ne 0 ] && contains "$out" "must not be published" && ! origin_has_branch release/v0.1.0'

fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
printf '%s\n' '#!/usr/bin/env bash' 'if [ -z "$x" ]; then :' > "$WORK/scripts/broken-on-purpose.sh"
chmod +x "$WORK/scripts/broken-on-purpose.sh"
push_here "a file that cannot parse"; green
out="$(relb -y --skip-readme --skip-ci --backend gh)"; rc=$?
if command -v shellcheck >/dev/null 2>&1; then
  check "the lint gate runs on the downloaded copy and refuses it" '[ "$rc" -ne 0 ] && contains "$out" "broken-on-purpose.sh"'
else
  check "with no shellcheck the gh lint gate refuses to run" '[ "$rc" -ne 0 ] && contains "$out" "shellcheck is not installed"'
fi

fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
printf 'POST repos/fixture-owner/fixture-repo/git/refs' > "$T/gh/api-fail"
out="$(relb $FAST --backend gh)"; rc=$?
check "an API call GitHub refuses stops the run, with nothing half-made" \
      '[ "$rc" -ne 0 ] && contains "$out" "could not create release/v0.1.0" && [ -z "$(remote_tags)" ] && ! called "pr create"'
: > "$T/gh/api-fail"

echo "the gh backend and a tarball manifest"
# GitHub's tarball endpoint has no path filter, and the tarball is built after
# the tag is public, so the pair is refused before anything is created.
fresh_b; green
printf '2|feat: a feature|\n' > "$T/gh/prs"
CONF="$T/manifest.yaml"
{ cat "$T/backends.yaml"; printf '  tarball_manifest: packaging/manifest-cli.yaml\n'; } > "$CONF"
out="$(relb $FAST --backend gh)"; rc=$?
check "release.tarball_manifest is refused under --backend gh, with nothing made" \
      '[ "$rc" -ne 0 ] && contains "$out" "can only archive the whole tag" && [ -z "$(remote_tags)" ] && ! origin_has_branch release/v0.1.0'
CONF="$T/backends.yaml"

echo "the gh backend and version files"
# The gh backend commits CHANGELOG.md alone, so a version file it cannot write
# would be tagged at the old version. Each key is refused on its own.
for key_lines in '  version_json: plugins/gu/.claude-plugin/plugin.json' \
                 '  version_json_extra:
    - plugins/gu/.claude-plugin/plugin.json'; do
  fresh_b; green
  printf '2|feat: a feature|\n' > "$T/gh/prs"
  CONF="$T/versions.yaml"
  { cat "$T/backends.yaml"; printf '%s\n' "$key_lines"; } > "$CONF"
  out="$(relb $FAST --backend gh)"; rc=$?
  check "${key_lines%%:*} is refused under --backend gh, with nothing made" \
        '[ "$rc" -ne 0 ] && contains "$out" "the gh backend cannot write them" && contains "$out" "release.version_json_extra" && [ -z "$(remote_tags)" ] && ! origin_has_branch release/v0.1.0'
done
CONF="$T/backends.yaml"

echo "every operation exists in both backends"
ops="$(cat "$REPO/create_release.sh" "$REPO"/lib/release-*.bash | grep -v '^[[:space:]]*#' | grep -o 'backend_op [a-z_]*' | awk '{ print $2 }' | sort -u)"
missing=""
for op in $ops; do
  grep -q "^release_git_${op}()" "$REPO/lib/release-git.bash" || missing="$missing git:$op"
  grep -q "^release_gh_${op}()"  "$REPO/lib/release-gh.bash"  || missing="$missing gh:$op"
done
check "backend_op is used" '[ -n "$ops" ]'
check "no operation is missing from either file" '[ -z "$missing" ]' "$missing"
check "the git backends never call a function the other one has to" \
      '! grep -v "^[[:space:]]*#" "$REPO/lib/release-git.bash" | grep "release_gh_" >/dev/null'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
