# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: push [repo] [--message TEXT]... [--branch NAME] [--path P]... [--staged-only] [--sync rebase|merge|none] [--to-default] [--no-gh] [--dry-run] - commit the working tree and push it to a safe branch; refuses anything risky
# The action half of /gu-git-push. One repo at a time: a single --message cannot serve several,
# so a sweep is /gu-git-push-all, which loops this per repo.
#
# message TEXT   the commit message; repeatable, each one a further paragraph. Required when
#                there is something to commit. --message-file PATH reads it from a file.
#                -f does not invent one: without it, a commit is refused, never guessed.
# branch NAME    commit on NAME instead of the current branch, created from HEAD (carrying
#                the uncommitted work) with --no-track, so a later bare `git push` cannot
#                target the default branch. An existing branch is refused: /gu-git-br switches.
# path P         stage exactly this path; repeatable, and everything after `--` is a path.
#                Without it only tracked modifications and deletions are staged (`git add -u`),
#                so an untracked file is never committed unless it was named. There is no
#                "everything" flag on purpose.
# staged-only    stage nothing; commit the index as it already stands.
# sync MODE      diverged from upstream: rebase, merge, or none. Without this and without -f,
#                a diverged branch is refused rather than resolved behind your back.
# to-default     allow the default branch as the target, when it is not protected.
# dry-run, -n    print the facts and the plan, stage nothing, change nothing.
#
# An upstream that is a remote's default branch under another name (fix/x tracking
# origin/main) is not the branch's own, and counts as none: the push is `-u origin HEAD`.
# Any other upstream is left to git's push.default.
#
# Refuses (-f does not pass any of these): a locked repo, an operation in progress, a
# detached HEAD, the default or a protected branch without --branch, `upstream: GONE`, a
# submodule whose gitlink would be committed with unpushed commits of its own, a secret the
# scan found, a README/docs gap when the target is the default branch, a pre-commit hook
# that rejects the commit, nothing to commit and nothing unpushed, and a sync conflict.
# Never stashes, resets, cleans, detaches HEAD, deletes a branch, pushes more than one ref,
# passes --no-verify or --allow-empty, or uses bare --force (only --force-with-lease, and
# only with -f, when origin rejects the push as a non-fast-forward).
#
# -f takes three defaults and nothing else: tracked files only, rebase a diverged branch,
# and --force-with-lease when the push is rejected as a non-fast-forward (never on a first
# push, where the commits already on origin were never this branch's). It cannot tell an
# amended or rebased local branch from a remote that moved - both read as "diverged" - so it
# does not guess: `--sync rebase` (or plain -f) takes the remote's work first, and
# `--sync none -f` keeps yours and forces, naming every commit that force drops.
#
# Exit: 0 done, 1 bad usage, 2 refused, 4 needs the user (sandbox or auth), 5 sync conflict.
# The commit is the only step that is not safe to repeat, and it is guarded: a clean tree
# never commits, so a re-run after a failed push just pushes the commit that is already there.

PUSH_MSGFILE=""
push_cleanup() { [ -n "$PUSH_MSGFILE" ] && rm -f "$PUSH_MSGFILE"; }

push_refuse() {       # $1 reason, $2 next step (optional)
  echo "REFUSED: $1"
  [ -n "${2:-}" ] && echo "next: $2"
  push_cleanup
  exit 2
}

push_needs_user() {   # $1 reason. The sandbox/auth exit: say the command to run by hand.
  echo "NEEDS_USER: $1"
  echo "next: run it yourself - ! gu $GU_CMDLINE"
  push_cleanup
  exit 4
}

