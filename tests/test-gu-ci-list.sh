#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: env/tests/test-gu-ci-list.sh
# Description: `gu ci --list` (alias `gu-actions list`): what can be done with
#              GitHub Actions right now. No network.
# -----------------------------------------------------------------------------
# gh is a fake on PATH that serves fixture JSON and runs the command's own --jq
# expression over it with the real jq, so the filters are tested too. Every call
# is logged, which is how "it runs nothing" is checked.
#
# Usage: tests/test-gu-ci-list.sh
# Needs: jq
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export BU="$REPO"
unset GU_FORCE

command -v jq >/dev/null || { echo "jq is required for this test" >&2; exit 1; }

U="$REPO/claude/skills/gu-common/bin/gu"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/gu-ci-list-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$T" ] && [ -d "$T" ] || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

export HOME="$T/h" XDG_CONFIG_HOME="$T/h/.config"
export FIX="$T/fix"
mkdir -p "$HOME" "$T/bin" "$FIX"
export PATH="$T/bin:$PATH"

cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FIX/calls"
cmd="$1 ${2:-}"
[ "$1" = api ] && cmd=api
if [ "${GH_FAIL:-}" = "$cmd" ]; then echo "HTTP 401: Bad credentials" >&2; exit 1; fi
q="" name="" prev=""
for a in "$@"; do
  [ "$prev" = --jq ] && q="$a"
  [ "$prev" = --name ] && name="$a"
  prev="$a"
done
case "$cmd" in
  "repo view")     jq -r "$q" "$FIX/repo.json" ;;
  "workflow list") jq -r "$q" "$FIX/workflows.json" ;;
  "workflow view") cat "$FIX/wf-$3.yml" ;;
  "run list")      jq -r "$q" "$FIX/runs.json" ;;
  api)             jq -r "$q" "$FIX/artifacts.json" ;;
  "run download")  printf '%s' "$name" > "$FIX/downloaded-name" ;;
  *) echo "fake gh: unexpected: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$T/bin/gh"

pass=0
fail=0
check() { # name, 0 to pass, [detail]
  if [ "$2" -eq 0 ]; then
    echo "  ok   $1"
    pass=$((pass + 1))
  else
    echo "  FAIL $1 ${3:-}"
    fail=$((fail + 1))
  fi
}
has() { case "$1" in *"$2"*) echo 0 ;; *) echo 1 ;; esac; }
lacks() { case "$1" in *"$2"*) echo 1 ;; *) echo 0 ;; esac; }
is() { if [ "$1" = "$2" ]; then echo 0; else echo 1; fi; }
gu() { RC=0; OUT=$(bash "$U" "$@" 2>&1 </dev/null) || RC=$?; }

git init -q "$T/clone"
git -C "$T/clone" symbolic-ref HEAD refs/heads/feature/x
cd "$T/clone" || exit 1

# ---------- fixtures ----------
echo '{"defaultBranchRef":{"name":"main"}}' > "$FIX/repo.json"
cat > "$FIX/workflows.json" <<'EOF'
[
 {"id":1,"name":"Deploy","path":".github/workflows/deploy.yml","state":"active"},
 {"id":2,"name":"Release","path":".github/workflows/release.yml","state":"active"},
 {"id":3,"name":"CI","path":".github/workflows/ci.yml","state":"active"},
 {"id":4,"name":"Old","path":".github/workflows/old.yml","state":"disabled_manually"},
 {"id":5,"name":"Dependabot","path":"dynamic/dependabot/updates","state":"active"},
 {"id":6,"name":"Nightly","path":".github/workflows/nightly.yml","state":"active"}
]
EOF
printf 'name: Deploy\non:\n  push:\n    branches: [main]\n  workflow_dispatch:\n    inputs: {}\njobs: {}\n' > "$FIX/wf-1.yml"
printf 'name: Release\non: [push, workflow_dispatch]\njobs: {}\n' > "$FIX/wf-2.yml"
# Mentions it, but not as a trigger.
printf 'name: CI\non:\n  push:\n  # workflow_dispatch:\njobs:\n  a:\n    if: github.event_name == %s\n' "'workflow_dispatch'" > "$FIX/wf-3.yml"
printf '"on":\n- push\n- workflow_dispatch\n' > "$FIX/wf-6.yml"
cat > "$FIX/runs.json" <<'EOF'
[
 {"databaseId":105,"workflowName":"Deploy","status":"in_progress","conclusion":null},
 {"databaseId":104,"workflowName":"CI","status":"completed","conclusion":"failure"},
 {"databaseId":103,"workflowName":"Lint","status":"completed","conclusion":"cancelled"},
 {"databaseId":102,"workflowName":"Docs","status":"completed","conclusion":"success"},
 {"databaseId":101,"workflowName":"CI","status":"completed","conclusion":"failure"},
 {"databaseId":100,"workflowName":"Docs","status":"completed","conclusion":"failure"},
 {"databaseId":99,"workflowName":"Release","status":"queued","conclusion":null}
]
EOF
cat > "$FIX/artifacts.json" <<'EOF'
{"artifacts":[
 {"name":"coverage-report","expired":false,"workflow_run":{"id":104,"head_branch":"feature/x"}},
 {"name":"gone","expired":true,"workflow_run":{"id":90,"head_branch":"main"}},
 {"name":"it's $(touch pwned); x","expired":false,"workflow_run":{"id":88,"head_branch":"main"}}
]}
EOF

