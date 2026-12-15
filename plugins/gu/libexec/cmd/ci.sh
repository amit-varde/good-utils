# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: ci [pr|--list|--run ID|--branch B] [--repo owner/name] - failing CI: first errors from Actions logs, links for other CI, flakiness on the default branch; --list shows what you can do now
# No argument: recent runs of the current branch.
# list      read-only: action|target|detail|command rows for what can be done now.
#             trigger   active workflows whose `on:` has workflow_dispatch
#             rerun     the latest finished run of a workflow on the branch, when it failed
#                       or was cancelled (a failure a newer run replaced is not listed)
#             logs      the first errors of a failed one
#             cancel    runs on the branch that are queued or running
#             download  the newest unexpired artifacts, from any branch
#           It runs nothing: each row carries the command. A failed gh query exits 3 rather
#           than showing a partial list as complete. `list` also works positionally, so a
#           pull request for a branch named `list` has to be given by number.

errors() {  # stdin: log -> the first error-looking lines with a little context, capped
  grep -n -i -E -B2 -A3 'error|fail(ed|ure)?[: ]|assert|exception|panic|fatal' | head -60
}

# A name that came from GitHub is untrusted: quoted, so a pasted command cannot run it.
ci_quote() {  # $1 value -> itself, single-quoted unless it is plainly safe
  case "$1" in
    ""|*[!A-Za-z0-9._/@:+-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
    *) printf '%s' "$1" ;;
  esac
}

