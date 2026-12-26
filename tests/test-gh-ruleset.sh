#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: tests/test-gh-ruleset.sh
# Description: tools/gh_ruleset.sh builds the right ruleset JSON, sends it to
#              the right endpoint, and refuses a config it cannot trust.
# -----------------------------------------------------------------------------
# This script edits the protection of a repo, so what it sends matters as much
# as whether it ran. Every check below is one of three things:
#
#   * the JSON is right          - parsed back and compared field by field,
#                                  including a regex carrying backslashes and
#                                  quotes, which is where hand-built JSON
#                                  breaks
#   * the endpoint is right      - POST to create, PUT to the existing id to
#                                  update, DELETE to remove, and NOTHING sent
#                                  under --dry-run
#   * a bad config is refused    - a typo, an unknown rule key, a ruleset that
#                                  would do nothing. Never applied as a partial
#                                  ruleset, because a branch that only looks
#                                  protected is the failure this prevents
#
# gh is a fake on PATH that records "method<TAB>endpoint<TAB>body" and replays
# a canned ruleset list, so nothing here reaches the network or a real repo.
#
# Usage: tests/test-gh-ruleset.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016,SC2034  # check() evals the single-quoted conditions, which read these variables
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/gh-ruleset-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" SETUP_ENV_LOG="$T/setup-env.log"
mkdir -p "$HOME" "$T/bin"

SH="$REPO/tools/gh_ruleset.sh"

pass=0
fail=0
check() {
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else echo "  FAIL $1"; fail=$((fail + 1)); fi
}

# ---- a fake gh --------------------------------------------------------------
# Records every call and replays $GH_RULESETS as the already-jq'd "id<TAB>name"
# lines the real `gh api --jq` would print.
cat > "$T/bin/gh" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
  auth) exit "${GH_AUTH_RC:-0}" ;;
  api)  ;;
  *)    exit 0 ;;
esac
shift
method=GET; endpoint=""; input=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X)        method="$2"; shift ;;
    --input)   input="$2"; shift ;;
    --jq)      shift ;;
    --paginate) ;;
    -*)        ;;
    *)         [ -n "$endpoint" ] || endpoint="$1" ;;
  esac
  shift
done
body=""
[ -n "$input" ] && [ -f "$input" ] && body="$(tr -d '\n' < "$input")"
printf '%s\t%s\t%s\n' "$method" "$endpoint" "$body" >> "$GH_LOG"
case "$method:$endpoint" in
  GET:*rulesets*) [ -n "${GH_RULESETS:-}" ] && [ -f "$GH_RULESETS" ] && cat "$GH_RULESETS" ;;
esac
# A refused write with a working read is what a push ruleset on a user-owned
# repo actually looks like, so the two statuses are separate.
[ "$method" = GET ] || exit "${GH_WRITE_RC:-0}"
exit "${GH_API_RC:-0}"
FAKE
chmod +x "$T/bin/gh"
PATH="$T/bin:$PATH"; export PATH

export GH_LOG="$T/gh.log"
: > "$GH_LOG"
: > "$T/none.tsv"
export GH_RULESETS="$T/none.tsv"

# run ARGS… -> run the script against a fixed slug, logging gh calls afresh
run() { : > "$GH_LOG"; "$SH" --repo owner/name -y "$@" >"$T/out" 2>"$T/err"; }
logged() { awk -F'\t' -v m="$1" -v e="$2" '$1 == m && index($2, e) == 1 { found = 1 } END { exit !found }' "$GH_LOG"; }
body_of() { awk -F'\t' -v m="$1" '$1 == m { print $3; exit }' "$GH_LOG"; }

# conf TEXT -> a fresh config file holding TEXT
n=0
conf() {
  n=$((n + 1))
  local f="$T/conf-$n.yaml"
  printf '%s\n' "$1" > "$f"
  printf '%s' "$f"
}

