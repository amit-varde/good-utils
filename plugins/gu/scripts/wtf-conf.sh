#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        plugins/gu/scripts/wtf-conf.sh
# DESCRIPTION: The one reader of the session configuration (config/wtf.yaml). A
#   plugin install copies the plugin folder alone, so the plugin carries its own
#   reader of a strict YAML subset instead of using a library from the repo.
#
#   Accepted, and nothing else: "key: value" (bare, 'single' or "double"
#   quoted; on a bare value, whitespace followed by # starts a comment),
#   "key:" followed by "  - item" lines (a list), blank lines and # comments.
#   Everything else is an error reported as "file:line: reason": tabs, nested
#   maps, flow [] {}, block scalars, a duplicate key, an unknown key, an empty
#   value, a list item under a scalar. Allowed keys: work_root, worktrees_dir,
#   home_markers (the only list), default_remote, fetch_timeout_seconds,
#   max_fan_out (both positive integers), session_start_hint (on or off),
#   implement_title_prefix (text),
#   statusline_bar_width (a positive integer, at most 40) and
#   app_branch_suffix_regex (a valid extended regular expression).
#
#   Lookup, per key, first file that defines the key wins:
#     1. $GU_WTF_CONFIG       when set and non-empty; it must be a readable file
#     2. ${CLAUDE_PLUGIN_DATA}/wtf.yaml   when that variable is set and the file exists
#     3. config/wtf.yaml next to this script (found through any symlinks)
#   Every file in the chain is fully validated whenever any key is read, so a
#   mistake in a file that a key would not even come from still stops the run.
#
#   Bash 3.2 compatible (macOS /bin/bash): no associative arrays, no mapfile,
#   no ${var,,}, no readlink -f.
# USAGE:       wtf-conf.sh get KEY      print a scalar (a leading ~/ becomes $HOME/)
#              wtf-conf.sh list KEY     print a list, one item per line
#              wtf-conf.sh files        print the files in use, highest priority first
#              wtf-conf.sh work-root    print $WORK when set, else work_root
#              wtf-conf.sh check        validate every file in the chain
#              . wtf-conf.sh            define wtf_conf_files, wtf_conf_get,
#                                       wtf_conf_list and wtf_work_root
# EXIT:        0 success
#              1 a failure: invalid or unreadable config, unknown key, key not
#                defined in any file (each prints one line "wtf: <what>" on stderr)
#              2 usage error
# OUTPUT:      the requested value on stdout; failures on stderr.
# STATE:       none. Reads the files named above and writes none. Sourcing it
#              prints nothing and changes no shell option. Nothing is cached, so
#              an edited file takes effect on the next call.
# -----------------------------------------------------------------------------

# The ten keys and their shape: S is a scalar, L is a list.
_wtf_conf_kind() { # KEY: set _WTF_KIND to S or L; return 1 for an unknown key
  case "${1-}" in
    work_root|worktrees_dir|default_remote|fetch_timeout_seconds|app_branch_suffix_regex|max_fan_out|session_start_hint|statusline_bar_width|implement_title_prefix)
      _WTF_KIND=S ;;
    home_markers) _WTF_KIND=L ;;
    *) _WTF_KIND=""; return 1 ;;
  esac
}

