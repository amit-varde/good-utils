#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        plugins/gu/scripts/wtf-state.sh
# DESCRIPTION: Read-only answers about the git state that the session skills decide on, so
#   hooks and skills share one implementation: is a name free to fork, is a
#   branch safe to close, and what kind of folder is this session in. It never
#   writes, never fetches and never changes git config; every git call runs
#   with optional locks off so even `git status` leaves the index alone.
#
#   Settings come from wtf-conf.sh (worktrees_dir, home_markers, default_remote,
#   app_branch_suffix_regex, work_root); the name rule comes from naming.sh.
#   Both are found next to this script, through any symlinks.
#
#   Bash 3.2 compatible (macOS /bin/bash): no ${var,,}, no mapfile, no readlink -f.
# USAGE:       wtf-state.sh fork-check <name>
#                prints "taken: <what>" for each collision; prints nothing when
#                the name is free. A collision is a local or remote-tracking
#                branch <name> or <prefix>/<name>, a branch <prefix>/<name>-<suffix>
#                (<suffix> matches app_branch_suffix_regex: the desktop app's form,
#                for example claude/<name>-ab12cd), or a worktree whose folder is
#                named <name> (under worktrees_dir of the main checkout, or
#                anywhere in `git worktree list`). Run it inside the repo or any
#                of its worktrees.
#              wtf-state.sh close-check <branch|path> [--into <ref>]
#                prints key: value lines: branch, worktree (path or -), dirty
#                (yes|no, - without a worktree), upstream (remote/branch or none),
#                ahead, default, merged (yes|no), merged-into. ahead counts commits
#                not on the upstream, or with no upstream not on the default
#                branch. merged is yes when the tip is on the default branch (the
#                local one or its remote-tracking copy) or on <ref>. A branch name
#                is looked up in the current repository; a path is a folder
#                inside a worktree.
#              wtf-state.sh cwd-kind [--detail] [dir]
#                prints one word for dir (default $PWD): work, home, main,
#                worktree or none. --detail adds the lines toplevel:,
#                main-checkout: and home-repo: (yes|no).
#              wtf-state.sh help
# EXIT:        fork-check   0 the name is free, 1 it is taken, 2 error or invalid name
#              close-check  0 clean and (merged, or pushed with nothing ahead),
#                           1 not safe to close, 2 unknown branch or path, bad --into
#              cwd-kind     0, or 2 on error
#              Every failure prints one line "wtf: <what>" on stderr.
# STATE:       none. Reads git state and the config files and writes nothing.
# -----------------------------------------------------------------------------

export GIT_OPTIONAL_LOCKS=0