# jqp KEYPATH JSON -> read one value out of a payload with python, so the JSON
# is checked by a real parser and not by grep
jqp() { printf '%s' "$2" | python3 -c 'import json,sys
d = json.load(sys.stdin)
for k in sys.argv[1].split("."):
    d = d[int(k)] if k.isdigit() else d[k]
print(d if not isinstance(d, bool) else str(d).lower())' "$1"; }

echo "--show needs no repo, no remote and no gh"
check "--show prints valid JSON"       '"$SH" --show default_branch | python3 -c "import json,sys; json.load(sys.stdin)"'
check "--show contacts nobody"         ': > "$GH_LOG"; "$SH" --show default_branch >/dev/null 2>&1; [ ! -s "$GH_LOG" ]'
SHOWN="$("$SH" --show default_branch)"
check "the name is the config section" '[ "$(jqp name "$SHOWN")" = default_branch ]'
check "the target is a branch"         '[ "$(jqp target "$SHOWN")" = branch ]'
check "the default branch is the condition" \
      '[ "$(jqp conditions.ref_name.include.0 "$SHOWN")" = "~DEFAULT_BRANCH" ]'
check "bypass_actors ships empty"      '[ "$(printf "%s" "$SHOWN" | python3 -c "import json,sys; print(len(json.load(sys.stdin)[\"bypass_actors\"]))")" = 0 ]'

# A required status check matches a CHECK RUN, named after a JOB, not the
# workflow. "ci" is satisfiable by nothing. The payload is the policy: a test
# of the dotted yaml keys would stay green if --show dropped the checks.
expected_checks() {
  python3 - "$REPO/.github/workflows/ci.yml" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
names = re.findall(r'^    name: (.+)$', src, re.M)
m = re.search(r'^        os: \[(.+)\]$', src, re.M)
oses = [o.strip() for o in m.group(1).split(',')] if m else []
out = []
for n in names:
    if '${{ matrix.os }}' in n:
        out += [n.replace('${{ matrix.os }}', o) for o in oses]
    else:
        out.append(n)
print('\n'.join(sorted(out)))
PY
}
payload_checks() {
  printf '%s' "$1" | python3 -c 'import json,sys
d = json.load(sys.stdin)
out = []
for rule in d["rules"]:
    if rule.get("type") == "required_status_checks":
        out += [c["context"] for c in rule["parameters"]["required_status_checks"]]
print("\n".join(sorted(out)))'
}
# Each ruleset names a subset of the jobs: default_branch needs fewer than
# required_ci. A name that is no job can never be satisfied.
for r in default_branch required_ci; do
  unknown="$(LC_ALL=C comm -23 <(payload_checks "$("$SH" --show "$r")" | LC_ALL=C sort) \
                              <(expected_checks | LC_ALL=C sort))"
  check "$r requires some checks"                 '[ -n "$(payload_checks "$("$SH" --show $r)")" ]'
  check "every $r status check is a real ci.yml job" '[ -z "$unknown" ]'
done
# The other direction. A job nothing requires can fail and still merge, so a job
# added to ci.yml without a line in required_ci would quietly stop gating.
not_required="$(LC_ALL=C comm -13 <(payload_checks "$("$SH" --show required_ci)" | LC_ALL=C sort) \
                                  <(expected_checks | LC_ALL=C sort))"
check "every ci.yml job is a required_ci status check" '[ -z "$not_required" ]'

# A required check that never reports blocks every merge. A job reports on a
# pull request only when the workflow runs on pull_request and the job has no
# "if:" of its own, so any job-level "if" here counts as "may not run".
echo "every required check runs on pull requests, on Linux"
pr_jobs() {
  python3 - "$REPO/.github/workflows/ci.yml" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
if not re.search(r'^  pull_request:', src.split('\njobs:\n')[0], re.M):
    sys.exit(0)
out = []
for job in re.split(r'^(?=  [A-Za-z0-9_-]+:\n)', src.split('\njobs:\n')[1], flags=re.M):
    name = re.search(r'^    name: (.+)$', job, re.M)
    if not name or re.search(r'^    if:', job, re.M):
        continue
    oses = re.search(r'^        os: \[(.+)\]$', job, re.M)
    if '${{ matrix.os }}' in name.group(1):
        out += [name.group(1).replace('${{ matrix.os }}', o.strip()) for o in (oses.group(1).split(',') if oses else [])]
    else:
        out.append(name.group(1))
print('\n'.join(sorted(out)))
PY
}
for r in default_branch required_ci; do
  off_pr="$(LC_ALL=C comm -23 <(payload_checks "$("$SH" --show "$r")" | LC_ALL=C sort) <(pr_jobs | LC_ALL=C sort))"
  check "every $r status check runs on pull requests" '[ -z "$off_pr" ]'
  check "$r requires no macOS check" '! payload_checks "$("$SH" --show $r)" | grep -i macos >/dev/null'
done
check "no ci.yml job runs on macOS" '! grep -v "^[[:space:]]*#" "$REPO/.github/workflows/ci.yml" | grep -E "macos-(latest|[0-9])" >/dev/null'

# CI has no macOS, so a test that only CI runs is never run on macOS at all.
listed="$(sed -n 's/^    - \(tests\/[^ ]*\.sh\).*/\1/p' "$REPO/release.yaml")"
unlisted=""
for t in $(grep -ohE '\./tests/test-[A-Za-z0-9-]+\.sh' "$REPO/.github/workflows/ci.yml" "$REPO/scripts/check-gu-python.sh" | sed 's|^\./||' | sort -u); do
  case "$t" in tests/test-gu-dev.sh|tests/test-gu-spend.sh) continue ;; esac   # run by check-gu-python.sh
  printf '%s\n' "$listed" | grep -x "$t" >/dev/null || unlisted="$unlisted $t"