# The staged diff, scanned for secrets. Three tiers, because bin/env-scan cds to its own
# repo ($BU) and so cannot scan another one: the repo's own scanner when the repo has one,
# else this kit's own copy of the patterns (libexec/lib), else nothing but a line saying so. Only
# the file and line are ever printed, never the matching text.
push_scan() {         # $1 top, $2 1 when the diff is staged -> 0 clean, 1 findings
  local top="$1" staged="$2" diffargs out root n rc
  diffargs=--cached; [ "$staged" = 1 ] || diffargs=
  if [ -x "$top/bin/env-scan" ] && [ -f "$top/lib/scan-patterns.bash" ]; then
    out=$( cd "$top" && BU="$top" bash bin/env-scan ${staged:+--staged} 2>&1 ); rc=$?
    if [ "$rc" != 0 ]; then
      kv scan "findings - bin/env-scan says so"
      printf '%s\n' "$out" | sed 's/^/  /'
      return 1
    fi
    kv scan "clean (bin/env-scan)"
    return 0
  fi
  root="$GU_HOME"
  if [ -f "$root/lib/scan-patterns.bash" ]; then
    # shellcheck disable=SC1090
    . "$root/lib/scan-patterns.bash"
    out=$(G "$top" diff $diffargs -U0 \
          | grep -n '^+' | grep -v '^[0-9]*:+++' \
          | grep -Ei "$SECRET_RE|$ASSIGN_STRICT_RE" \
          | grep -v 'env-scan:ignore' | cut -d: -f1)
    n=$(printf '%s' "$out" | grep -c . )
    if [ "$n" != 0 ]; then
      kv scan "$n finding(s) in the diff - see the files below"
      G "$top" diff $diffargs --name-only | sed 's/^/  /'
      return 1
    fi
    kv scan "clean ($(G "$top" diff $diffargs --name-only | grep -c . ) file(s))"
    return 0
  fi
  kv scan "patterns unavailable - check the diff yourself"
  return 0
}