# _wtf_conf_dir PATH: print the physical directory that holds PATH's real file,
# following symlinks one hop at a time (no readlink -f, absent on macOS bash 3.2
# systems without GNU tools).
_wtf_conf_dir() {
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

_WTF_CONF_DIR=$(_wtf_conf_dir "${BASH_SOURCE[0]}")

# _wtf_conf_value RAW: parse one value (bare, 'single' or "double" quoted, with an
# optional trailing comment). Sets _WTF_VAL; on a syntax error sets _WTF_ERR and
# returns 1. RAW has no leading whitespace. An empty or comment-only RAW gives an
# empty _WTF_VAL, and the caller decides whether that is allowed.
_wtf_conf_value() {
  local raw="$1" rest c n out="" first
  _WTF_VAL=""
  _WTF_ERR=""
  first=${raw:0:1}
  case $first in
    ""|"#") return 0 ;;
    "'")
      rest=${raw:1}
      while :; do
        case $rest in
          *"'"*) ;;
          *) _WTF_ERR="unterminated single quote"; return 1 ;;
        esac
        out=$out${rest%%"'"*}
        rest=${rest#*"'"}
        if [ "${rest:0:1}" = "'" ]; then out=$out"'"; rest=${rest:1}; else break; fi
      done
      ;;
    '"')
      rest=${raw:1}
      while :; do
        [ -n "$rest" ] || { _WTF_ERR="unterminated double quote"; return 1; }
        c=${rest:0:1}
        rest=${rest:1}
        case $c in
          '"') break ;;
          "\\")
            n=${rest:0:1}
            case $n in
              '"'|"\\") out=$out$n; rest=${rest:1} ;;
              *) _WTF_ERR="unsupported escape in double quotes (only \\\" and \\\\)"; return 1 ;;
            esac
            ;;
          *) out=$out$c ;;
        esac
      done
      ;;
    "["|"{") _WTF_ERR="flow collections ([] and {}) are not supported"; return 1 ;;
    "|"|">") _WTF_ERR="block scalars are not supported"; return 1 ;;
    "&"|"*"|"!"|"%"|"@"|'`') _WTF_ERR="unsupported YAML syntax '$first'"; return 1 ;;
    *)
      out=${raw%%[[:space:]]#*}
      out=${out%"${out##*[![:space:]]}"}
      case $out in
        *": "*|*:) _WTF_ERR="nested maps are not supported"; return 1 ;;
      esac
      _WTF_VAL=$out
      return 0
      ;;
  esac
  # Quoted: only whitespace and a comment may follow the closing quote.
  if [ -n "$rest" ]; then
    case ${rest:0:1} in
      [[:space:]]) ;;
      *) _WTF_ERR="unexpected text after the closing quote"; return 1 ;;
    esac
    rest=${rest#"${rest%%[![:space:]]*}"}
    case $rest in
      ""|"#"*) ;;
      *) _WTF_ERR="unexpected text after the closing quote"; return 1 ;;
    esac
  fi
  _WTF_VAL=$out
  return 0
}

# _wtf_conf_check_value KEY VALUE: key-specific validation; sets _WTF_ERR.
_wtf_conf_check_value() {
  local key="$1" val="$2"
  case $key in
    fetch_timeout_seconds|max_fan_out)
      case $val in
        *[!0-9]*) _WTF_ERR="$key must be a positive integer, not '$val'"; return 1 ;;
      esac
      if [ "${#val}" -gt 9 ] || [ "$((10#$val))" -lt 1 ]; then
        _WTF_ERR="$key must be a positive integer of at most 9 digits, not '$val'"
        return 1
      fi
      ;;
    session_start_hint)
      case $val in
        on|off) ;;
        *) _WTF_ERR="$key must be on or off, not '$val'"; return 1 ;;
      esac
      ;;
    statusline_bar_width)
      case $val in
        ""|*[!0-9]*) _WTF_ERR="$key must be a positive integer of at most 40, not '$val'"; return 1 ;;
      esac
      if [ "${#val}" -gt 9 ] || [ "$((10#$val))" -lt 1 ] || [ "$((10#$val))" -gt 40 ]; then
        _WTF_ERR="$key must be a positive integer of at most 40, not '$val'"
        return 1
      fi
      ;;
    app_branch_suffix_regex)
      # bash prints its own "invalid regular expression" line for status 2 on some
      # versions; the group keeps stderr to the one message set below.
      { [[ "" =~ $val ]]; } 2>/dev/null
      if [ $? -eq 2 ]; then
        _WTF_ERR="$key is not a valid extended regular expression: $val"
        return 1
      fi
      ;;
  esac
  return 0
}

