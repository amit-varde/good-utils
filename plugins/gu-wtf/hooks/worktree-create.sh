#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        plugins/gu-wtf/hooks/worktree-create.sh
# DESCRIPTION: WorktreeCreate hook. Claude Code runs it instead of its own
#   worktree creation (`claude --worktree`, EnterWorktree, subagent isolation),
#   so it does all of the job: a linked worktree at
#   <main checkout>/<worktrees_dir>/<name> on a branch named exactly <name>
#   (not "worktree-<name>").
#
#   Steps, in order:
#     1. The name is checked by naming.sh before it touches any path, so "/",
#        ".." and "." can never appear in it.
#     2. The main checkout is found from the input's "cwd", also when cwd is
#        inside a linked worktree (the first entry of `git worktree list`).
#     3. A best-effort `git fetch <default_remote>` under a watchdog: git runs in
#        the background in its own process group and is killed after
#        fetch_timeout_seconds (macOS has no `timeout`). GIT_TERMINAL_PROMPT=0
#        and no stdin, so it can never wait for a person. A failed or timed-out
#        fetch is reported on stderr and never fails the hook.
#     4. `git worktree prune`, so a half-made entry left by an earlier kill is
#        cleaned and a rerun finishes the job.
#     5. At <main>/<worktrees_dir>/<name>:
#          a worktree already there             reuse it
#          local branch <name> exists           git worktree add <path> <name>
#          only <remote>/<name> exists          add --track -b <name> <path> <remote>/<name>
#          neither                              add --no-track -b <name> <path> <start>,
#                                               <start> = <remote>/HEAD when it
#                                               resolves, else HEAD
#     6. <worktrees_dir>/ is added to the main checkout's info/exclude when it
#        is missing (once; a rerun adds nothing). A failure here is a warning:
#        the worktree is fine without it.
#     7. The absolute path is printed on stdout, alone, as the last line.
#
#   Settings (config/wtf.yaml, through wtf-conf.sh): worktrees_dir,
#   default_remote, fetch_timeout_seconds. Keep the hook "timeout" in hooks.json
#   above fetch_timeout_seconds plus a few seconds.
#
#   Security: no eval; every expansion is quoted; GIT_TERMINAL_PROMPT=0; the
#   network is touched only by the fetch of the configured remote; worktrees_dir
#   must be a relative path without "..". Fails closed without python3: the
#   input cannot be read, so nothing is created.
#
#   Bash 3.2 compatible (macOS /bin/bash): no mapfile, no ${var,,}, no
#   readlink -f, no here-strings or here-docs.
# INPUT:       JSON on stdin: name, cwd (and session_id, unused).
# EXIT:        0 the worktree exists and its path was printed
#              1 any failure (invalid name, no python3, bad input or config, not
#                in a git repository, git refused); nothing is printed on stdout
# OUTPUT:      stdout: the worktree path and nothing else. stderr: everything
#              else (progress, git's messages, errors).
# STATE:       Creates one worktree directory, its entry in <git dir>/worktrees,
#              at most one branch, and at most one line in info/exclude. It
#              deletes nothing but stale worktree entries (prune) and, when git
#              refuses to add the worktree, the branch this very run just made
#              (still at its start commit). It does not push, and it does not
#              change any remote ref.
# FAILURE MODES: Exit 1 aborts creation and Claude Code shows stderr. A kill
#   before git finishes leaves at most a half-made worktree entry, which the
#   next run prunes, or a new branch with no worktree, which the next run
#   attaches (a refusal by git, in contrast, removes the branch it just made). A repo locked by `gu lock` makes `git worktree add` fail; git's
#   message is relayed with a pointer to /gu:unlock. Recovery is to rerun, or
#   `git worktree remove <path>` and `git branch -d <name>` by hand.
# -----------------------------------------------------------------------------

set -u

# Standard output carries the path only. Everything else, including what git
# writes on stdout, goes to stderr; fd 3 is the real stdout for the final path.
exec 3>&1 1>&2
export GIT_TERMINAL_PROMPT=0

_wc_die() {
  printf 'gu-wtf: %s\n' "$1" >&2
  exit 1
}

_wc_note() {
  printf 'gu-wtf: %s\n' "$1" >&2
}

# _wc_dir: the physical folder of this script.
_wc_dir() {
  (cd -P "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)
}

# _wc_phys DIR: print the physical path of DIR.
_wc_phys() {
  (cd -P "$1" 2>/dev/null && pwd -P)
}

# _wc_first_worktree DIR: print the path of the main worktree of the repository
# that holds DIR, or nothing when DIR is not in one. Returns 2 for a bare repo.
_wc_first_worktree() {
  local out line
  out=$(git -C "$1" worktree list --porcelain 2>/dev/null) || return 1
  line=${out%%$'\n'*}
  case $line in
    'worktree '*) ;;
    *) return 1 ;;
  esac
  case $out in
    "$line"$'\nbare'*) return 2 ;;
  esac
  printf '%s\n' "${line#worktree }"
}

