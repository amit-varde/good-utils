#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        plugins/gu-wtf/scripts/statusline.sh
# DESCRIPTION: A Claude Code status line command. Claude Code runs it on every
#   status update and passes the session as one JSON object on stdin; it prints
#   one line:
#
#     [Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s | 5h limit 18%
#
#   model name, session cost in US dollars, a context-window bar and its
#   percentage, elapsed session time, and the 5-hour rate-limit percentage.
#
#   Fields read (Claude Code status line documentation):
#     model.display_name                       string
#     cost.total_cost_usd                      number, US dollars
#     cost.total_duration_ms                   number, milliseconds
#     context_window.used_percentage           number 0-100, null early in a session
#     rate_limits.five_hour.used_percentage    number 0-100, absent except for
#                                              claude.ai subscribers after the
#                                              first API response
#   A missing, null or non-numeric field shows its default: "?" for the model,
#   0.00 for the cost, 0m 0s for the time, 0% for the bar. The "| 5h limit N%"
#   part appears only when the limit is present and numeric.
#
#   Formatting rules:
#     - cost: two decimals, half up, from the digits of the JSON text (a value
#       such as 1.5e-05 is formatted by printf); a negative cost shows 0.00
#     - context: the percentage is truncated to an integer and clamped to 0..100;
#       the bar has statusline_bar_width blocks, of which percentage * width / 100
#       (rounded down) are "▓" and the rest "░"
#     - time: whole minutes and the remaining whole seconds, from milliseconds
#     - limit: truncated to an integer and clamped to 0..100
#     - control characters are removed from the model name
#
#   All field values come from ONE `hook-json.sh fields` call, found next to
#   this script (the installer copies both files into one folder; a symlink to
#   this script is followed, one hop at a time, with no readlink -f). That call
#   is the only python3 start of a run. There is no jq dependency.
#
#   statusline_bar_width (config/wtf.yaml, 1 to 40, shipped 10) is read with
#   `wtf-conf.sh get` when wtf-conf.sh sits next to this script; without it, or
#   with any failure or out-of-range answer, the width is 10. A bad config can
#   never break the line.
#
#   This script sources nothing. Sourcing it defines functions only and prints
#   nothing.
#
#   Bash 3.2 compatible (macOS /bin/bash): no mapfile, no ${var,,}, no
#   readlink -f. LC_ALL is set to C so printf and the string tests behave the
#   same in every locale.
# USAGE:       statusline.sh < session.json
#              In ~/.claude/settings.json:
#                "statusLine": {"type": "command", "command": "/path/to/statusline.sh"}
# EXIT:        0 always. Unreadable or non-object input, a missing hook-json.sh
#              and a missing python3 all print "[?]" and exit 0, so Claude Code
#              never shows an error for the status line.
# OUTPUT:      exactly one line on stdout. Nothing on stderr.
# ENV:         GU_WTF_CONFIG, CLAUDE_PLUGIN_DATA  config lookup, see wtf-conf.sh
#              GU_WTF_PYTHON_CANDIDATES           python3 lookup, see hook-json.sh
# STATE:       none. Reads stdin and the config files; writes nothing.
# -----------------------------------------------------------------------------