# _wtf_conf_fail MSG and _wtf_conf_close read the locals of _wtf_conf_parse
# (file, lineno, open_key, open_line, open_n) through bash's dynamic scope.
_wtf_conf_fail() { printf 'wtf: %s:%s: %s\n' "$file" "$lineno" "$1" >&2; }
_wtf_conf_close() { # an open list needs at least one item
  if [ -n "$open_key" ] && [ "$open_n" -eq 0 ]; then
    lineno=$open_line
    _wtf_conf_fail "empty value for key '$open_key' (a list needs at least one '  - item')"
    return 1
  fi
  return 0
}

# _wtf_conf_parse FILE: validate FILE and print its records on stdout, one per
# line, as KIND TAB KEY TAB VALUE (KIND S for a scalar, L for one list item).
# Prints "wtf: FILE:LINE: reason" on stderr and returns 1 at the first bad line.
_wtf_conf_parse() {
  local file="$1" line lineno=0 tab=$'\t' cr=$'\r' seen=" "
  local open_key="" open_line=0 open_n=0 last_kind="" key rest
  local key_re='^([A-Za-z_][A-Za-z0-9_]*):( .*)?$' item_re='^  -( .*)?$'
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    case $line in
      *"$tab"*) _wtf_conf_fail "tab character (indent with spaces; tabs are not allowed)"; return 1 ;;
      *"$cr"*) _wtf_conf_fail "carriage return (use LF line endings)"; return 1 ;;
    esac
    case $line in
      *[![:space:]]*) ;;
      *) continue ;;
    esac
    rest=${line#"${line%%[![:space:]]*}"}
    case $rest in
      "#"*) continue ;;
    esac
    if [[ $line =~ $item_re ]]; then
      rest=${BASH_REMATCH[1]}
      rest=${rest#"${rest%%[![:space:]]*}"}
      if [ -z "$open_key" ]; then
        if [ "$last_kind" = S ]; then
          _wtf_conf_fail "list item under a scalar key (the key above has a value on its own line)"
        else
          _wtf_conf_fail "list item before any 'key:' line"
        fi
        return 1
      fi
      _wtf_conf_value "$rest" || { _wtf_conf_fail "$_WTF_ERR"; return 1; }
      [ -n "$_WTF_VAL" ] || { _wtf_conf_fail "empty list item"; return 1; }
      printf 'L\t%s\t%s\n' "$open_key" "$_WTF_VAL"
      open_n=$((open_n + 1))
    elif [[ $line =~ $key_re ]]; then
      key=${BASH_REMATCH[1]}
      rest=${BASH_REMATCH[2]}
      rest=${rest#"${rest%%[![:space:]]*}"}
      _wtf_conf_close || return 1
      open_key=""
      open_n=0
      _wtf_conf_kind "$key" || { _wtf_conf_fail "unknown key '$key'"; return 1; }
      case $seen in
        *" $key "*) _wtf_conf_fail "duplicate key '$key'"; return 1 ;;
      esac
      seen="$seen$key "
      _wtf_conf_value "$rest" || { _wtf_conf_fail "$_WTF_ERR"; return 1; }
      if [ -z "$_WTF_VAL" ]; then
        case ${rest:0:1} in
          "'"|'"') _wtf_conf_fail "empty value for key '$key'"; return 1 ;;
        esac
        if [ "$_WTF_KIND" = L ]; then
          open_key=$key
          open_line=$lineno
          last_kind=L
          continue
        fi
        _wtf_conf_fail "empty value for key '$key'"
        return 1
      fi
      if [ "$_WTF_KIND" = L ]; then
        _wtf_conf_fail "key '$key' is a list: write 'key:' and then '  - item' lines"
        return 1
      fi
      _wtf_conf_check_value "$key" "$_WTF_VAL" || { _wtf_conf_fail "$_WTF_ERR"; return 1; }
      printf 'S\t%s\t%s\n' "$key" "$_WTF_VAL"
      last_kind=S
    else
      case $line in
        " "*) _wtf_conf_fail "unexpected indentation (nested maps and indented values are not supported; list items are '  - item')" ;;
        "-"*) _wtf_conf_fail "list item must be indented by exactly two spaces" ;;
        *) _wtf_conf_fail "not 'key: value', 'key:' or '  - item'" ;;
      esac
      return 1
    fi
  done < "$file"
  lineno=$((lineno + 1))
  _wtf_conf_close || return 1
  return 0
}