# _wtf_state_dir PATH: print the physical folder that holds PATH's real file,
# following symlinks one hop at a time (no readlink -f).
_wtf_state_dir() {
  local src="$1" dir link hops=0
  while [ -h "$src" ]; do
    hops=$((hops + 1))
    [ "$hops" -le 40 ] || return 1
    dir=$(cd -P "$(dirname "$src")" 2>/dev/null && pwd) || return 1
    link=$(readlink "$src") || return 1
    case $link in
      /*) src=$link ;;
      *) src=$dir/$link ;;
    esac
  done
  (cd -P "$(dirname "$src")" 2>/dev/null && pwd)
}

_WTF_STATE_DIR=$(_wtf_state_dir "${BASH_SOURCE[0]}")
if [ -z "$_WTF_STATE_DIR" ] || [ ! -r "$_WTF_STATE_DIR/wtf-conf.sh" ] || [ ! -r "$_WTF_STATE_DIR/naming.sh" ]; then
  printf 'wtf: cannot find wtf-conf.sh and naming.sh next to %s\n' "${BASH_SOURCE[0]}" >&2
  if [ "${BASH_SOURCE[0]}" = "$0" ]; then exit 2; else return 2; fi
fi
# shellcheck source=wtf-conf.sh disable=SC1091
. "$_WTF_STATE_DIR/wtf-conf.sh"
# shellcheck source=naming.sh disable=SC1091
. "$_WTF_STATE_DIR/naming.sh"

_wtf_state_die() { printf 'wtf: %s\n' "$1" >&2; }

# _wtf_state_phys DIR: print DIR's physical absolute path.
_wtf_state_phys() { (cd -P "$1" 2>/dev/null && pwd -P); }

# _wtf_state_in_repo: succeed when the current directory is inside a git repository.
_wtf_state_in_repo() { git rev-parse --git-dir >/dev/null 2>&1; }

# _wtf_state_worktree_paths [GIT_ARGS...]: print the path of every worktree, one per line,
# the main one first.
_wtf_state_worktree_paths() {
  local line
  git "$@" worktree list --porcelain 2>/dev/null | while IFS= read -r line; do
    case $line in
      # A reader that stops early (head -n 1) closes the pipe: stop quietly, not with
      # a "write error: Broken pipe" line from printf.
      "worktree "*) printf '%s\n' "${line#worktree }" 2>/dev/null || break ;;
    esac
  done
}

# _wtf_state_default_branch GITARGS...: print the default branch name, or return 1.
# origin's HEAD target when known, else main or master when one exists.
_wtf_state_default_branch() {
  local remote head cand
  remote=$(wtf_conf_get default_remote) || return 2
  head=$(git "$@" symbolic-ref --quiet "refs/remotes/$remote/HEAD" 2>/dev/null) || head=""
  if [ -n "$head" ]; then
    printf '%s\n' "${head#refs/remotes/"$remote"/}"
    return 0
  fi
  for cand in main master; do
    if git "$@" show-ref --verify --quiet "refs/heads/$cand" 2>/dev/null \
      || git "$@" show-ref --verify --quiet "refs/remotes/$remote/$cand" 2>/dev/null; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

# ---------------------------------------------------------------- fork-check

_wtf_state_fork_check() {
  local name="${1-}" remote wd suffix_re main wt ref short r kind taken=0 shown=" " base
  local refs remotes ref_line wts line app_re
  [ "$#" -eq 1 ] || { _wtf_state_usage >&2; return 2; }
  wtf_check_name "$name" || return 2
  _wtf_state_in_repo || { _wtf_state_die "not inside a git repository"; return 2; }
  wd=$(wtf_conf_get worktrees_dir) || return 2
  suffix_re=$(wtf_conf_get app_branch_suffix_regex) || return 2
  remotes=$(git remote 2>/dev/null)
  app_re="/${name}-(${suffix_re})\$"

  # (a) and (b): branches. A remote-tracking ref is shown without its remote name
  # for matching, so origin/foo-ab12cd is the branch foo-ab12cd, not claude/foo-ab12cd.
  refs=$(git for-each-ref --format='%(refname)' refs/heads refs/remotes 2>/dev/null)
  while [ -n "$refs" ]; do
    ref_line=${refs%%$'\n'*}
    case $refs in *$'\n'*) refs=${refs#*$'\n'} ;; *) refs="" ;; esac
    case $ref_line in
      refs/heads/*) short=${ref_line#refs/heads/}; kind="local branch"; base=$short ;;
      refs/remotes/*)
        short=${ref_line#refs/remotes/}; kind="remote-tracking branch"
        base=$short
        for r in $remotes; do
          case $short in "$r"/*) base=${short#"$r"/}; break ;; esac
        done
        case $base in HEAD) continue ;; esac
        ;;
      *) continue ;;
    esac
    if [ "$base" = "$name" ] || [ "${base%/"$name"}" != "$base" ]; then
      printf 'taken: %s %s\n' "$kind" "$short"
      taken=1
    elif [[ $base =~ $app_re ]]; then
      printf 'taken: %s %s (the desktop app form <prefix>/<name>-<suffix>)\n' "$kind" "$short"
      taken=1
    fi
  done

  # (c): worktrees whose folder is named <name>.
  main=$(_wtf_state_worktree_paths | head -n 1)
  case $wd in
    /*) wt=$wd/$name ;;
    *) wt=$main/$wd/$name ;;
  esac
  if [ -n "$main" ] && [ -e "$wt" ]; then
    printf 'taken: worktree %s\n' "$wt"
    shown="$shown$wt "
    taken=1
  fi
  wts=$(_wtf_state_worktree_paths)
  while [ -n "$wts" ]; do
    line=${wts%%$'\n'*}
    case $wts in *$'\n'*) wts=${wts#*$'\n'} ;; *) wts="" ;; esac
    if [ "${line##*/}" = "$name" ]; then
      case $shown in
        *" $line "*) ;;
        *) printf 'taken: worktree %s\n' "$line"; shown="$shown$line "; taken=1 ;;
      esac
    fi
  done
  [ "$taken" -eq 0 ]
}