# _wc_listed_worktree MAIN PATH: succeed when PATH is a worktree of MAIN's repo.
_wc_listed_worktree() {
  local out rest line p
  out=$(git -C "$1" worktree list --porcelain 2>/dev/null) || return 1
  rest=$out
  while [ -n "$rest" ]; do
    line=${rest%%$'\n'*}
    case $rest in *$'\n'*) rest=${rest#*$'\n'} ;; *) rest="" ;; esac
    case $line in
      'worktree '*)
        p=${line#worktree }
        [ "$p" = "$2" ] && return 0
        [ -d "$p" ] && [ "$(_wc_phys "$p")" = "$2" ] && return 0
        ;;
    esac
  done
  return 1
}

# _wc_fetch MAIN REMOTE SECONDS: best-effort fetch under a watchdog. Always
# returns 0; says on stderr what happened.
_wc_fetch() {
  local main="$1" remote="$2" secs="$3" pid ticks=0 limit frc
  if ! git -C "$main" remote get-url "$remote" >/dev/null 2>&1; then
    _wc_note "no remote named $remote; branching from the local HEAD"
    return 0
  fi
  limit=$((secs * 10))
  # Job control gives the background fetch its own process group, so the
  # watchdog can stop git and every helper it started (ssh, remote helpers).
  set -m 2>/dev/null
  git -C "$main" fetch --quiet "$remote" </dev/null >&2 2>&1 3>&- &
  pid=$!
  set +m 2>/dev/null
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$ticks" -ge "$limit" ]; then
      kill -TERM -- "-$pid" 2>/dev/null
      kill -TERM "$pid" 2>/dev/null
      sleep 0.2 2>/dev/null || sleep 1
      kill -KILL -- "-$pid" 2>/dev/null
      kill -KILL "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      _wc_note "fetch of $remote timed out after ${secs}s; continuing with the refs already here"
      return 0
    fi
    sleep 0.1 2>/dev/null || { sleep 1; ticks=$((ticks + 9)); }
    ticks=$((ticks + 1))
  done
  wait "$pid" 2>/dev/null
  frc=$?
  if [ "$frc" -ne 0 ]; then
    _wc_note "fetch of $remote failed (exit $frc); continuing with the refs already here"
  fi
  return 0
}