# _wtf_conf_chain: print the files in use, one per line, highest priority first.
_wtf_conf_chain() {
  local shipped
  if [ -n "${GU_WTF_CONFIG-}" ]; then
    if [ ! -f "$GU_WTF_CONFIG" ] || [ ! -r "$GU_WTF_CONFIG" ]; then
      printf 'wtf: GU_WTF_CONFIG is not a readable file: %s\n' "$GU_WTF_CONFIG" >&2
      return 1
    fi
    printf '%s\n' "$GU_WTF_CONFIG"
  fi
  if [ -n "${CLAUDE_PLUGIN_DATA-}" ] && [ -e "$CLAUDE_PLUGIN_DATA/wtf.yaml" ]; then
    if [ ! -f "$CLAUDE_PLUGIN_DATA/wtf.yaml" ] || [ ! -r "$CLAUDE_PLUGIN_DATA/wtf.yaml" ]; then
      printf 'wtf: not a readable file: %s\n' "$CLAUDE_PLUGIN_DATA/wtf.yaml" >&2
      return 1
    fi
    printf '%s\n' "$CLAUDE_PLUGIN_DATA/wtf.yaml"
  fi
  shipped=$(cd -P "$_WTF_CONF_DIR/../config" 2>/dev/null && pwd)/wtf.yaml
  if [ -z "$_WTF_CONF_DIR" ] || [ ! -r "$shipped" ]; then
    printf 'wtf: the shipped config is missing or unreadable: %s/../config/wtf.yaml\n' "$_WTF_CONF_DIR" >&2
    return 1
  fi
  printf '%s\n' "$shipped"
}

wtf_conf_files() {
  _wtf_conf_chain
}