# --------------------------------------------------------------- close-check

_wtf_state_close_check() {
  local arg="" into="" rd="" branch wt="" dirty="-" upstream="none" ahead default="" merged=no
  local merged_into="-" remote up p path_in top ref_default rem_default
  while [ "$#" -gt 0 ]; do
    case $1 in
      --into)
        [ "$#" -ge 2 ] && [ -n "$2" ] || { _wtf_state_die "--into needs a ref"; return 2; }
        into=$2; shift 2 ;;
      -*) _wtf_state_die "close-check: unknown option $1"; return 2 ;;
      *)
        [ -z "$arg" ] || { _wtf_state_die "close-check: one branch or path only"; return 2; }
        arg=$1; shift ;;
    esac
  done
  [ -n "$arg" ] || { _wtf_state_usage >&2; return 2; }
  remote=$(wtf_conf_get default_remote) || return 2

  if _wtf_state_in_repo && git show-ref --verify --quiet "refs/heads/$arg" 2>/dev/null; then
    rd=$PWD
    branch=$arg
    # A branch checked out in a worktree: that worktree is the one to inspect.
    path_in=""
    plist=$(git worktree list --porcelain 2>/dev/null)
    while [ -n "$plist" ]; do
      p=${plist%%$'\n'*}
      case $plist in *$'\n'*) plist=${plist#*$'\n'} ;; *) plist="" ;; esac
      case $p in
        "worktree "*) path_in=${p#worktree } ;;
        "branch refs/heads/$branch") wt=$path_in ;;
      esac
    done
  elif [ -d "$arg" ]; then
    top=$(git -C "$arg" rev-parse --show-toplevel 2>/dev/null) \
      || { _wtf_state_die "not a git worktree: $arg"; return 2; }
    wt=$(_wtf_state_phys "$top")
    rd=$wt
    branch=$(git -C "$rd" symbolic-ref --quiet --short HEAD 2>/dev/null) \
      || { _wtf_state_die "no branch checked out in $arg (detached HEAD)"; return 2; }
  else
    _wtf_state_die "unknown branch or path: $arg"
    return 2
  fi

  if [ -n "$into" ]; then
    git -C "$rd" rev-parse --verify --quiet "$into^{commit}" >/dev/null 2>&1 \
      || { _wtf_state_die "bad --into ref: $into"; return 2; }
  fi

  if [ -n "$wt" ]; then
    if [ -n "$(git -C "$wt" status --porcelain 2>/dev/null)" ]; then dirty=yes; else dirty=no; fi
  fi

  up=$(git -C "$rd" rev-parse --abbrev-ref --symbolic-full-name "$branch@{upstream}" 2>/dev/null) || up=""
  [ -n "$up" ] && upstream=$up

  default=$(_wtf_state_default_branch -C "$rd") || default=""
  ref_default=""
  rem_default=""
  if [ -n "$default" ]; then
    git -C "$rd" show-ref --verify --quiet "refs/heads/$default" 2>/dev/null && ref_default="refs/heads/$default"
    git -C "$rd" show-ref --verify --quiet "refs/remotes/$remote/$default" 2>/dev/null && rem_default="refs/remotes/$remote/$default"
  fi

  if [ "$upstream" != none ]; then
    ahead=$(git -C "$rd" rev-list --count "$upstream..refs/heads/$branch" 2>/dev/null) || ahead="?"
  elif [ -n "$ref_default$rem_default" ]; then
    # shellcheck disable=SC2086
    ahead=$(git -C "$rd" rev-list --count "refs/heads/$branch" --not $ref_default $rem_default 2>/dev/null) || ahead="?"
  else
    ahead=$(git -C "$rd" rev-list --count "refs/heads/$branch" 2>/dev/null) || ahead="?"
  fi

  for ref in $ref_default $rem_default; do
    if git -C "$rd" merge-base --is-ancestor "refs/heads/$branch" "$ref" 2>/dev/null; then
      merged=yes
      merged_into=$default
      break
    fi
  done
  if [ "$merged" = no ] && [ -n "$into" ] \
    && git -C "$rd" merge-base --is-ancestor "refs/heads/$branch" "$into" 2>/dev/null; then
    merged=yes
    merged_into=$into
  fi

  printf 'branch: %s\n' "$branch"
  printf 'worktree: %s\n' "${wt:--}"
  printf 'dirty: %s\n' "$dirty"
  printf 'upstream: %s\n' "$upstream"
  printf 'ahead: %s\n' "$ahead"
  printf 'default: %s\n' "${default:--}"
  printf 'merged: %s\n' "$merged"
  printf 'merged-into: %s\n' "$merged_into"

  [ "$dirty" != yes ] || return 1
  [ "$merged" = yes ] && return 0
  [ "$upstream" != none ] && [ "$ahead" = 0 ] && return 0
  return 1
}