done
check "every test CI runs is in release.macos_checks:$unlisted" '[ -z "$unlisted" ]'
check "and so is the Python check" 'grep -qx "    - scripts/check-gu-python.sh" "$REPO/release.yaml"'

echo "who may create a release tag"
TAGS="$("$SH" --conf "$REPO/gh/release_tag_rules.yaml" --show release_tag_creation)"
check "it blocks tag creation on v*" '[ "$(jqp conditions.ref_name.include.0 "$TAGS")" = "refs/tags/v*" ] && [ "$(jqp rules.0.type "$TAGS")" = creation ]'
check "only the admin role bypasses it" '[ "$(jqp bypass_actors.0.actor_id "$TAGS")" = 5 ] && [ "$(jqp bypass_actors.0.actor_type "$TAGS")" = RepositoryRole ]'

echo "the pull_request rule carries every pr_ key"
f="$(conf 'r:
  target: branch
  enforcement: active
  include:
    - ~DEFAULT_BRANCH
  pr_required_approvals: 2
  pr_dismiss_stale_reviews: true
  pr_require_code_owner_review: true
  pr_require_thread_resolution: true
  pr_require_last_push_approval: false')"
P="$("$SH" --conf "$f" --show r)"
check "approvals count"                '[ "$(jqp rules.0.parameters.required_approving_review_count "$P")" = 2 ]'
check "stale reviews are dismissed"    '[ "$(jqp rules.0.parameters.dismiss_stale_reviews_on_push "$P")" = true ]'
check "code owner review"              '[ "$(jqp rules.0.parameters.require_code_owner_review "$P")" = true ]'
check "thread resolution"              '[ "$(jqp rules.0.parameters.required_review_thread_resolution "$P")" = true ]'
check "last push approval stays off"   '[ "$(jqp rules.0.parameters.require_last_push_approval "$P")" = false ]'
check "the rule type is pull_request"  '[ "$(jqp rules.0.type "$P")" = pull_request ]'

