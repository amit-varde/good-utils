#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        plugins/gu-wtf/scripts/hook-json.sh
# DESCRIPTION: The one place that finds a working python3 and reads the JSON a
#   Claude Code hook receives on stdin (an object such as
#   {"hook_event_name":"WorktreeCreate","name":"x","cwd":"/p"}), and the one
#   place that builds the JSON a hook prints. There is no jq dependency and no
#   hand-made JSON anywhere else in the plugin.
#
#   Finding python3: the candidates are /usr/bin/python3 first, then every
#   python3 found by walking the entries of $PATH in order. A repeated path, a
#   file that is not executable, and a relative or empty $PATH entry (which
#   would run a program from the current directory) are skipped. A candidate is
#   usable only when `"$cand" -I -c "import json"` exits 0, because the
#   /usr/bin/python3 of a Mac without the command line tools is a stub that
#   fails. The first usable one wins and is cached in HJ_PYTHON for the
#   process.
#
#   Data reaches python through stdin, argv or the environment, never by being
#   pasted into the python source, and nothing from the input is evaluated. The
#   dotted paths of `fields` travel as argv.
#
#   Bash 3.2 compatible (macOS /bin/bash): no mapfile, no ${var,,}, no
#   readlink -f.
# USAGE:       hook-json.sh python                 print the path of python3
#              hook-json.sh get KEY                print top-level KEY of the JSON object on stdin
#              hook-json.sh valid                  succeed when stdin is a JSON object
#              hook-json.sh fields PATH...         print the value at each dotted PATH, one line each
#              hook-json.sh quote TEXT             print TEXT as a JSON string literal
#              hook-json.sh context EVENT TEXT     print a hookSpecificOutput JSON line
#              . hook-json.sh                      define the functions below
#   Functions (set GU_WTF_PYTHON_CANDIDATES only in tests):
#              hj_python                  print the python3 path
#              hj_read                    read all of stdin into HJ_INPUT
#              hj_valid                   0 when HJ_INPUT is a JSON object
#              hj_get KEY                 print the value of top-level KEY in HJ_INPUT
#              hj_fields PATH...          print the value at each dotted PATH in HJ_INPUT, one line each
#              hj_quote TEXT              print TEXT as a JSON string literal
#              hj_context EVENT TEXT      print {"hookSpecificOutput":{"hookEventName":EVENT,"additionalContext":TEXT}}
# ENV:         GU_WTF_PYTHON_CANDIDATES  colon-separated list that REPLACES the
#              default candidate list; empty means "no candidate". For tests.
# EXIT:        0 success
#              1 get: the key is missing, null, an object or an array, or the
#                input is not a JSON object; valid: it is not an object;
#                fields: the input is not a JSON object (one empty line per
#                PATH is still printed)
#              2 usage error
#              3 no usable python3 (distinct, so a hook can fail closed on it).
#                Functions return 3 as well, except hj_python, which returns 1.
# OUTPUT:      get prints a string as-is and a number or boolean as JSON text,
#              followed by one newline. A failure prints nothing on stdout.
#              fields prints exactly one line per PATH, in order: a string
#              as-is (a newline, carriage return or CRLF inside it becomes one
#              space, so the one-line-per-path contract holds), a number or
#              boolean as JSON text, and an EMPTY line when the path is
#              missing, null, an object or an array, or when an intermediate
#              step is not an object. A PATH is dotted keys such as
#              rate_limits.five_hour.used_percentage; a key that itself holds a
#              dot cannot be named. fields starts python3 once per call, with no
#              separate probe: the first candidate that runs the program wins
#              (see "Finding python3"); get, valid, quote and context probe.
#              No usable python3 prints "wtf: no usable python3 (looked at: ...)"
#              on stderr.
# STATE:       none. Reads no files and writes none. Sourcing it prints nothing
#              and changes no shell option; it sets HJ_INPUT and HJ_PYTHON only
#              when the functions run.
# -----------------------------------------------------------------------------