# ------------------------------------------------------------------ cwd-kind

_wtf_state_cwd_kind() {
  local detail=0 dir="" kind top="" gitdir common main="" home=no wr marker markers rest
  while [ "$#" -gt 0 ]; do
    case $1 in
      --detail) detail=1; shift ;;
      -*) _wtf_state_die "cwd-kind: unknown option $1"; return 2 ;;
      *)
        [ -z "$dir" ] || { _wtf_state_die "cwd-kind: one directory only"; return 2; }
        dir=$1; shift ;;
    esac
  done
  [ -n "$dir" ] || dir=$PWD
  [ -d "$dir" ] || { _wtf_state_die "not a directory: $dir"; return 2; }
  dir=$(_wtf_state_phys "$dir") || { _wtf_state_die "cannot enter $dir"; return 2; }

  if [ "$(git -C "$dir" rev-parse --is-inside-work-tree 2>/dev/null)" != true ]; then
    kind=none
    wr=$(wtf_work_root) || return 2
    wr=$(_wtf_state_phys "$wr") && [ "$dir" = "$wr" ] && kind=work
  else
    top=$(_wtf_state_phys "$(git -C "$dir" rev-parse --show-toplevel)")
    gitdir=$(cd -P "$dir" && cd -P "$(git rev-parse --absolute-git-dir)" && pwd -P)
    common=$(cd -P "$dir" && cd -P "$(git rev-parse --git-common-dir)" && pwd -P)
    main=$(_wtf_state_phys "$(_wtf_state_worktree_paths -C "$dir" | head -n 1)")
    markers=$(wtf_conf_list home_markers) || return 2
    rest=$markers
    while [ -n "$rest" ]; do
      marker=${rest%%$'\n'*}
      case $rest in *$'\n'*) rest=${rest#*$'\n'} ;; *) rest="" ;; esac
      [ -e "$main/$marker" ] && home=yes
    done
    if [ "$gitdir" != "$common" ]; then
      kind=worktree
    elif [ "$home" = yes ]; then
      kind=home
    else
      kind=main
    fi
  fi

  printf '%s\n' "$kind"
  if [ "$detail" -eq 1 ]; then
    printf 'toplevel: %s\n' "${top:--}"
    printf 'main-checkout: %s\n' "${main:--}"
    printf 'home-repo: %s\n' "$home"
  fi
  return 0
}

# ---------------------------------------------------------------------- CLI

_wtf_state_usage() {
  local me="${0##*/}"
  printf 'usage: %s fork-check <name>\n' "$me"
  printf '       %s close-check <branch|path> [--into <ref>]\n' "$me"
  printf '       %s cwd-kind [--detail] [dir]\n' "$me"
  printf 'Read-only: never writes, never fetches. See the header of this script for exit codes.\n'
}

_wtf_state_main() {
  local cmd="${1-}"
  [ "$#" -eq 0 ] || shift
  case $cmd in
    fork-check)  _wtf_state_fork_check "$@" ;;
    close-check) _wtf_state_close_check "$@" ;;
    cwd-kind)    _wtf_state_cwd_kind "$@" ;;
    -h|--help|help) _wtf_state_usage ;;
    *) _wtf_state_usage >&2; return 2 ;;
  esac
}

# Run as a command only when executed, never when sourced.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  _wtf_state_main "$@"
  exit $?
fi