main() {
  local repo="" tbranch="" sync="" todefault=0 usegh=1 dry=0 stagedonly=0 rest=0 fetch=1
  local planrows="" nstage=0 willcommit=0 borrowed=""
  local msgs=() paths=() a top b up def sl fork ba prot protdef target created="" prev=""
  local staged=0 committed="" rebased=0 ahead=0 behind=0 base sub rel n out rc where

  while [ $# -gt 0 ]; do
    if [ "$rest" = 1 ]; then paths+=("$1"); shift; continue; fi
    case "$1" in
      --) rest=1 ;;
      --message) msgs+=("${2:-}"); shift ;;
      --message=*) msgs+=("${1#*=}") ;;
      --message-file) [ -f "${2:-}" ] || die "push: no such file: ${2:-}"; msgs+=("$(cat "$2")"); shift ;;
      --message-file=*) [ -f "${1#*=}" ] || die "push: no such file: ${1#*=}"; msgs+=("$(cat "${1#*=}")") ;;
      --branch) tbranch="${2:-}"; shift ;;
      --branch=*) tbranch=${1#*=} ;;
      --path) paths+=("${2:-}"); shift ;;
      --path=*) paths+=("${1#*=}") ;;
      --staged-only) stagedonly=1 ;;
      --sync) sync="${2:-}"; shift ;;
      --sync=*) sync=${1#*=} ;;
      --to-default) todefault=1 ;;
      --no-gh) usegh=0 ;;
      --no-fetch) fetch=0 ;;
      -n|--dry-run) dry=1 ;;
      --all-repos) die "push: one repo at a time; /gu-git-push-all loops it per repo (each needs its own message)" ;;
      -*) die "push: unknown option $1" ;;
      *) [ -n "$repo" ] && die "push: unexpected argument $1 (one repo at a time)"; repo=$1 ;;
    esac
    shift
  done
  case "$sync" in ""|rebase|merge|none) ;; *) die "push: --sync takes rebase, merge or none (not $sync)" ;; esac

  top=$(resolve_repo "$repo") || exit 1
  gu_precheck_refs "$top"
  # Remote-tracking refs only, so behind/ahead below is the truth and not a stale guess.
  # Without this a branch someone else moved reads as current, and the push is rejected
  # after the commit instead of being fast-forwarded before it.
  [ "$fetch" = 1 ] && { GIT_TERMINAL_PROMPT=0 G "$top" fetch --prune --quiet origin \
    || warn "fetch failed (network/sandbox?) - behind/ahead may be stale"; }

  # ---------- facts ----------
  b=$(branch "$top"); up=$(upstream "$top"); def=$(default_branch "$top"); sl=$(slug "$top")
  fork=""; G "$top" remote get-url upstream >/dev/null && fork=" (fork; upstream=$(slug "$top" upstream))"
  # From here on such a branch is one that was never pushed: nothing below may use @{u}
  # or a bare `git push`, both of which would still mean the default branch.
  if [ "$up" != - ] && push_borrowed_upstream "$top" "$b" "$def"; then borrowed=$up; up=-; fi
  ba="-"; [ "$up" != - ] && ba=$(behind_ahead "$top" '@{u}' HEAD)
  kv repo "$(repo_label "$top")  $sl$fork"
  kv branch "$b -> $up  behind/ahead=$ba  default=$def$( [ "$b" = "$def" ] && echo '  ON DEFAULT')"
  case "$b" in DETACHED@*) push_refuse "detached HEAD ($b)" "check out a branch first (/gu-git-br --switch <b>)" ;; esac
  prot=unknown; protdef=unknown
  if [ "$usegh" = 1 ]; then prot=$(protected "$sl" "$b"); protdef=$(protected "$sl" "$def"); fi
  kv protected "$b=$prot $def=$protdef"
  kv tree "dirty=$(n_dirty "$top") untracked=$(n_untracked "$top") stash=$(n_stash "$top") op=$(op_in_progress "$top") lock=$(lock_level "$top")"
  if [ -n "$borrowed" ]; then
    kv upstream "none ($borrowed is a default branch, not $b's own; the push sets origin/$b)"
  elif [ "$up" = - ]; then
    upstream_gone "$top" "$b" \
      && push_refuse "upstream GONE for $b (the branch was deleted on origin)" \
                     "push it as a new branch: gu push --branch $b-2 --message \"...\", or clean up with gu br --delete $b"
    kv upstream "none (first push needs -u)"
  fi

  base='@{u}'; [ "$up" = - ] && base="origin/$def"
  if G "$top" rev-parse --verify -q "$base" >/dev/null; then
    behind=$(behind_ahead "$top" "$base" HEAD | cut -d/ -f1); behind=${behind:-0}
    ahead=$(behind_ahead "$top" "$base" HEAD | cut -d/ -f2); ahead=${ahead:-0}
  else
    # Nothing of this repo is on origin yet, so every commit here is unpushed.
    behind=0; ahead=$(G "$top" rev-list --count HEAD); ahead=${ahead:-0}
  fi

  # ---------- what would be staged (known before the target, because committing to the
  # default branch is refused while pushing commits that are already on it is not) ----------
  if [ "$stagedonly" = 1 ]; then
    kv staging index
    planrows=$(G "$top" diff --cached --name-only | sed 's/^/stage|/;s/$/|already staged/')
  else
    kv staging "$( [ ${#paths[@]} -eq 0 ] && echo all-tracked || echo "paths (${#paths[@]})" )"
    planrows=$(push_plan "$top" ${paths[@]+"${paths[@]}"})
  fi
  nstage=$(printf '%s\n' "$planrows" | grep -c '^stage|')
  [ "$nstage" != 0 ] && willcommit=1

  # ---------- the target branch ----------
  if [ -n "$tbranch" ]; then
    target="$tbranch"
  elif [ "$prot" = yes ]; then
    push_refuse "$b is protected" "gu push --branch <type>/<topic> --message \"...\", then /gu-gh-pr-create"
  elif [ "$b" = "$def" ] && [ "$willcommit" = 1 ] && [ "$todefault" = 0 ]; then
    push_refuse "$b is the default branch" "gu push --branch <type>/<topic> --message \"...\" (or --to-default to commit here)"
  else
    target="$b"
  fi
  if [ "$target" != "$b" ]; then
    where=$(wt_checked_out "$(wt_main "$top")" "$target")
    [ -n "$where" ] && push_refuse "$target is checked out at $where" "work there, or pick another --branch"
    G "$top" rev-parse --verify -q "refs/heads/$target" >/dev/null \
      && push_refuse "$target already exists" "switch to it first: gu br --switch $target"
    kv target "$target (new, from $b)"
  else
    kv target "$target (current)"
  fi
  echo "action|path|note"
  [ -n "$planrows" ] && printf '%s\n' "$planrows"

  if [ "$dry" = 1 ]; then
    push_scan "$top" 0 || true
    [ "$target" = "$def" ] && kv readme "would run: gu readme --staged" || kv readme "skip (target is not $def)"
    case "$ba" in
      -|0/*) kv sync none ;;
      *) kv sync "behind/ahead=$ba: $( [ "${ba#*/}" = 0 ] && echo "fast-forward" || echo "diverged, needs --sync (or -f)" )" ;;
    esac
    echo "push: plan (dry run; nothing was staged, committed or pushed)"
    kv next "the same command without --dry-run"
    return 0
  fi

  # Behind and with nothing of your own ahead: fast-forward now, before staging, so the
  # commit lands on top of what the remote already has. Left until after the commit, the
  # same situation would read as "diverged" and be refused for no reason.
  if [ "$up" != - ] && [ "$behind" != 0 ] && [ "$ahead" = 0 ] && [ "$dry" = 0 ]; then
    gu_git "$top" pull --ff-only
    if [ "$GU_RC" = 0 ]; then
      kv sync ff
      behind=0
    else
      printf '%s\n' "$GU_OUT" | head -3 | sed 's/^/  /'
      push_refuse "behind $behind, and the fast-forward failed" \
                  "look at it yourself (git -C $top pull --ff-only), then run the same command again"
    fi
  fi

  # The message is checked before anything is staged, so a run that was going to commit and
  # cannot does not leave a staged index behind. (A scan or README refusal does, on purpose:
  # the staged set is the thing to look at.)
  if [ "$willcommit" = 1 ] && [ ${#msgs[@]} -eq 0 ] && [ "$dry" = 0 ]; then
    echo "REFUSED: $nstage file(s) to commit, and no --message"
    echo "next: gu push --message \"<subject>\" (-f takes defaults, but never writes the message)"
    exit 2
  fi

  # ---------- stage ----------
  if [ "$stagedonly" = 0 ]; then
    if [ ${#paths[@]} -gt 0 ]; then
      gu_git "$top" add -- ${paths[@]+"${paths[@]}"}
      [ "$GU_RC" = 0 ] || { gu_blocked "$GU_OUT" && push_needs_user "git add: $GU_OUT"; push_refuse "git add: $GU_OUT"; }
    else
      gu_git "$top" add -u
      [ "$GU_RC" = 0 ] || { gu_blocked "$GU_OUT" && push_needs_user "git add -u: $GU_OUT"; push_refuse "git add -u: $GU_OUT"; }
    fi
  fi
  G "$top" diff --cached --quiet || staged=1

  # ---------- gates: secrets, then the README rule, before anything moves ----------
  if [ "$staged" = 1 ]; then
    push_scan "$top" 1 || push_refuse "the staged diff looks like it carries a secret" \
      "take it out (the index is left staged so you can see it), then run the same command again"
    if [ "$target" = "$def" ]; then
      out=$(GU_COLOR=never bash "$GU_ROOT/bin/gu" readme --staged "$top" 2>&1)
      n=$(printf '%s\n' "$out" | grep -cE '^(MISSING|STALE|BROKEN)')
      if [ "$n" != 0 ]; then
        kv readme "$n MISSING/STALE/BROKEN"
        printf '%s\n' "$out" | grep -E '^(MISSING|STALE|BROKEN)' | sed 's/^/  /'
        push_refuse "the README rule: $n doc gap(s) for a change landing on $def" \
                    "fix them in this commit, then run the same command again"
      fi
      kv readme clean
    else
      kv readme "skip (target is not $def)"
    fi
    # A submodule gitlink only matters when this commit would publish it.
    if [ -f "$top/.gitmodules" ]; then
      while read -r sub; do
        [ -n "$sub" ] || continue
        rel=${sub#"$top"/}
        G "$top" diff --cached --name-only | grep -qx "$rel" || continue
        n=$(G "$sub" rev-list --count HEAD --not --remotes 2>/dev/null)
        [ -n "$n" ] && [ "$n" != 0 ] && push_refuse \
          "submodule $rel has $n unpushed commit(s), and this commit would record it" \
          "gu push $sub first, then run the same command again"
      done < <(init_submodules "$top")
    fi
  fi

  # ---------- nothing to commit? ----------
  if [ "$staged" = 0 ]; then
    [ "$ahead" = 0 ] && push_refuse "nothing to commit and nothing unpushed" \
      "change something first, or name an untracked file with --path"
    kv commit "none (nothing to commit; $ahead unpushed)"
  else
    [ ${#msgs[@]} -gt 0 ] || { echo "REFUSED: something to commit, and no --message"; \
      echo "next: gu push --message \"<subject>\" (-f takes defaults, but never writes the message)"; exit 2; }
  fi

  # ---------- the branch, then the commit ----------
  if [ "$target" != "$b" ]; then
    prev="$b"
    gu_git "$top" switch --no-track -c "$target"
    [ "$GU_RC" = 0 ] || { gu_blocked "$GU_OUT" && push_needs_user "git switch -c $target: $GU_OUT"; push_refuse "could not create $target: $GU_OUT"; }
    created="$target"
    echo "created: $target (from $prev)"
  fi
  if [ "$staged" = 1 ]; then
    PUSH_MSGFILE=$(mktemp "${TMPDIR:-/tmp}/gu-push.XXXXXX") || die "push: cannot write a message file"
    n=0
    for a in "${msgs[@]}"; do
      [ "$n" = 0 ] || printf '\n' >>"$PUSH_MSGFILE"
      printf '%s\n' "$a" >>"$PUSH_MSGFILE"
      n=1
    done
    gu_git "$top" commit -F "$PUSH_MSGFILE"
    if [ "$GU_RC" != 0 ]; then
      gu_blocked "$GU_OUT" && push_needs_user "git commit: $GU_OUT"
      echo "$GU_OUT" | head -5 | sed 's/^/  /'
      [ -n "$created" ] && echo "recover: gu br --switch $prev (the new branch $created is still here)"
      push_refuse "the commit was rejected (a hook, or an empty message)" "fix what it says, then run the same command again"
    fi
    push_cleanup
    committed=$(G "$top" rev-parse --short HEAD)
    kv commit "$committed $(G "$top" log -1 --format=%s)"
    behind=$(behind_ahead "$top" "$base" HEAD 2>/dev/null | cut -d/ -f1); behind=${behind:-0}
  fi

  # ---------- sync: only the diverged case is left (behind-only was handled above) ----------
  if [ -n "$created" ] || [ "$up" = - ]; then
    kv sync none
  else
    behind=$(behind_ahead "$top" '@{u}' HEAD | cut -d/ -f1); behind=${behind:-0}
    ahead=$(behind_ahead "$top" '@{u}' HEAD | cut -d/ -f2); ahead=${ahead:-0}
    if [ "$behind" = 0 ]; then
      kv sync none
    else
      [ -z "$sync" ] && { gu_force && sync=rebase; }
      case "$sync" in
        rebase) gu_git "$top" pull --rebase ;;
        merge)  gu_git "$top" pull --no-rebase ;;
        none)   GU_RC=0 ;;
        *) push_refuse "diverged from $up (behind $behind, ahead $ahead)" \
                       "gu push --sync rebase (or --sync merge, or -f which rebases)" ;;
      esac
      if [ "$GU_RC" != 0 ]; then
        kv sync CONFLICT
        printf '%s\n' "$GU_OUT" | head -5 | sed 's/^/  /'
        echo "CONFLICT: the $sync is left in progress; the commit is made, nothing is pushed"
        echo "next: resolve it, then git -C $top $sync --continue, then gu push (which pushes what is already committed)"
        echo "      or git -C $top $sync --abort to back out to the commit"
        exit 5
      fi
      if [ "$sync" = none ]; then kv sync "none (asked for)"; else kv sync "$sync"; rebased=1; fi
    fi
  fi

  # ---------- push ----------
  if [ "$up" = - ] || [ -n "$created" ]; then
    gu_git "$top" push -u origin HEAD
  else
    gu_git "$top" push
  fi
  rc=$GU_RC; out=$GU_OUT
  # A first push is never forced: what origin already has under that name is not ours.
  if [ "$rc" != 0 ] && [ "$up" != - ] && [ -z "$created" ] && gu_force; then
    case "$out" in
      *"non-fast-forward"*|*"fetch first"*|*"stale info"*)
        # Say what a force would drop before it drops it, so the output records it. The
        # lease itself only guarantees that nobody pushed since the fetch at the top of
        # this run; anything the fetch brought in is on you, so it is named here.
        n=$(G "$top" rev-list --count HEAD..'@{u}'); n=${n:-0}
        if [ "$n" != 0 ]; then
          echo "dropping: $n commit(s) that are on $up and not here"
          G "$top" log --oneline HEAD..'@{u}' | head -10 | sed 's/^/  /'
        fi
        gu_git "$top" push --force-with-lease
        rc=$GU_RC; out=$GU_OUT
        if [ "$rc" = 0 ]; then
          kv forced "--force-with-lease ($( [ "$rebased" = 1 ] && echo "after the $sync this run did" || echo "the branch was rewritten locally" ))"
        fi ;;
    esac
  fi
  if [ "$rc" != 0 ]; then
    printf '%s\n' "$out" | head -5 | sed 's/^/  /'
    case "$out" in
      *"GH006"*|*"protected branch"*|*"refusing to allow"*)
        push_refuse "origin's branch rules rejected the push" "push a new branch instead: gu push --branch <type>/<topic>" ;;
      *"Authentication failed"*|*"could not read Username"*|*"403"*|*"401"*|*"Permission to"*denied*)
        push_needs_user "GitHub refused the credentials" ;;
      *"non-fast-forward"*|*"fetch first"*)
        if [ "$up" = - ] || [ -n "$created" ]; then
          push_refuse "origin already has a $target with other commits" \
            "to build on them: git -C $top branch --set-upstream-to=origin/$target, then gu push --sync rebase"
        fi
        push_refuse "the push is not a fast-forward" \
          "if the remote moved: gu push --sync rebase. If you rewrote this branch yourself: -f, which uses --force-with-lease" ;;
      *"upstream branch of your current branch does not match"*)
        push_refuse "$b tracks $up, which has another name" \
          "to publish it as origin/$b: git -C $top branch --unset-upstream, then run the same command again" ;;
      *"stale info"*)
        push_refuse "someone else pushed to this branch since the fetch (--force-with-lease refused)" \
          "gu push --sync rebase to take their work first" ;;
    esac
    gu_blocked "$out" && push_needs_user "could not write here"
    push_refuse "the push failed: $(printf '%s' "$out" | head -1)"
  fi
  kv pushed "origin/$(branch "$top") $(G "$top" rev-parse --short HEAD)$( [ "$up" = - ] || [ -n "$created" ] && echo ' (first push, -u)' )"

  # ---------- the PR, and what is left to do ----------
  if [ "$usegh" = 1 ]; then
    if out=$(cd "$top" && ghq pr view --json number,state,isDraft,baseRefName,url \
             --jq '"#\(.number) \(.state)\(if .isDraft then " DRAFT" else "" end) base=\(.baseRefName) \(.url)"' 2>&1); then
      kv pr "$out"
      kv next "the PR is open; /gu-gh-pr-status for its CI"
    else
      case "$out" in *NOTFOUND*) kv pr none ;; *) kv pr "unknown - $out" ;; esac
      [ "$(branch "$top")" = "$def" ] && kv next "pushed to $def; nothing else to do" \
        || kv next "open a pull request: /gu-gh-pr-create"
    fi
  fi
  return 0
}