ci_dispatchable() {  # stdin: workflow YAML -> 0 when its `on:` includes workflow_dispatch
  awk '
    { sub(/(^|[ \t])#.*$/, "") }
    /^["\047]?on["\047]?[ \t]*:/ { inon = 1; if ($0 ~ /workflow_dispatch/) found = 1; next }
    inon && /^[^ \t-]/ { inon = 0 }
    inon && /^[ \t-]*workflow_dispatch[ \t]*(:|,|$)/ { found = 1 }
    END { exit !found }
  '
}

ci_trigger_rows() {  # $1 default branch, $2 repo flag; stdin: id|path|name
  local id path name yaml file
  while IFS='|' read -r id path name; do
    [ -n "$id" ] || continue
    if ! yaml=$(ghq workflow view "$id" ${REPO_ARGS[@]+"${REPO_ARGS[@]}"} --yaml </dev/null 2>/dev/null); then
      warn "ci: could not read ${path##*/}, so it is not listed"
      continue
    fi
    printf '%s\n' "$yaml" | ci_dispatchable || continue
    file=${path##*/}
    echo "trigger|$file|manual workflow: $name|gh workflow run $(ci_quote "$file") --ref $(ci_quote "$1")$2"
  done
}

ci_run_rows() {  # $1 branch, $2 repo flag; stdin: id|status|conclusion|workflow, newest first
  awk -F'|' -v br="$1" -v rf="$2" '
    $1 == "" { next }
    $2 != "completed" { print "cancel|run " $1 "|" $4 " " $2 " on " br "|gh run cancel " $1 rf; next }
    $4 in latest { next }
    { latest[$4] = 1 }
    $3 == "failure" || $3 == "timed_out" || $3 == "startup_failure" {
      print "rerun|run " $1 "|" $4 " failed on " br "|gh run rerun " $1 " --failed" rf
      print "logs|run " $1 "|first errors of " $4 "|gu ci --run " $1 rf
    }
    $3 == "cancelled" { print "rerun|run " $1 "|" $4 " was cancelled on " br "|gh run rerun " $1 rf }
  '
}

ci_artifact_rows() {  # $1 repo flag; stdin: name|run id|branch
  local name run from
  while IFS='|' read -r name run from; do
    [ -n "$name" ] || continue
    echo "download|$name|from run $run on $from|gh run download $run --name $(ci_quote "$name") --dir run-$run$1"
  done
}

ci_section() {  # $1 rows, $2 kind, $3 what to say when there are none ("" = nothing)
  local hit
  hit=$(printf '%s\n' "$1" | grep "^$2|")
  if [ -n "$hit" ]; then printf '%s\n' "$hit"; elif [ -n "$3" ]; then echo "$2|-|$3|-"; fi
}

ci_list() {  # $1 branch ("" = the current one); REPO_ARGS is set
  local br="$1" repo="" rflag="" api='{owner}/{repo}' def wfs runs arts rows
  # A name is one table cell, whatever characters it contains.
  local clean='gsub("[[:cntrl:]|]"; " ")'
  local wfq runq artq
  wfq='.[] | select(.state == "active" and (.path | startswith(".github/workflows/")))'
  wfq="$wfq"' | "\(.id)|\(.path)|\(.name | '"$clean"')"'
  runq='.[] | "\(.databaseId)|\(.status)|\(.conclusion // "-")|\(.workflowName | '"$clean"')"'
  artq='[.artifacts[] | select(.expired | not)][:10][]'
  artq="$artq"' | "\(.name | '"$clean"')|\(.workflow_run.id)|\((.workflow_run.head_branch // "-") | '"$clean"')"'
  if [ ${#REPO_ARGS[@]} -gt 0 ]; then
    repo=${REPO_ARGS[1]}; api=$repo; rflag=" --repo $(ci_quote "$repo")"
  fi
  def=$(ghq repo view ${repo:+"$repo"} --json defaultBranchRef --jq .defaultBranchRef.name) || exit 3
  # With --repo, the branch checked out here says nothing about that repo.
  [ -n "$br" ] || [ -n "$repo" ] || br=$(git branch --show-current 2>/dev/null)
  br=${br:-$def}
  wfs=$(ghq workflow list ${REPO_ARGS[@]+"${REPO_ARGS[@]}"} --limit 100 --json id,name,path,state --jq "$wfq") || exit 3
  runs=$(ghq run list ${REPO_ARGS[@]+"${REPO_ARGS[@]}"} --branch "$br" --limit 20 \
         --json databaseId,workflowName,status,conclusion --jq "$runq") || exit 3
  arts=$(ghq api "repos/$api/actions/artifacts?per_page=50" --jq "$artq") || exit 3

  echo "action|target|detail|command"
  rows=$(printf '%s\n' "$wfs" | ci_trigger_rows "$def" "$rflag")
  ci_section "$rows" trigger "no workflow declares workflow_dispatch"
  rows=$(printf '%s\n' "$runs" | ci_run_rows "$br" "$rflag")
  ci_section "$rows" rerun "no failed or cancelled run on $br"
  ci_section "$rows" logs ""
  ci_section "$rows" cancel "nothing queued or running on $br"
  rows=$(printf '%s\n' "$arts" | ci_artifact_rows "$rflag")
  ci_section "$rows" download "no unexpired artifacts"
}

main() {
  local run="" br="" args=() a
  gu_subcmd "" "list" "$@"
  set -- ${GU_SUBARGS[@]+"${GU_SUBARGS[@]}"}
  while [ $# -gt 0 ]; do
    case "$1" in --run) run="$2"; shift ;; --branch) br="$2"; shift ;; *) args+=("$1") ;; esac; shift
  done
  pr_repo_args ${args[@]+"${args[@]}"}
  if [ "$GU_SUB" = list ]; then
    [ -z "$run" ] || die "ci list: --run does not go with list (gu ci --run $run shows that run)"
    [ -z "$PR_ARG" ] || die "ci list: unexpected argument $PR_ARG (use --repo owner/name or --branch B)"
    ci_list "$br"
    return
  fi
  if [ -n "$run" ]; then
    ghq run view "$run" "${REPO_ARGS[@]}" --json name,headBranch,conclusion,url,jobs \
      --jq '"run: \(.name) on \(.headBranch) -> \(.conclusion) \(.url)", (.jobs[] | select(.conclusion=="failure") | "failed job: \(.name) (\(.databaseId))")'
    echo "--- first errors"; ghq run view "$run" "${REPO_ARGS[@]}" --log-failed | cut -c1-300 | errors
    return
  fi
  if [ -z "$PR_ARG" ]; then
    [ -n "$br" ] || br=$(git branch --show-current)
    echo "run_id|workflow|status|conclusion|event|age"
    ghq run list "${REPO_ARGS[@]}" --branch "$br" --limit 10 --json databaseId,workflowName,status,conclusion,event,createdAt \
      --jq '.[] | "\(.databaseId)|\(.workflowName)|\(.status)|\(.conclusion // "-")|\(.event)|\(.createdAt[0:16])"'
    return
  fi
  # PR: list failing checks; Actions ones get their log excerpt, others just the link
  local rows id def
  rows=$(ghq pr checks "$PR_ARG" "${REPO_ARGS[@]}" --json name,state,link,workflow --jq '.[] | select(.state=="FAILURE" or .state=="ERROR" or .state=="CANCELLED" or .state=="TIMED_OUT") | "\(.name)|\(.workflow)|\(.link)"') || exit 3
  [ -n "$rows" ] || { echo "no failing checks"; return; }
  def=$(ghq repo view "${REPO_ARGS[@]:1}" --json defaultBranchRef --jq .defaultBranchRef.name 2>/dev/null)
  printf '%s\n' "$rows" | while IFS='|' read -r name wf link; do
    echo "=== FAILING: $name  $link"
    id=$(echo "$link" | sed -n 's#.*/actions/runs/\([0-9]*\).*#\1#p')
    if [ -z "$id" ]; then echo "(not GitHub Actions - gh can't read this log; open the link)"; continue; fi
    ghq run view "$id" "${REPO_ARGS[@]}" --log-failed | cut -c1-300 | errors
    [ -n "$wf" ] && [ -n "$def" ] && echo "flaky? last runs of '$wf' on $def: $(ghq run list "${REPO_ARGS[@]}" --workflow "$wf" --branch "$def" --limit 10 --json conclusion --jq '[.[].conclusion // "running"] | join(" ")')"
  done
}