echo "JSON escaping, which is where hand-built JSON breaks"
f="$(conf 'r:
  target: branch
  include:
    - refs/heads/**
  commit_message_pattern: '\''^(feat|fix)\(.+\): .+'\''
  branch_name_pattern: '\''a "quoted" \ backslash'\''')"
P="$("$SH" --conf "$f" --show r)"
check "the payload is valid JSON"      'printf "%s" "$P" | python3 -c "import json,sys; json.load(sys.stdin)"'
check "a regex with backslashes survives byte for byte" \
      '[ "$(jqp rules.1.parameters.pattern "$P")" = "^(feat|fix)\(.+\): .+" ]'
check "a quote and a backslash survive" \
      '[ "$(jqp rules.0.parameters.pattern "$P")" = "a \"quoted\" \\ backslash" ]'
check "the operator defaults to regex" '[ "$(jqp rules.1.parameters.operator "$P")" = regex ]'
check "negate defaults to false"       '[ "$(jqp rules.1.parameters.negate "$P")" = false ]'

f="$(conf 'r:
  target: branch
  include:
    - refs/heads/**
  branch_name_pattern: release
  branch_name_pattern_operator: starts_with
  branch_name_pattern_negate: true')"
P="$("$SH" --conf "$f" --show r)"
check "a non-regex operator is passed through" '[ "$(jqp rules.0.parameters.operator "$P")" = starts_with ]'
check "negate can be turned on"        '[ "$(jqp rules.0.parameters.negate "$P")" = true ]'

# Built from a fixture, not from gh/branchset_rules.yaml: the shipped config
# deliberately declares no push ruleset (they are organization-only, and this
# repo is user-owned), but the push target still has to be correct for an org
# fork that uncomments it. Testing the target through a fixture is what keeps
# that code covered without the shipped config having to carry a rule GitHub
# would refuse here.
echo "a push ruleset sends no ref conditions"
f="$(conf 'hygiene:
  target: push
  enforcement: active
  max_file_size_mb: 25
  restricted_file_extensions:
    - .exe
  restricted_file_paths:
    - .github/workflows/**')"
P="$("$SH" --conf "$f" --show hygiene)"
check "no conditions key"              '! printf "%s" "$P" | python3 -c "import json,sys; sys.exit(0 if \"conditions\" in json.load(sys.stdin) else 1)"'
check "the size cap is a number, not a string" \
      'printf "%s" "$P" | python3 -c "import json,sys
rs = {r[\"type\"]: r for r in json.load(sys.stdin)[\"rules\"]}
sys.exit(0 if isinstance(rs[\"max_file_size\"][\"parameters\"][\"max_file_size\"], int) else 1)"'

# Pins the decision above. If someone uncomments repo_hygiene in the shipped
# config while this repo is still user-owned, --enable-all starts failing on
# this repo and this check says why.
echo "the shipped config declares no push ruleset"
check "no section targets push" \
      '! "$SH" --repo owner/name --list 2>/dev/null | awk "/^  [a-z_]+ +push /{found=1} END{exit !found}"'

echo "create, update and delete go to the right endpoint"
run --enable default_branch
check "an absent ruleset is created with POST" 'logged POST "repos/owner/name/rulesets"'
check "the POST body is the payload"   '[ "$(jqp name "$(body_of POST)")" = default_branch ]'

printf '%s\t%s\n' 909 default_branch > "$T/one.tsv"
GH_RULESETS="$T/one.tsv" run --enable default_branch
check "an existing ruleset is updated with PUT" 'logged PUT "repos/owner/name/rulesets/909"'
check "no second ruleset is created"   '! logged POST "repos/owner/name/rulesets"'

GH_RULESETS="$T/one.tsv" run --disable default_branch
check "disable deletes by id"          'logged DELETE "repos/owner/name/rulesets/909"'

run --disable default_branch
check "disabling an absent ruleset sends no DELETE" '! logged DELETE "repos/owner/name/rulesets"'
run --disable default_branch; rc=$?
check "and is not an error"            '[ "$rc" -eq 0 ]'

run --enable-all
posts() { awk -F'\t' '$1 == "POST"' "$GH_LOG" | wc -l | tr -d ' '; }
# --list prints one indented row per ruleset in the config, which is the same
# set --enable-all walks. Counting it here means this check follows the config
# instead of hard-coding how many rulesets it happens to hold today.
nrulesets="$("$SH" --repo owner/name --list 2>/dev/null | awk '/^  [a-z_]+ +(branch|tag|push) / { n++ } END { print n + 0 }')"
check "the config holds rulesets to count" '[ "$nrulesets" -ge 1 ]'
check "--enable-all creates one ruleset per config section" '[ "$(posts)" = "$nrulesets" ]'

echo "--dry-run sends nothing"
run --enable-all --dry-run
check "no POST"                        '! logged POST "repos/owner/name/rulesets"'
check "no PUT"                         '! logged PUT "repos/owner/name/rulesets"'
GH_RULESETS="$T/one.tsv" run --disable default_branch --dry-run
check "no DELETE"                      '! logged DELETE "repos/owner/name/rulesets"'
check "but it prints the payload"      'grep -q "dry-run" "$T/out"'

echo "--repo takes a slug, a URL or a local path"
for r in owner/name https://github.com/owner/name git@github.com:owner/name https://github.com/owner/name.git; do
  : > "$GH_LOG"
  "$SH" --repo "$r" -y --enable default_branch >/dev/null 2>&1
  check "$r resolves to owner/name"    'logged POST "repos/owner/name/rulesets"'
done
git init -q "$T/local" && git -C "$T/local" remote add origin https://github.com/owner/name.git
: > "$GH_LOG"
"$SH" --repo "$T/local" -y --enable default_branch >/dev/null 2>&1
check "a local path resolves via its origin remote" 'logged POST "repos/owner/name/rulesets"'
git init -q "$T/noremote"
check "a repo with no origin is refused" \
      '( "$SH" --repo "$T/noremote" --enable default_branch ) >/dev/null 2>&1; [ $? -ne 0 ]'
check "a path that is not a repo is refused" \
      '( "$SH" --repo "$T" --enable default_branch ) >/dev/null 2>&1; [ $? -ne 0 ]'

echo "GitHub's own refusal is passed through, and the run continues"
GH_WRITE_RC=1 GH_RULESETS="$T/none.tsv" run --enable default_branch release_tags; rc=$?
check "the exit status is 1"            '[ "$rc" -eq 1 ]'
check "both rulesets were still tried"  '[ "$(awk -F"\t" "\$1 == \"POST\"" "$GH_LOG" | wc -l | tr -d " ")" = 2 ]'
check "the summary names what failed"   'grep -q "Failed" "$T/err"'
check "and says a repeat is how to recover" 'grep -q "create-or-update" "$T/err"'

echo "a config it cannot trust is refused, and nothing is sent"
bad_conf() {
  : > "$GH_LOG"
  ( "$SH" --repo owner/name -y --conf "$1" --enable r ) >/dev/null 2>&1
  local rc=$?
  [ "$rc" -ne 0 ] && ! logged POST "repos/owner/name/rulesets"
}
check "an unknown rule key"            'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  delteion: true")"'
check "a non-boolean rule"             'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  deletion: yes")"'
check "a bad target"                   'bad_conf "$(conf "r:
  target: brunch
  include:
    - ~DEFAULT_BRANCH
  deletion: true")"'
check "a bad enforcement"              'bad_conf "$(conf "r:
  target: branch
  enforcement: on
  include:
    - ~DEFAULT_BRANCH
  deletion: true")"'
check "a branch ruleset with no include list" \
      'bad_conf "$(conf "r:
  target: branch
  deletion: true")"'
check "a ruleset whose every rule is off" \
      'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  deletion: false")"'
check "a push key on a branch ruleset"  'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  max_file_size_mb: 5")"'
check "a branch key on a push ruleset"  'bad_conf "$(conf "r:
  target: push
  include:
    - ~DEFAULT_BRANCH
  max_file_size_mb: 5")"'
check "a non-numeric approval count"    'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  pr_required_approvals: one")"'
check "strict status checks with no checks to be strict about" \
      'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  deletion: true
  status_checks_strict: true")"'
check "a malformed bypass actor"        'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  deletion: true
  bypass_actors:
    - RepositoryRole")"'
check "a bypass actor with a non-numeric id" \
      'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  deletion: true
  bypass_actors:
    - RepositoryRole:admin:always")"'
check "a bypass actor with a bad mode"  'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  deletion: true
  bypass_actors:
    - RepositoryRole:5:sometimes")"'
check "a line outside the yaml subset"  'bad_conf "$(conf "r: [one]")"'

echo "a well-formed bypass actor is accepted"
f="$(conf 'r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  deletion: true
  bypass_actors:
    - RepositoryRole:5:always
    - Integration:12345:pull_request')"
P="$("$SH" --conf "$f" --show r)"
check "the actor id is a number"       'printf "%s" "$P" | python3 -c "import json,sys; sys.exit(0 if isinstance(json.load(sys.stdin)[\"bypass_actors\"][0][\"actor_id\"], int) else 1)"'
check "the mode is carried through"    '[ "$(jqp bypass_actors.1.bypass_mode "$P")" = pull_request ]'

echo "bad usage is exit 2, and not confused with a failure"
check "an unknown ruleset name"        '( "$SH" --repo owner/name --enable nope ) >/dev/null 2>&1; [ $? -eq 2 ]'
check "--enable with no names"         '( "$SH" --repo owner/name --enable ) >/dev/null 2>&1; [ $? -eq 2 ]'
check "--show of an unknown name"      '( "$SH" --show nope ) >/dev/null 2>&1; [ $? -eq 2 ]'
check "two actions at once"            '( "$SH" --repo owner/name --list --enable-all ) >/dev/null 2>&1; [ $? -eq 2 ]'
check "an unknown option"              '( "$SH" --nope ) >/dev/null 2>&1; [ $? -eq 2 ]'
check "a missing config is exit 1, not 2" \
      '( "$SH" --repo owner/name --conf "$T/nope.yaml" --list ) >/dev/null 2>&1; [ $? -eq 1 ]'

echo "--list says what is on the repo and what is not in the config"
printf '%s\t%s\n' 909 default_branch > "$T/one.tsv"
printf '%s\t%s\n' 777 added-in-the-ui >> "$T/one.tsv"
GH_RULESETS="$T/one.tsv" "$SH" --repo owner/name --list > "$T/list" 2>&1
check "an installed ruleset shows its id" 'grep -q "909" "$T/list"'
check "an uninstalled one shows as no"    'grep -qE "release_tags .* no" "$T/list"'
# Nothing here reconciles a repo down to the file: a ruleset someone added in
# the UI is reported and left alone, never deleted.
check "a ruleset only on the repo is reported, not touched" 'grep -q "added-in-the-ui" "$T/list"'
: > "$GH_LOG"
GH_RULESETS="$T/one.tsv" "$SH" --repo owner/name -y --enable-all >/dev/null 2>&1
check "and --enable-all does not delete it" '! logged DELETE "repos/owner/name/rulesets/777"'

echo "a broken gh login stops the run before anything is sent"
check "gh auth failure is refused"     '( export GH_AUTH_RC=1; "$SH" --repo owner/name --enable default_branch ) >/dev/null 2>&1; [ $? -ne 0 ]'

# A required check that names no app is satisfied by a status of that name from
# anyone with write access. --enable on an existing ruleset REPLACES its check
# list, so a payload without the app removes a pin the live ruleset had.
echo "required status checks name the app they must come from"
# required JSON -> one "context<TAB>integration_id" line per required check
required() {
  printf '%s' "$1" | python3 -c 'import json,sys
for r in json.load(sys.stdin)["rules"]:
    if r["type"] == "required_status_checks":
        for c in r["parameters"]["required_status_checks"]:
            print(c["context"] + "\t" + json.dumps(c.get("integration_id", "none")))'
}
# pinned ID JSON -> 0 when there is at least one required check and every one
# carries integration_id ID, as a number
pinned() {
  required "$2" | awk -F'\t' -v id="$1" '$2 != id { bad = 1 } END { exit (bad || NR == 0) }'
}
GHA=15368   # the GitHub Actions app on github.com, which runs ci.yml

unpinned=""
for r in $(awk -F: '/^[a-z_]+:/ { print $1 }' "$REPO/gh/branchset_rules.yaml"); do
  P="$("$SH" --show "$r")"
  [ -n "$(required "$P")" ] || continue
  pinned "$GHA" "$P" || unpinned="$unpinned $r"
done
check "default_branch takes its checks from GitHub Actions only" 'pinned "$GHA" "$SHOWN"'
check "so does every other shipped ruleset that requires checks" '[ -z "$unpinned" ]'

printf '%s\t%s\n' 909 default_branch > "$T/one.tsv"
GH_RULESETS="$T/one.tsv" run --enable default_branch
check "updating a ruleset sends the app with every check" 'pinned "$GHA" "$(body_of PUT)"'

f="$(conf 'r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  status_checks:
    - build
    - unit tests
  status_checks_integration_id: 42')"
P="$("$SH" --conf "$f" --show r 2>/dev/null)"
check "the configured app id is sent with each check" 'pinned 42 "$P"'

f="$(conf 'r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  status_checks:
    - build
    - unit tests')"
P="$("$SH" --conf "$f" --show r)"
check "without the key only the names are sent" \
      '[ "$(required "$P")" = "$(printf "build\t\"none\"\nunit tests\t\"none\"")" ]'

for v in 0 -1 actions 1.5; do
  check "an app id of $v is refused" 'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  status_checks:
    - build
  status_checks_integration_id: $v")"'
done
check "an app id with no checks to tie to it is refused" \
      'bad_conf "$(conf "r:
  target: branch
  include:
    - ~DEFAULT_BRANCH
  deletion: true
  status_checks_integration_id: 42")"'
check "the help text explains the key" \
      '[[ "$("$SH" --help)" == *status_checks_integration_id* ]]'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