# _wtf_conf_find KIND KEY: validate the whole chain, then print the value(s) of
# KEY from the first file that defines it (a scalar once, a list item per line).
# Lines are walked with parameter expansion, not here-documents: bash 3.2 writes
# a here-document to a temp file, which fails where the temp directory is not
# writable (a sandboxed hook, a read-only /tmp).
_wtf_conf_find() {
  local want="$1" key="$2" files f recs rec k v rest line
  local -a rl
  local n=0 i
  files=$(_wtf_conf_chain) || return 1
  rest=$files
  while [ -n "$rest" ]; do
    f=${rest%%$'\n'*}
    case $rest in *$'\n'*) rest=${rest#*$'\n'} ;; *) rest="" ;; esac
    recs=$(_wtf_conf_parse "$f") || return 1
    rl[n]=$recs
    n=$((n + 1))
  done
  i=0
  while [ "$i" -lt "$n" ]; do
    rec=""
    rest=${rl[i]}
    while [ -n "$rest" ]; do
      line=${rest%%$'\n'*}
      case $rest in *$'\n'*) rest=${rest#*$'\n'} ;; *) rest="" ;; esac
      k=${line#*$'\t'}
      v=${k#*$'\t'}
      k=${k%%$'\t'*}
      if [ "$k" = "$key" ]; then
        rec=$rec$v$'\n'
        [ "$want" = S ] && break
      fi
    done
    if [ -n "$rec" ]; then
      printf '%s' "$rec"
      return 0
    fi
    i=$((i + 1))
  done
  printf 'wtf: config key %s is not defined in any file of the chain: %s\n' \
    "$key" "$(printf '%s' "$files" | tr '\n' ' ')" >&2
  return 1
}

# wtf_conf_get KEY: print the scalar KEY; a leading ~/ becomes $HOME/.
wtf_conf_get() {
  local key="${1-}" val tilde='~'
  _wtf_conf_kind "$key" || { printf 'wtf: unknown config key: %s\n' "$key" >&2; return 1; }
  if [ "$_WTF_KIND" != S ]; then
    printf 'wtf: config key %s is a list; read it with wtf_conf_list\n' "$key" >&2
    return 1
  fi
  val=$(_wtf_conf_find S "$key") || return 1
  val=${val%$'\n'}
  if [ "$val" = "$tilde" ] || [ "${val:0:2}" = "$tilde/" ]; then
    [ -n "${HOME-}" ] || { printf 'wtf: HOME is not set, cannot expand ~ in %s\n' "$key" >&2; return 1; }
    val=$HOME${val:1}
  fi
  printf '%s\n' "$val"
}

# wtf_conf_list KEY: print the list KEY, one item per line.
wtf_conf_list() {
  local key="${1-}"
  _wtf_conf_kind "$key" || { printf 'wtf: unknown config key: %s\n' "$key" >&2; return 1; }
  if [ "$_WTF_KIND" != L ]; then
    printf 'wtf: config key %s is a scalar; read it with wtf_conf_get\n' "$key" >&2
    return 1
  fi
  _wtf_conf_find L "$key"
}

# wtf_work_root: print $WORK when set and non-empty, else the work_root setting.
wtf_work_root() {
  if [ -n "${WORK-}" ]; then
    printf '%s\n' "$WORK"
  else
    wtf_conf_get work_root
  fi
}

# _wtf_conf_check: validate every file in the chain.
_wtf_conf_check() {
  local files f rest
  files=$(_wtf_conf_chain) || return 1
  rest=$files
  while [ -n "$rest" ]; do
    f=${rest%%$'\n'*}
    case $rest in *$'\n'*) rest=${rest#*$'\n'} ;; *) rest="" ;; esac
    _wtf_conf_parse "$f" >/dev/null || return 1
  done
}

_wtf_conf_usage() {
  local me="${0##*/}"
  printf 'usage: %s get KEY\n       %s list KEY\n       %s files\n       %s work-root\n       %s check\n' \
    "$me" "$me" "$me" "$me" "$me"
  printf 'keys: work_root worktrees_dir home_markers default_remote\n'
  printf '      fetch_timeout_seconds app_branch_suffix_regex max_fan_out\n'
  printf '      session_start_hint statusline_bar_width\n'
  # shellcheck disable=SC2016
  printf 'Lookup, per key: $GU_WTF_CONFIG, then ${CLAUDE_PLUGIN_DATA}/wtf.yaml, then the shipped config/wtf.yaml.\n'
}

_wtf_conf_main() {
  case "${1-}" in
    get)       [ "$#" -eq 2 ] || { _wtf_conf_usage >&2; return 2; }; wtf_conf_get "$2" ;;
    list)      [ "$#" -eq 2 ] || { _wtf_conf_usage >&2; return 2; }; wtf_conf_list "$2" ;;
    files)     [ "$#" -eq 1 ] || { _wtf_conf_usage >&2; return 2; }; wtf_conf_files ;;
    work-root) [ "$#" -eq 1 ] || { _wtf_conf_usage >&2; return 2; }; wtf_work_root ;;
    check)     [ "$#" -eq 1 ] || { _wtf_conf_usage >&2; return 2; }; _wtf_conf_check ;;
    -h|--help|help) _wtf_conf_usage ;;
    *) _wtf_conf_usage >&2; return 2 ;;
  esac
}

# Run as a command only when executed, never when sourced.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  _wtf_conf_main "$@"
  exit $?
fi