echo "1. the table"
: > "$FIX/calls"
gu ci list
check "exit 0" "$RC" "$OUT"
check "header" "$(is "$(printf '%s\n' "$OUT" | head -1)" "action|target|detail|command")" "$OUT"

echo "2. trigger: only active workflows that can be started by hand"
check "a mapping under on:" "$(has "$OUT" "trigger|deploy.yml|manual workflow: Deploy|gh workflow run deploy.yml --ref main")" "$OUT"
check "a list on one line" "$(has "$OUT" "trigger|release.yml|")" "$OUT"
check "a block list under a quoted on" "$(has "$OUT" "trigger|nightly.yml|")" "$OUT"
check "a comment or an if: is not a trigger" "$(lacks "$OUT" "trigger|ci.yml")" "$OUT"
check "a disabled workflow is left out" "$(lacks "$OUT" "old.yml")" "$OUT"
check "a GitHub-managed workflow is left out" "$(lacks "$(cat "$FIX/calls")" "workflow view 5")" "$OUT"

echo "3. runs"
check "failed run: re-run the failed jobs" "$(has "$OUT" "rerun|run 104|CI failed on feature/x|gh run rerun 104 --failed")" "$OUT"
check "failed run: logs" "$(has "$OUT" "logs|run 104|first errors of CI|gu ci --run 104")" "$OUT"
check "cancelled run: re-run it all" "$(has "$OUT" "rerun|run 103|Lint was cancelled on feature/x|gh run rerun 103
")" "$OUT"
check "an older failure of the same workflow is left out" "$(lacks "$OUT" "run 101")" "$OUT"
check "a failure a success replaced is left out" "$(lacks "$OUT" "run 100")" "$OUT"
check "running: cancel" "$(has "$OUT" "cancel|run 105|Deploy in_progress on feature/x|gh run cancel 105")" "$OUT"
check "queued: cancel" "$(has "$OUT" "cancel|run 99|")" "$OUT"
check "asks about the current branch" "$(has "$(cat "$FIX/calls")" "--branch feature/x")"

echo "4. artifacts"
check "download command" "$(has "$OUT" "gh run download 104 --name coverage-report --dir run-104")" "$OUT"
check "expired ones are left out" "$(lacks "$OUT" "download|gone")" "$OUT"
# The name comes from a CI job, so pasting the command must not run any of it.
line=$(printf '%s\n' "$OUT" | grep '^download|it' | cut -d'|' -f4)
( cd "$T" && eval "$line" )
check "a hostile name reaches gh unchanged" "$(is "$(cat "$FIX/downloaded-name" 2>/dev/null)" "it's \$(touch pwned); x")" "$line"
check "and nothing in it ran" "$([ ! -e "$T/pwned" ] && echo 0 || echo 1)"

echo "5. it only reads"
calls=$(cat "$FIX/calls")
check "no workflow was started" "$(lacks "$calls" "workflow run")"
check "no rerun" "$(lacks "$calls" "run rerun")"
check "no cancel" "$(lacks "$calls" "run cancel")"

echo "6. spellings and options"
gu ci list
first="$OUT"
gu ci --list
check "--list is the same as list" "$(is "$OUT" "$first")" "$OUT"
: > "$FIX/calls"
gu ci --list --branch release-2
check "--branch is passed on" "$(has "$(cat "$FIX/calls")" "--branch release-2")" "$OUT"
: > "$FIX/calls"
gu ci --list --repo owner/name
check "--repo is added to every command" "$(has "$OUT" "gh run cancel 105 --repo owner/name")" "$OUT"
check "--repo: its default branch, not the local one" "$(has "$(cat "$FIX/calls")" "--branch main")"
check "--repo: artifacts of that repo" "$(has "$(cat "$FIX/calls")" "repos/owner/name/actions/artifacts")"
gu ci list 42
check "a stray argument is refused" "$(has "$OUT" "unexpected argument 42")" "$OUT"
gu ci --list --run 104
check "--run with list is refused" "$(has "$OUT" "does not go with list")" "$OUT"

echo "7. nothing to do says so"
echo '[]' > "$FIX/workflows.json"
echo '[]' > "$FIX/runs.json"
echo '{"artifacts":[]}' > "$FIX/artifacts.json"
gu ci list
check "exit 0" "$RC" "$OUT"
check "no trigger" "$(has "$OUT" "trigger|-|no workflow declares workflow_dispatch|-")" "$OUT"
check "no rerun" "$(has "$OUT" "rerun|-|no failed or cancelled run on feature/x|-")" "$OUT"
check "nothing running" "$(has "$OUT" "cancel|-|nothing queued or running on feature/x|-")" "$OUT"
check "no artifacts" "$(has "$OUT" "download|-|no unexpired artifacts|-")" "$OUT"

echo "8. a gh failure is a failure, not an empty list"
for call in "repo view" "workflow list" "run list" api; do
  RC=0; OUT=$(GH_FAIL="$call" bash "$U" ci list 2>&1) || RC=$?
  check "$call fails: exit 3, no table" "$([ "$RC" -eq 3 ] && [ "$(lacks "$OUT" "action|target")" = 0 ] && echo 0 || echo 1)" "rc=$RC $OUT"
done

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