# Python source, one program per job. Each reads its data from stdin or the
# environment (HJ_KEY, HJ_TEXT, HJ_EVENT) and never from its own text.
_HJ_PY_GET='
import json, os, sys

def refuse(name):
    raise ValueError(name)

try:
    text = sys.stdin.buffer.read().decode("utf-8")
    data = json.loads(text, parse_constant=refuse)
    key = os.environb[b"HJ_KEY"].decode("utf-8", "replace")
    if not isinstance(data, dict) or key not in data:
        sys.exit(1)
    value = data[key]
    if value is None or isinstance(value, (dict, list)):
        sys.exit(1)
    out = value if isinstance(value, str) else json.dumps(value)
    sys.stdout.buffer.write((out + "\n").encode("utf-8", "replace"))
except SystemExit:
    raise
except BaseException:
    sys.exit(1)
'

# Exit codes of the fields program: 0 printed, 10 input is not a JSON object.
# Anything else (a python3 that cannot run it, such as the Mac stub) makes the
# caller try the next candidate.
_HJ_PY_FIELDS='
import json, sys

def refuse(name):
    raise ValueError(name)

try:
    data = json.loads(sys.stdin.buffer.read().decode("utf-8"), parse_constant=refuse)
except BaseException:
    sys.exit(10)
if not isinstance(data, dict):
    sys.exit(10)

lines = []
for path in sys.argv[1:]:
    cur = data
    for part in path.split("."):
        if isinstance(cur, dict) and part in cur:
            cur = cur[part]
        else:
            cur = None
            break
    if isinstance(cur, str):
        text = cur.replace("\r\n", " ").replace("\r", " ").replace("\n", " ")
    elif isinstance(cur, (bool, int, float)):
        text = json.dumps(cur)
    else:
        text = ""
    lines.append(text)
sys.stdout.buffer.write(("".join(t + "\n" for t in lines)).encode("utf-8", "replace"))
'

_HJ_PY_VALID='
import json, sys

def refuse(name):
    raise ValueError(name)

try:
    data = json.loads(sys.stdin.buffer.read().decode("utf-8"), parse_constant=refuse)
except BaseException:
    sys.exit(1)
sys.exit(0 if isinstance(data, dict) else 1)
'

_HJ_PY_QUOTE='
import json, os, sys

text = os.environb.get(b"HJ_TEXT", b"").decode("utf-8", "replace")
sys.stdout.buffer.write((json.dumps(text, ensure_ascii=False) + "\n").encode("utf-8", "replace"))
'

_HJ_PY_CONTEXT='
import json, os, sys

event = os.environb.get(b"HJ_EVENT", b"").decode("utf-8", "replace")
text = os.environb.get(b"HJ_TEXT", b"").decode("utf-8", "replace")
doc = {"hookSpecificOutput": {"hookEventName": event, "additionalContext": text}}
out = json.dumps(doc, ensure_ascii=False, separators=(",", ":"))
sys.stdout.buffer.write((out + "\n").encode("utf-8", "replace"))
'

# _hj_usable CANDIDATE: succeed when CANDIDATE is an executable file that can
# import json under isolated mode.
_hj_usable() {
  [ -f "$1" ] && [ -x "$1" ] || return 1
  "$1" -I -c "import json" >/dev/null 2>&1
}

# _hj_split STR: set the array _HJ_PARTS to the colon-separated parts of STR. A
# here-string would do it in one line, but bash 3.2 writes a here-string to a temp
# file, which fails when TMPDIR is not writable, so the split is done by hand.
_hj_split() {
  local rest=$1
  _HJ_PARTS=()
  while :; do
    case $rest in
      *:*) _HJ_PARTS=(${_HJ_PARTS[@]+"${_HJ_PARTS[@]}"} "${rest%%:*}"); rest=${rest#*:} ;;
      *) _HJ_PARTS=(${_HJ_PARTS[@]+"${_HJ_PARTS[@]}"} "$rest"); break ;;
    esac
  done
}