push_plan() {         # $1 top, rest: the named paths -> action|path|note per change
                      # Its own function because a case pattern inside $(...) is not
                      # bash-3.2-safe: the first ) closes the substitution.
  local top="$1"
  shift
  G "$top" status --porcelain --untracked-files=all --ignore-submodules=dirty | while read -r st rel; do
    case "$st" in
      ('??') if push_in_list "$rel" "$@"; then echo "stage|$rel|new (named)"
             else echo "skip|$rel|untracked, not named with --path"; fi ;;
      (*)    if [ $# -eq 0 ] || push_in_list "$rel" "$@"; then echo "stage|$rel|$st"
             else echo "skip|$rel|$st, not named with --path"; fi ;;
    esac
  done
}

push_borrowed_upstream() { # $1 top, $2 branch, $3 origin's default -> 0 when the upstream of
  local top="$1" b="$2" def="$3" remote merge rdef   # $2 is a default branch of another name
  [ "$b" != "$def" ] || return 1
  remote=$(G "$top" config "branch.$b.remote") || return 1
  merge=$(G "$top" config "branch.$b.merge") || return 1
  merge=${merge#refs/heads/}
  [ "$merge" != "$b" ] || return 1
  rdef=$(G "$top" symbolic-ref --short "refs/remotes/$remote/HEAD")
  rdef=${rdef#"$remote"/}
  [ "$merge" = "${rdef:-$def}" ]
}

push_in_list() {      # $1 path, rest: the named paths -> 0 when it is one of them (or under one)
  local p="$1" c
  shift
  for c in "$@"; do
    [ "$p" = "$c" ] && return 0
    case "$p" in "${c%/}"/*) return 0 ;; esac
  done
  return 1
}