# _wc_exclude MAIN ENTRY: make sure ENTRY is a line of MAIN's info/exclude.
# Warns, and returns 0, on failure.
_wc_exclude() {
  local main="$1" entry="$2" file line found=0 last
  file=$(git -C "$main" rev-parse --git-path info/exclude 2>/dev/null) || file=""
  if [ -z "$file" ]; then
    _wc_note "warning: cannot find info/exclude; $entry is not excluded"
    return 0
  fi
  case $file in
    /*) ;;
    *) file=$main/$file ;;
  esac
  if [ -f "$file" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case $line in
        "$entry"|"/$entry"|"${entry%/}"|"/${entry%/}") found=1; break ;;
      esac
    done < "$file"
  fi
  [ "$found" -eq 0 ] || return 0
  mkdir -p "$(dirname "$file")" 2>/dev/null || {
    _wc_note "warning: cannot create the folder of $file; $entry is not excluded"
    return 0
  }
  if [ -s "$file" ]; then
    last=$(tail -c 1 "$file" 2>/dev/null | od -An -c | tr -d ' ')
    if [ "$last" != '\n' ]; then
      printf '\n' >> "$file" 2>/dev/null || true
    fi
  fi
  if ! printf '%s\n' "$entry" >> "$file" 2>/dev/null; then
    _wc_note "warning: cannot write $file; $entry is not excluded"
  fi
  return 0
}

# _wc_add LABEL ARGS...: run `git worktree add ARGS` in the main checkout, relay
# git's words on stderr, and fail the hook with a pointer when git refuses. When
# the call creates a branch (WC_NEW_REV is the commit it starts at) and git
# refuses after making the branch, the branch is deleted again, but only while
# it still points at that start commit, so a later run branches from fresh refs
# instead of attaching a stale leftover. Nothing else is ever deleted.
_wc_add() {
  local label="$1" out
  shift
  _wc_note "$label"
  if out=$(git -C "$MAIN" worktree add "$@" 2>&1); then
    [ -z "$out" ] || printf '%s\n' "$out" >&2
    return 0
  fi
  [ -z "$out" ] || printf '%s\n' "$out" >&2
  if [ -n "${WC_NEW_REV-}" ] \
     && [ "$(git -C "$MAIN" rev-parse --verify --quiet "refs/heads/$WC_NAME" 2>/dev/null)" = "$WC_NEW_REV" ]; then
    git -C "$MAIN" branch -D -- "$WC_NAME" >/dev/null 2>&1 \
      && _wc_note "removed the branch $WC_NAME that this run had just made"
  fi
  _wc_die "git could not create the worktree (a locked repo? try /gu:unlock)"
}

_wc_main() {
  local dir scripts f name cwd rc remote wdir secs main_raw entry path start rev
  dir=$(_wc_dir) || _wc_die "cannot locate this script"
  scripts=$dir/../scripts
  for f in hook-json.sh naming.sh wtf-conf.sh; do
    [ -r "$scripts/$f" ] || _wc_die "missing helper $scripts/$f"
  done
  # shellcheck source=../scripts/hook-json.sh disable=SC1091
  . "$scripts/hook-json.sh"
  # shellcheck source=../scripts/naming.sh disable=SC1091
  . "$scripts/naming.sh"
  # shellcheck source=../scripts/wtf-conf.sh disable=SC1091
  . "$scripts/wtf-conf.sh"

  hj_read
  name=$(hj_get name)
  rc=$?
  case $rc in
    0) ;;
    3) _wc_die "no usable python3, so the hook input cannot be read and no worktree is created (fail closed). Install python3, or uninstall the plugin (claude plugin uninstall gu-wtf@gu) to get Claude Code's own worktree creation back." ;;
    *) _wc_die "the hook input has no \"name\" (it must be a JSON object with a string name)" ;;
  esac
  cwd=$(hj_get cwd) || cwd=""
  [ -n "$cwd" ] || cwd=$PWD

  # 1. The name, before anything touches a path.
  wtf_check_name "$name" || exit 1

  remote=$(wtf_conf_get default_remote) || exit 1
  wdir=$(wtf_conf_get worktrees_dir) || exit 1
  secs=$(wtf_conf_get fetch_timeout_seconds) || exit 1
  wdir=${wdir%/}
  case $wdir in
    ''|/*|..|../*|*/..|*/../*|.|./*|*/.|*/./*)
      _wc_die "config worktrees_dir must be a relative path without . or .. parts (got '$wdir')" ;;
  esac
  case $remote in
    ''|-*|*[!A-Za-z0-9._/-]*) _wc_die "config default_remote '$remote' is not a usable remote name" ;;
  esac

  # 2. The main checkout.
  [ -d "$cwd" ] || _wc_die "cwd is not a directory: $cwd"
  main_raw=$(_wc_first_worktree "$cwd")
  rc=$?
  case $rc in
    0) ;;
    2) _wc_die "$cwd is in a bare repository: there is no main checkout to put a worktree under" ;;
    *) _wc_die "$cwd is not inside a git repository" ;;
  esac
  MAIN=$(_wc_phys "$main_raw") || _wc_die "cannot enter the main checkout $main_raw"
  path=$MAIN/$wdir/$name

  # 3. Fetch, best effort.
  _wc_fetch "$MAIN" "$remote" "$secs"

  # 4. Clean half-made entries.
  git -C "$MAIN" worktree prune 2>/dev/null || _wc_note "warning: git worktree prune failed"

  # 5. Reuse, attach, track or create.
  WC_NAME=$name
  WC_NEW_REV=""
  if [ -d "$path" ] && _wc_listed_worktree "$MAIN" "$path"; then
    _wc_note "reusing the existing worktree $path"
  elif git -C "$MAIN" show-ref --verify --quiet "refs/heads/$name"; then
    _wc_add "attaching the existing branch $name at $path" "$path" "$name"
  elif git -C "$MAIN" show-ref --verify --quiet "refs/remotes/$remote/$name"; then
    WC_NEW_REV=$(git -C "$MAIN" rev-parse --verify --quiet "refs/remotes/$remote/$name^{commit}")
    _wc_add "creating branch $name tracking $remote/$name at $path" --track -b "$name" "$path" "$remote/$name"
  else
    if rev=$(git -C "$MAIN" rev-parse --verify --quiet "refs/remotes/$remote/HEAD^{commit}"); then
      start="$remote/HEAD"
    elif rev=$(git -C "$MAIN" rev-parse --verify --quiet "HEAD^{commit}"); then
      start="HEAD"
    else
      _wc_die "the repository has no commits yet, so there is nothing to branch from"
    fi
    WC_NEW_REV=$rev
    _wc_add "creating branch $name from $start at $path" --no-track -b "$name" "$path" "$rev"
  fi
  [ -d "$path" ] || _wc_die "git reported success but $path does not exist"

  # 6. Keep the worktrees folder out of `git status`.
  entry=$wdir/
  _wc_exclude "$MAIN" "$entry"

  # 7. The path, alone.
  printf '%s\n' "$path" >&3
}

_wc_main
exit 0
