#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        plugins/gu-wtf/scripts/naming.sh
# DESCRIPTION: The one definition of a gu-wtf name. A session, its worktree and
#   its branch share one name, and this file is the only place that decides what
#   a name is and how a free-text title becomes one. Nothing else in the plugin
#   slugs by hand: hooks, scripts and skills all call this.
#
#   A name matches ^[a-z0-9]+(-[a-z0-9]+)*$ and is at most 50 characters.
#
#   Non-ASCII letters are ordinary "other characters": they are not
#   transliterated, so "Cafe" with an accent becomes "caf".
#
#   Bash 3.2 compatible (macOS /bin/bash): no ${var,,}, no mapfile, no readlink -f.
# USAGE:       naming.sh slug "<title>"   print the slug of a title
#              naming.sh check <name>     succeed when <name> is a valid name
#              . naming.sh                define wtf_slug and wtf_check_name
# EXIT:        0 success
#              1 slug: nothing is left of the title; check: the name is invalid
#              2 usage error
# OUTPUT:      slug prints the slug on stdout. check prints nothing when the
#              name is valid; otherwise it prints each reason and a suggested
#              slug on stderr.
# STATE:       none. Reads no files and writes none. Sourcing it changes no
#              shell option.
# -----------------------------------------------------------------------------

# The format contract. Environment settings live in config/wtf.yaml; this does
# not, so the rule has one source.
WTF_NAME_MAX=50
WTF_NAME_RE='^[a-z0-9]+(-[a-z0-9]+)*$'

# wtf_slug TITLE: print the slug of TITLE. Returns 1, printing nothing, when no
# usable character is left.
wtf_slug() {
  local s
  s=$(printf '%s' "${1-}" | LC_ALL=C tr '[:upper:]' '[:lower:]' \
        | LC_ALL=C tr -c 'a-z0-9' '-' | LC_ALL=C tr -s '-')
  s=${s#-}
  s=${s%-}
  s=${s:0:$WTF_NAME_MAX}
  s=${s%-}
  [ -n "$s" ] || return 1
  printf '%s\n' "$s"
}

# wtf_check_name NAME: return 0 when NAME is valid. Otherwise print every reason
# and a suggested slug on stderr, and return 1.
wtf_check_name() {
  # Ranges such as [a-z] and [A-Z] follow the locale's collation order on macOS, where
  # a UTF-8 locale lets "e with an acute accent" match [a-z]. The C locale is the one
  # the name rule is written for. LC_ALL is local, so the caller's locale is restored.
  local LC_ALL=C
  local name="${1-}" bad=0 sug
  if [[ $name =~ $WTF_NAME_RE ]] && [ "${#name}" -le "$WTF_NAME_MAX" ]; then
    return 0
  fi
  _wtf_why() { printf 'naming: invalid name %q: %s\n' "$name" "$1" >&2; bad=1; }
  [ -n "$name" ] || _wtf_why "it is empty"
  [ "${#name}" -le "$WTF_NAME_MAX" ] \
    || _wtf_why "it is ${#name} characters; the limit is $WTF_NAME_MAX"
  case $name in
    *[A-Z]*) _wtf_why "it has uppercase letters" ;;
  esac
  case $name in
    *[!A-Za-z0-9-]*) _wtf_why "it has characters other than a-z, 0-9 and -" ;;
  esac
  case $name in
    -*) _wtf_why "it starts with -" ;;
  esac
  case $name in
    *-) _wtf_why "it ends with -" ;;
  esac
  case $name in
    *--*) _wtf_why "it has two - in a row" ;;
  esac
  [ "$bad" -eq 1 ] || _wtf_why "it does not match $WTF_NAME_RE"
  if sug=$(wtf_slug "$name"); then
    printf 'suggested: %s\n' "$sug" >&2
  else
    printf 'suggested: (none, nothing usable is left; give a title with letters or digits)\n' >&2
  fi
  unset -f _wtf_why
  return 1
}

_wtf_naming_usage() {
  local me="${0##*/}"
  printf 'usage: %s slug "<title>"\n       %s check <name>\n' "$me" "$me"
  printf 'A name matches %s and is at most %s characters.\n' "$WTF_NAME_RE" "$WTF_NAME_MAX"
}

_wtf_naming_main() {
  case "${1-}" in
    slug)
      [ "$#" -eq 2 ] || { _wtf_naming_usage >&2; return 2; }
      wtf_slug "$2" || {
        printf 'naming: nothing is left of the title after removing unusable characters\n' >&2
        return 1
      }
      ;;
    check)
      [ "$#" -eq 2 ] || { _wtf_naming_usage >&2; return 2; }
      wtf_check_name "$2"
      ;;
    -h|--help|help) _wtf_naming_usage ;;
    *) _wtf_naming_usage >&2; return 2 ;;
  esac
}

# Run as a command only when executed, never when sourced.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  _wtf_naming_main "$@"
  exit $?
fi