# _sl_dir: print the physical directory of this script, following symlinks one
# hop at a time. Returns 1 when it cannot be worked out.
_sl_dir() {
  local src="${BASH_SOURCE[0]}" dir link hops=0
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

# _sl_int VALUE: set _SL_N to the integer part of the decimal text VALUE, capped
# at 999999999999. Return 1, with _SL_N=0, when VALUE is not a plain decimal
# number (empty, true, 1e5, Infinity, ...).
_sl_int() {
  local v=$1 neg=0
  _SL_N=0
  case $v in
    -*) neg=1; v=${v#-} ;;
  esac
  v=${v%%.*}
  case $v in
    ""|*[!0-9]*) return 1 ;;
  esac
  case $1 in
    *[eE]*) return 1 ;;
  esac
  if [ "${#v}" -gt 12 ]; then
    _SL_N=999999999999
  else
    _SL_N=$((10#$v))
  fi
  [ "$neg" -eq 1 ] && _SL_N=$((0 - _SL_N))
  return 0
}

# _sl_clamp N MIN MAX: print N limited to MIN..MAX.
_sl_clamp() {
  local n=$1
  [ "$n" -lt "$2" ] && n=$2
  [ "$n" -gt "$3" ] && n=$3
  printf '%s' "$n"
}

# _sl_cost VALUE: print VALUE (dollars) with two decimals, rounded half up.
_sl_cost() {
  local v=$1 ip fp cents out
  case $v in
    -*|"") printf '0.00'; return 0 ;;
    *[eE]*)
      out=$(printf '%.2f' "$v" 2>/dev/null)
      case $out in
        ""|*[!0-9.]*|.*|*.|*.*.*) printf '0.00' ;;
        *) printf '%s' "$out" ;;
      esac
      return 0
      ;;
  esac
  ip=${v%%.*}
  case $v in
    *.*) fp=${v#*.} ;;
    *) fp="" ;;
  esac
  case $ip$fp in
    ""|*[!0-9]*) printf '0.00'; return 0 ;;
  esac
  [ -n "$ip" ] || ip=0
  if [ "${#ip}" -gt 12 ]; then
    printf '999999999999.99'
    return 0
  fi
  fp="${fp}000"
  cents=$((10#$ip * 100 + 10#${fp:0:2}))
  case ${fp:2:1} in
    [5-9]) cents=$((cents + 1)) ;;
  esac
  ip=$((cents / 100))
  fp=$((cents % 100))
  [ "$fp" -lt 10 ] && fp="0$fp"
  printf '%s.%s' "$ip" "$fp"
}

# _sl_width: print the context bar width.
_sl_width() {
  local dir=$1 w
  if [ -n "$dir" ] && [ -f "$dir/wtf-conf.sh" ]; then
    w=$("${BASH:-bash}" "$dir/wtf-conf.sh" get statusline_bar_width 2>/dev/null </dev/null)
    case $w in
      ""|*[!0-9]*) ;;
      *)
        if [ "${#w}" -le 3 ] && [ "$((10#$w))" -ge 1 ] && [ "$((10#$w))" -le 40 ]; then
          printf '%s' "$((10#$w))"
          return 0
        fi
        ;;
    esac
  fi
  printf '10'
}

# _sl_main: print the status line. Returns 1 when it cannot (the caller prints [?]).
_sl_main() {
  local dir vals rc model cost ms pct limit rest
  local width filled bar i mins secs line
  dir=$(_sl_dir) || return 1
  [ -f "$dir/hook-json.sh" ] || return 1
  vals=$("${BASH:-bash}" "$dir/hook-json.sh" fields \
    model.display_name cost.total_cost_usd cost.total_duration_ms \
    context_window.used_percentage rate_limits.five_hour.used_percentage 2>/dev/null; rc=$?
    printf x; exit "$rc")
  rc=$?
  vals=${vals%x}
  [ "$rc" -eq 0 ] || return 1
  rest=$vals
  model=${rest%%$'\n'*}; rest=${rest#*$'\n'}
  cost=${rest%%$'\n'*}; rest=${rest#*$'\n'}
  ms=${rest%%$'\n'*}; rest=${rest#*$'\n'}
  pct=${rest%%$'\n'*}; rest=${rest#*$'\n'}
  limit=${rest%%$'\n'*}

  model=${model//[[:cntrl:]]/}
  [ -n "$model" ] || model="?"

  _sl_int "$ms" || _SL_N=0
  ms=$(_sl_clamp "$_SL_N" 0 999999999999)
  mins=$((ms / 60000))
  secs=$(((ms % 60000) / 1000))

  _sl_int "$pct" || _SL_N=0
  pct=$(_sl_clamp "$_SL_N" 0 100)
  width=$(_sl_width "$dir")
  filled=$((pct * width / 100))
  bar=""
  i=1
  while [ "$i" -le "$width" ]; do
    if [ "$i" -le "$filled" ]; then bar="${bar}▓"; else bar="${bar}░"; fi
    i=$((i + 1))
  done

  line="[$model] \$$(_sl_cost "$cost") | ctx $bar ${pct}% | ${mins}m ${secs}s"
  if _sl_int "$limit"; then
    line="$line | 5h limit $(_sl_clamp "$_SL_N" 0 100)%"
  fi
  printf '%s\n' "$line"
}

# Run as a command only when executed, never when sourced.
if [ "${BASH_SOURCE[0]-}" = "$0" ]; then
  export LC_ALL=C
  _sl_main 2>/dev/null || printf '[?]\n'
  exit 0
fi
