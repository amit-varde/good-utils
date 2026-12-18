#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        plugins/gu/hooks/session-start.sh
# DESCRIPTION: SessionStart hook (matcher "startup"). Tells Claude, as injected
#   context, to run /gu:start before anything else, and says what kind of
#   folder the session started in so the skill does not have to rediscover it:
#     work      the work folder itself ($WORK, else work_root), not a repository
#     home      the main checkout of a home repo (one with a home_markers file)
#     main      the main checkout of an ordinary repository
#     worktree  a linked worktree; when its main checkout is a home repo the
#               context adds a warning, because home repos use short-lived
#               branches in place and never get worktrees
#     none      anything else, and any input that is not a JSON object
#   The folder is the "cwd" of the hook input. A JSON object without "cwd" falls
#   back to the folder the hook runs in ($PWD). Input that is not a JSON object
#   (garbage, empty) is kind none and is never guessed at.
#
#   The kind comes from wtf-state.sh cwd-kind --detail, so the hook and the
#   skills share one implementation. The output is the JSON that hook-json.sh
#   builds. Without a usable python3 the same text is printed as plain stdout,
#   which Claude Code also injects as context; the text is fixed ASCII, so it
#   needs no escaping.
#
#   The hint can be turned off: session_start_hint: off in the config prints
#   nothing at all and exits 0 (see config/wtf.yaml). Any other value, and a
#   config that cannot be read, leave it on: a hook must never stop a session.
#
#   Bash 3.2 compatible (macOS /bin/bash): no mapfile, no ${var,,}, no
#   readlink -f, no here-strings.
# INPUT:       JSON on stdin, for example {"hook_event_name":"SessionStart","cwd":"/p"}
# EXIT:        0 always: a session must start whatever this hook finds.
# OUTPUT:      stdout: nothing when session_start_hint is off, else
#              {"hookSpecificOutput":{"hookEventName":"SessionStart",
#              "additionalContext":"..."}} on one line, or the plain text.
#              stderr: nothing.
# STATE:       none. Reads git state and the config files and writes nothing.
# FAILURE MODES: a missing helper script, an unreadable config, a cwd that is
#   not a directory, a repository git cannot read, or no python3 each leave kind
#   none or plain text; none stops the session. There is nothing to recover and
#   nothing is left behind, so a kill at any point is harmless.
# -----------------------------------------------------------------------------

set -u

# _ss_dir: the physical folder of this script.
_ss_dir() {
  (cd -P "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)
}

# _ss_hint_on SCRIPTS_DIR: succeed unless session_start_hint is exactly "off".
# Fail open: no reader, an unreadable config or a bad value all mean on.
_ss_hint_on() {
  local v
  [ -n "$1" ] && [ -r "$1/wtf-conf.sh" ] || return 0
  v=$(bash "$1/wtf-conf.sh" get session_start_hint 2>/dev/null </dev/null) || return 0
  [ "$v" != off ]
}

# _ss_text KIND HOME_REPO: print the context text for KIND (fixed ASCII).
_ss_text() {
  local kind="$1" home="$2" what
  case $kind in
    work) what="the work folder, which is not a repository. /gu:start will ask which repository to work in." ;;
    home) what="the main checkout of a home repo. Home repos use short-lived branches in place, not worktrees." ;;
    main) what="the main checkout of a repository. Building starts in a worktree named after the session." ;;
    worktree) what="a linked worktree." ;;
    *) what="a folder that is neither the work folder nor inside a git repository. /gu:start will ask where to work." ;;
  esac
  printf 'gu: before anything else in this session, run /gu:start (alias /gu:plan). '
  printf 'It names the session once and keeps the session, its worktree and its branch on that one name. '
  printf 'Folder kind: %s. This session started in %s' "$kind" "$what"
  if [ "$kind" = worktree ] && [ "$home" = yes ]; then
    printf ' WARNING: the main checkout of this worktree is a home repo. Home repos use short-lived branches, not worktrees; tell the user before building here.'
  fi
  printf '\n'
}

_ss_main() {
  local dir scripts input_ok=1 cwd="" rc kind=none home=no detail text
  dir=$(_ss_dir) || dir=""
  scripts=${dir:+$dir/../scripts}
  _ss_hint_on "$scripts" || return 0

  # shellcheck source=../scripts/hook-json.sh disable=SC1091
  if [ -n "$scripts" ] && [ -r "$scripts/hook-json.sh" ]; then
    . "$scripts/hook-json.sh"
  else
    # No reader: nothing can be parsed, so say what is known and stop.
    printf '%s\n' "$(_ss_text none no)"
    return 0
  fi

  hj_read
  hj_valid
  rc=$?
  # 0 an object; 1 not an object; 3 no python3, in which case nothing can be
  # parsed and $PWD is the only folder known.
  case $rc in
    0) cwd=$(hj_get cwd) || cwd=""; [ -n "$cwd" ] || cwd=$PWD ;;
    3) cwd=$PWD ;;
    *) input_ok=0 ;;
  esac

  if [ "$input_ok" -eq 1 ] && [ -n "$cwd" ] && [ -r "$scripts/wtf-state.sh" ]; then
    case $cwd in -*) cwd=./$cwd ;; esac
    detail=$(bash "$scripts/wtf-state.sh" cwd-kind --detail "$cwd" 2>/dev/null) || detail=""
    kind=${detail%%$'\n'*}
    case $kind in
      work|home|main|worktree|none) ;;
      *) kind=none ;;
    esac
    case $detail in
      *$'\nhome-repo: yes'*) home=yes ;;
    esac
  fi

  text=$(_ss_text "$kind" "$home")
  if ! hj_context SessionStart "$text" 2>/dev/null; then
    printf '%s\n' "$text"
  fi
  return 0
}

_ss_main
exit 0