# _hj_candidates: set the array _HJ_LIST to the candidate python3 paths, in the
# order they are tried.
_hj_candidates() {
  local dir
  local -a list=()
  if [ -n "${GU_WTF_PYTHON_CANDIDATES+x}" ]; then
    _hj_split "$GU_WTF_PYTHON_CANDIDATES"
    list=(${_HJ_PARTS[@]+"${_HJ_PARTS[@]}"})
  else
    _hj_split "$PATH"
    list=(/usr/bin/python3)
    for dir in ${_HJ_PARTS[@]+"${_HJ_PARTS[@]}"}; do
      case $dir in
        /*) list=("${list[@]}" "$dir/python3") ;;
      esac
    done
  fi
  _HJ_LIST=(${list[@]+"${list[@]}"})
}

# _hj_find: set HJ_PYTHON to the first usable python3 in the current shell, so
# the cache survives (a $(...) would lose it). Prints the reason on stderr and
# returns 1 when there is none.
_hj_find() {
  [ -n "${HJ_PYTHON-}" ] && return 0
  local cand seen=":" looked=""
  _hj_candidates
  for cand in ${_HJ_LIST[@]+"${_HJ_LIST[@]}"}; do
    [ -n "$cand" ] || continue
    case $seen in
      *":$cand:"*) continue ;;
    esac
    seen="$seen$cand:"
    looked="${looked:+$looked, }$cand"
    if _hj_usable "$cand"; then
      HJ_PYTHON=$cand
      return 0
    fi
  done
  printf 'wtf: no usable python3 (looked at: %s)\n' "${looked:-nothing}" >&2
  return 1
}

# hj_python: print the path of the first usable python3 (cached in HJ_PYTHON).
# Print the reason on stderr and return 1 when there is none.
hj_python() {
  _hj_find || return 1
  printf '%s\n' "$HJ_PYTHON"
}

# hj_read: read all of stdin into HJ_INPUT. Trailing newlines are dropped.
hj_read() {
  HJ_INPUT=$(cat)
  return 0
}

# hj_valid: 0 when HJ_INPUT is a JSON object, 1 when it is not, 3 without python3.
hj_valid() {
  _hj_find || return 3
  printf '%s' "${HJ_INPUT-}" | "$HJ_PYTHON" -I -c "$_HJ_PY_VALID"
}

# hj_get KEY: print the top-level value of KEY in HJ_INPUT. 1 and nothing on
# stdout when it is missing, null, an object, an array, or HJ_INPUT is not a
# JSON object; 2 without a key; 3 without python3.
hj_get() {
  [ "$#" -eq 1 ] || return 2
  _hj_find || return 3
  printf '%s' "${HJ_INPUT-}" | HJ_KEY=$1 "$HJ_PYTHON" -I -c "$_HJ_PY_GET"
}

# _hj_fields_try CAND PATH...: run the fields program once with CAND on HJ_INPUT.
# Sets _HJ_OUT to its stdout (trailing newlines kept) and returns python's exit
# status: 0 printed, 10 input is not a JSON object, anything else means CAND
# could not run the program.
_hj_fields_try() {
  local cand=$1 rc
  shift
  _HJ_OUT=$(printf '%s' "${HJ_INPUT-}" | "$cand" -I -c "$_HJ_PY_FIELDS" "$@" 2>/dev/null; rc=$?; printf x; exit "$rc")
  rc=$?
  _HJ_OUT=${_HJ_OUT%x}
  return "$rc"
}

# _hj_blank_lines N: print N empty lines.
_hj_blank_lines() {
  local i=0
  while [ "$i" -lt "$1" ]; do
    printf '\n'
    i=$((i + 1))
  done
}

# hj_fields PATH...: print the value at each dotted PATH of HJ_INPUT, one line
# per PATH (see the header). Returns 1, after printing one empty line per PATH,
# when HJ_INPUT is not a JSON object; 2 without a PATH; 3 without python3.
# One python3 start: the program is run with the cached or first runnable
# candidate and no probe precedes it.
hj_fields() {
  [ "$#" -ge 1 ] || return 2
  local cand rc seen=":" looked=""
  if [ -n "${HJ_PYTHON-}" ]; then
    _hj_fields_try "$HJ_PYTHON" "$@"; rc=$?
    case $rc in
      0) printf '%s' "$_HJ_OUT"; return 0 ;;
      10) _hj_blank_lines "$#"; return 1 ;;
    esac
    HJ_PYTHON=""
  fi
  _hj_candidates
  for cand in ${_HJ_LIST[@]+"${_HJ_LIST[@]}"}; do
    [ -n "$cand" ] || continue
    case $seen in
      *":$cand:"*) continue ;;
    esac
    seen="$seen$cand:"
    looked="${looked:+$looked, }$cand"
    { [ -f "$cand" ] && [ -x "$cand" ]; } || continue
    _hj_fields_try "$cand" "$@"; rc=$?
    case $rc in
      0) HJ_PYTHON=$cand; printf '%s' "$_HJ_OUT"; return 0 ;;
      10) HJ_PYTHON=$cand; _hj_blank_lines "$#"; return 1 ;;
    esac
  done
  printf 'wtf: no usable python3 (looked at: %s)\n' "${looked:-nothing}" >&2
  return 3
}

# hj_quote TEXT: print TEXT as a JSON string literal.
hj_quote() {
  [ "$#" -eq 1 ] || return 2
  _hj_find || return 3
  HJ_TEXT=$1 "$HJ_PYTHON" -I -c "$_HJ_PY_QUOTE"
}

# hj_context EVENT TEXT: print the one-line hook output that injects TEXT.
hj_context() {
  [ "$#" -eq 2 ] || return 2
  _hj_find || return 3
  HJ_EVENT=$1 HJ_TEXT=$2 "$HJ_PYTHON" -I -c "$_HJ_PY_CONTEXT"
}

_hj_usage() {
  local me="${0##*/}"
  printf 'usage: %s python\n' "$me"
  printf '       %s get KEY               (JSON object on stdin)\n' "$me"
  printf '       %s valid                 (JSON object on stdin)\n' "$me"
  printf '       %s fields PATH...        (JSON object on stdin; one line per dotted PATH)\n' "$me"
  printf '       %s quote TEXT\n' "$me"
  printf '       %s context EVENT TEXT\n' "$me"
  printf 'exit: 0 ok, 1 not found or not valid, 2 usage error, 3 no usable python3\n'
}

_hj_main() {
  local rc
  case "${1-}" in
    python)
      [ "$#" -eq 1 ] || { _hj_usage >&2; return 2; }
      hj_python || return 3
      ;;
    get)
      [ "$#" -eq 2 ] || { _hj_usage >&2; return 2; }
      hj_read
      hj_get "$2"
      ;;
    valid)
      [ "$#" -eq 1 ] || { _hj_usage >&2; return 2; }
      hj_read
      hj_valid
      ;;
    fields)
      [ "$#" -ge 2 ] || { _hj_usage >&2; return 2; }
      shift
      hj_read
      hj_fields "$@"
      ;;
    quote)
      [ "$#" -eq 2 ] || { _hj_usage >&2; return 2; }
      hj_quote "$2"
      ;;
    context)
      [ "$#" -eq 3 ] || { _hj_usage >&2; return 2; }
      hj_context "$2" "$3"
      ;;
    -h|--help|help) _hj_usage ;;
    *) _hj_usage >&2; return 2 ;;
  esac
  rc=$?
  return "$rc"
}

# Run as a command only when executed, never when sourced.
if [ "${BASH_SOURCE[0]-}" = "$0" ]; then
  _hj_main "$@"
  exit $?
fi
