#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        plugins/gu/hooks/worktree-remove.sh
# DESCRIPTION: WorktreeRemove hook. Removes a linked worktree that the session skills (or
#   Claude Code) created under <main checkout>/<worktrees_dir>/, and nothing
#   else:
#     - A worktree_path that does not match */<worktrees_dir>/* is refused, and
#       so is any path with a "." or ".." component, so the hook can never
#       remove anything outside a worktrees folder.
#     - `git worktree remove <path>` runs from the main checkout WITHOUT --force.
#       A worktree with modified or untracked files, or a locked one, is
#       refused by git: the hook exits 1 and the directory stays untouched.
#     - A path that is already gone is not an error: `git worktree prune` clears
#       its stale entry and the hook exits 0.
#     - Branches are never touched, so the commits of the worktree stay
#       reachable from the branch <name>.
#
#   Settings (config/wtf.yaml, through wtf-conf.sh): worktrees_dir. Fails closed
#   without python3: the input cannot be read, so nothing is removed.
#
#   Bash 3.2 compatible (macOS /bin/bash): no mapfile, no ${var,,}, no
#   readlink -f, no here-strings or here-docs.
# INPUT:       JSON on stdin: worktree_path (absolute).
# EXIT:        0 the worktree was removed, or it was already gone
#              1 refused or failed (path outside the worktrees folder, not a
#                worktree, dirty or locked, no python3, bad input or config)
# OUTPUT:      stdout: nothing. stderr: what happened, including git's message.
# STATE:       Removes one worktree directory and its entry in <git dir>/worktrees,
#              or prunes stale entries. It writes nothing else and keeps every
#              branch.
# FAILURE MODES: Exit 1 leaves the worktree exactly as it was; git removes a
#   worktree only when it is clean, so nothing is lost. Recovery for a dirty
#   one: commit, stash or discard the changes, then remove it (/gu-git-worktree).
#   A kill part-way is recovered by `git worktree prune` (the next create or
#   remove runs it).
# -----------------------------------------------------------------------------

set -u
exec 3>&1 1>&2
export GIT_TERMINAL_PROMPT=0

_wr_die() {
  printf 'gu: %s\n' "$1" >&2
  exit 1
}

_wr_note() {
  printf 'gu: %s\n' "$1" >&2
}

# _wr_dir: the physical folder of this script.
_wr_dir() {
  (cd -P "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)
}

_wr_main() {
  local dir scripts f path wdir rc msg out main first guess

  dir=$(_wr_dir) || _wr_die "cannot locate this script"
  scripts=$dir/../scripts
  for f in hook-json.sh wtf-conf.sh; do
    [ -r "$scripts/$f" ] || _wr_die "missing helper $scripts/$f"
  done
  # shellcheck source=../scripts/hook-json.sh disable=SC1091
  . "$scripts/hook-json.sh"
  # shellcheck source=../scripts/wtf-conf.sh disable=SC1091
  . "$scripts/wtf-conf.sh"

  hj_read
  path=$(hj_get worktree_path)
  rc=$?
  case $rc in
    0) ;;
    3) _wr_die "no usable python3, so the hook input cannot be read and nothing is removed (fail closed). Install python3, or disable the plugin (claude plugin disable gu@good-utils) to get Claude Code's own worktree removal back." ;;
    *) _wr_die "the hook input has no \"worktree_path\" (it must be a JSON object with a string worktree_path)" ;;
  esac

  wdir=$(wtf_conf_get worktrees_dir) || exit 1
  wdir=${wdir%/}
  case $wdir in
    ''|/*|..|../*|*/..|*/../*|.|./*|*/.|*/./*)
      _wr_die "config worktrees_dir must be a relative path without . or .. parts (got '$wdir')" ;;
  esac

  # Refuse anything that is not an absolute path under */<worktrees_dir>/*.
  while [ "${path%/}" != "$path" ] && [ "$path" != "/" ]; do path=${path%/}; done
  case $path in
    /*) ;;
    *) _wr_die "refusing '$path': the path is not absolute" ;;
  esac
  case $path in
    */./*|*/.|*/../*|*/..)
      _wr_die "refusing '$path': it has a . or .. component" ;;
  esac
  case $path in
    */"$wdir"/?*) ;;
    *) _wr_die "refusing '$path': it is not under */$wdir/*, and this hook removes nothing else" ;;
  esac

  if [ ! -e "$path" ] && [ ! -L "$path" ]; then
    # Already gone: clear the stale entry from the repository that held it.
    guess=${path%/"$wdir"/*}
    if [ -d "$guess" ] && git -C "$guess" rev-parse --git-dir >/dev/null 2>&1; then
      git -C "$guess" worktree prune || _wr_note "warning: git worktree prune failed in $guess"
      _wr_note "$path is already gone; pruned stale worktree entries"
    else
      _wr_note "$path is already gone and its repository $guess is not readable; nothing to do"
    fi
    return 0
  fi

  # The main checkout is the first entry of the worktree's own list.
  out=$(git -C "$path" worktree list --porcelain 2>/dev/null) \
    || _wr_die "$path is not inside a git repository, so it is not removed"
  first=${out%%$'\n'*}
  case $first in
    'worktree '*) main=${first#worktree } ;;
    *) _wr_die "cannot find the main checkout of $path" ;;
  esac
  [ -d "$main" ] || _wr_die "the main checkout $main is not a directory"

  msg=$(git -C "$main" worktree remove -- "$path" 2>&1) && rc=0 || rc=$?
  if [ "$rc" -ne 0 ]; then
    [ -z "$msg" ] || printf '%s\n' "$msg" >&2
    _wr_die "$path was NOT removed (git refused, so the worktree and its files stay as they are)"
  fi
  [ -z "$msg" ] || printf '%s\n' "$msg" >&2
  _wr_note "removed worktree $path (its branch is kept)"
  return 0
}

_wr_main
exit 0
