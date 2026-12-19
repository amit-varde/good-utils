#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        setup.sh
# DESCRIPTION: Install the `good-utils` Claude Code marketplace and every plugin listed
#   in .claude-plugin/marketplace.json at user scope, and offer to upgrade
#   whatever is already installed. It is the plugin-side twin of install.sh
#   (which installs the gu command line): it calls only the `claude plugin`
#   commands, one call per action, and never edits ~/.claude itself, with one
#   exception: the settings copy of the marketplace rename below.
#
#   What it does, per situation:
#     marketplace not added             claude plugin marketplace add <source> --scope user
#                                       (source: this checkout, or with --from
#                                       github, the GitHub repository)
#     added, same source, GitHub        offers: claude plugin marketplace update good-utils
#     added, same source, checkout      says "run git pull in <path>"; runs nothing,
#                                       because a checkout is read in place
#     added from a DIFFERENT source     reports both sources and asks once (default no)
#                                       whether to swap it: claude plugin marketplace
#                                       remove gu, then add from this run's source.
#                                       --replace-source answers yes. No terminal and no
#                                       answer: changes nothing, exits 1.
#     a plugin of setup.yaml's          offered for removal in the one question:
#     legacy_plugins is installed       claude plugin uninstall <plugin>@good-utils --scope user
#     plugin not installed              claude plugin install <plugin>@good-utils --scope user
#     plugin installed, equals catalog  "up to date", no action
#     plugin installed, differs         offers: claude plugin update <plugin>@good-utils --scope user
#                                       (the CLI says a restart is required to apply)
#
#   An old marketplace name (setup.yaml legacy_marketplaces) that provides this
#   repository is moved first, because the CLI cannot rename a marketplace:
#     1 copy <config dir>/plugins/data/<plugin>-<old>/wtf.yaml to the new name's
#       folder, when there is one and the new folder has none
#     2 claude plugin uninstall <plugin>@<old> --scope user, for each installed
#     3 claude plugin marketplace remove <old>
#   then the run continues as for a marketplace not added. From this run's source
#   it counts as an upgrade: --upgrade, -f, --replace-source or yes to the
#   question (default yes) moves it; --no-upgrade, no, or no terminal changes
#   nothing and exits 1, naming the commands. From another source it is a swap:
#   default no, and only --replace-source or a yes moves it. A marketplace of
#   that name which is not good-utils is left alone. --uninstall removes an old
#   name added from this run's source.
#
#   Versions come from `claude plugin list --json` (installed) and
#   `claude plugin list --available --json` (the catalog). A catalog entry whose
#   source is a relative path carries no version there, so the version in that
#   plugin's .claude-plugin/plugin.json under the marketplace is used.
#   "Up to date" is an equality test and nothing else. A numeric comparison of
#   plain dotted versions is used for one purpose only: an installed version
#   that is NEWER than the catalog's is reported as "differs" and is never
#   offered for update, so a run cannot downgrade a plugin.
#
#   The question: with a terminal on stdin and stdout, one question lists every
#   pending upgrade and removal and asks once (default yes). With no terminal and
#   no flag, they are only reported with the exact command; nothing is run.
#   The swap of a different source is a separate question, asked before anything
#   else, because it removes the marketplace: -f and --upgrade do not answer it.
#
#   setup.yaml (beside this file; the subset lib/yaml-subset.bash accepts) holds
#   legacy_plugins: plugins this repository once shipped and no longer does.
#   Left installed beside the plugin that absorbed them they would run the same
#   hooks twice, so they are removed here and not left to the user.
#
# USAGE:       setup.sh [--from checkout|github] [--only <plugin>]... [options]
#              setup.sh --uninstall [--from checkout|github] [--only <plugin>]...
#              setup.sh --statusline [options]   |   setup.sh --uninstall --statusline
#              setup.sh -h | --help
#
# OPTIONS:     --upgrade            take every offered upgrade without asking
#              --no-upgrade         never offer one (the run stays silent about them)
#              -f, --force-defaults the recommended answers: install what is
#                                   missing and upgrade (GU_FORCE=1 is the same).
#                                   --no-upgrade still wins over it.
#              -n, --dry-run        print every claude command, run none of the
#                                   ones that change something (the read-only
#                                   `claude plugin ... list` calls still run)
#              --uninstall          uninstall the plugins, then remove the
#                                   marketplace (the marketplace stays with --only)
#              --statusline         also install the gu status line, or
#                                   refresh a stale copy, through this checkout's
#                                   plugins/gu/scripts/statusline-install.sh,
#                                   as one more item of the one question. With
#                                   --uninstall it also removes it; --uninstall
#                                   alone never touches the status line.
#              --only <plugin>      limit the plugins; repeatable; a name from the
#                                   marketplace's plugin list
#              --from checkout      marketplace source is this checkout (default)
#              --from github        marketplace source is the GitHub repository
#              --replace-source     the marketplace is added from a different source:
#                                   swap it without asking (not with --uninstall)
#              -h, --help           this text
#
# ENVIRONMENT: GU_SETUP_ANSWER      yes or no: answers the one question without
#                                   a terminal (used by the tests)
#              GU_SETUP_UID         pretend to be this user id for the root check
#                                   (used by the tests; it can only make the
#                                   script refuse, never allow)
#              GU_FORCE=1           same as -f
#
# NEEDS:       bash 3.2 or newer, the claude CLI on PATH, python3 (JSON parsing;
#              /usr/bin/python3 is tried first, then each python3 on PATH, and
#              one counts only if `python3 -I -c "import json"` works).
#
# EXIT:        0 every action succeeded or there was nothing to do
#              1 not done: a claude or installer call failed (the rest still
#                ran), the marketplace is added from a different source, claude,
#                python3 or marketplace.json is missing or unreadable, root, or
#                --statusline without the installer in this checkout
#              2 usage error
#
# STATE:       Changed only through `claude plugin ...`, in the invoking user's
#              ~/.claude (user scope): the `good-utils` marketplace entry (swapped only
#              on a yes) and the installed plugins (--statusline: and the installer's files, see
#              FAILURE MODES). This script keeps no state, no lock and no temp
#              file. --uninstall is the way back.
#
# FAILURE MODES: Each action is its own `claude` call, so a stop between two
#   leaves a valid partial install and running the script again resumes where it
#   stopped: everything it does is idempotent. A failing call prints the command
#   and the CLI's output, the run continues with the next plugin, and the exit
#   status is 1, so one bad plugin does not hide the rest. A failed marketplace
#   add skips the plugin calls (they cannot work). Nothing is rolled back on
#   failure: whatever succeeded stays installed. Refuses to run as root, because
#   user scope belongs to the invoking user. Restart Claude Code sessions after
#   a change: running sessions do not pick up installs or updates.
#   The swap is two calls (remove, then add). A failed remove changes nothing. A
#   failed add leaves no good-utils marketplace: the output then names the one command
#   that adds the old source back, and a rerun starts from "not added". The
#   plugins are read again after the swap and whatever is missing is installed,
#   so it does not matter whether the CLI drops them with the marketplace.
#   --statusline: the installer alone writes <config dir>/gu-wtf/ and
#   settings.json (config dir: $CLAUDE_CONFIG_DIR, else ~/.claude; a timestamped
#   backup of settings.json comes first) and is run in the caller's environment.
#   It is asked first with --status. A statusLine that is not ours (installer
#   exit 3) is shown and left alone: setup.sh points at /gu-claude-statusline,
#   says so in its last line, and the exit status stays 0. An installer failure
#   counts like a failed claude call: the run continues, the exit status is 1.
#   A stop leaves the installer's own recoverable state (its header); rerun.
# -----------------------------------------------------------------------------
set -uo pipefail

# --- settings (not data a user changes; tests/test-gu-wtf.sh checks them) ----
GITHUB_SLUG="amit-varde/good-utils"   # same repository as install.sh
MARKETPLACE_FILE=".claude-plugin/marketplace.json"
SCOPE="user"
CLAUDE_DOCS_URL="https://code.claude.com/docs"
SETUP_FILE="setup.yaml"               # beside setup.sh: legacy names
YAML_LIB="lib/yaml-subset.bash"       # the one YAML parser of this repo
STATUSLINE_INSTALLER="plugins/gu/scripts/statusline-install.sh"   # under the checkout
STATUSLINE_SKILL="/gu-claude-statusline"

# --- state of this run -------------------------------------------------------
ROOT=""             # physical path of the folder holding setup.sh
CLAUDE=""           # path of the claude CLI
PYTHON=""           # a python3 that can import json
MP_NAME=""          # marketplace name, from marketplace.json
PNAMES=()           # plugin names, from marketplace.json
PSRCS=()            # their "source" strings, "-" when not a string
LEGACY=()           # setup.yaml legacy_plugins
LEGACY_MP=()        # setup.yaml legacy_marketplaces
LEG_PENDING=()      # the ones installed at user scope, to be offered for removal
REPLACE=0           # --replace-source
OLD_DETAIL=""       # the source swapped away: what adds it back
FROM="checkout"
UPGRADE=0
NO_UPGRADE=0
FORCE=0
DRY=0
UNINSTALL=0
ONLY=" "            # space-delimited --only names
FAILS=0
CHANGED=0           # an install, update or removal succeeded
MP_SRC=""           # the added marketplace: source kind, detail, location
MP_DETAIL=""
MP_LOC=""
INST_TSV=""         # "<plugin>@<marketplace><TAB><version>", scope user only
CAT_TSV=""          # "<plugin>@<marketplace><TAB><catalog version>"
TO_INSTALL=()       # plugin names missing at user scope
PL_NAME=()          # pending plugin updates: name, note
PL_NOTE=()
MP_PENDING=0        # a marketplace update is on offer
STATUSLINE=0        # --statusline given
SL_INST=""          # the installer's path
SL_OUT=""           # output and exit status of the last installer call
SL_RC=0
SL_STATE=""         # from the installer's --status: none, ours or other
SL_FILES=""         # current, stale or missing
SL_COMMAND=""       # the existing statusLine command (for "other")
SL_PENDING=""       # "Install the gu status line" or "Refresh ...", else empty
SL_OTHER=0          # an existing statusLine that is not ours was left alone
SL_CHANGED=0        # the installer installed or refreshed the status line

say()       { printf '%s\n' "$*"; }
note()      { [ "$NO_UPGRADE" -eq 1 ] || printf '%s\n' "$*"; }
die()       { printf 'setup.sh: %s\n' "$*" >&2; exit 1; }
usage_err() { printf 'setup.sh: %s\nTry: setup.sh --help\n' "$*" >&2; exit 2; }

usage() {
  cat <<'EOF'
Install the good-utils Claude Code marketplace and its plugins at user scope, and offer
to upgrade what is already installed.

usage: setup.sh [--from checkout|github] [--only PLUGIN]... [options]
       setup.sh --uninstall [--from checkout|github] [--only PLUGIN]...
       setup.sh --statusline [options]  |  setup.sh --uninstall --statusline

  --upgrade             take every offered upgrade without asking
  --no-upgrade          never offer an upgrade
  -f, --force-defaults  the recommended answers: install what is missing, upgrade
  -n, --dry-run         print every command that changes something, run none
                        (the status line installer is only asked --status)
  --uninstall           uninstall the plugins and remove the marketplace
  --statusline          also install the gu status line (or refresh a stale
                        copy) through plugins/gu/scripts/statusline-install.sh,
                        as one more item of the one question; an existing status
                        line that is not ours is shown and left alone. With
                        --uninstall it also removes it; --uninstall alone does not
  --only PLUGIN         limit to this plugin; repeatable
  --from checkout       the marketplace source is this checkout (default)
  --from github         the marketplace source is the GitHub repository
  --replace-source      the marketplace is added from a different source: swap
                        it (remove, then add) without asking
  -h, --help            this text

With a terminal, one question lists every pending upgrade and removal of a
leftover plugin (setup.yaml). With none, they are only reported with the
command to run (or pass --upgrade). A different source is asked about first, and
so is a marketplace still added under an old name (gu), which is moved.
Exit: 0 done, 1 something failed or was left alone, 2 usage error.
EOF
}

# --- the JSON reader: python3 only, tolerant of fields it does not know ------
# python3 -I -c "$PY" <command> <args>; JSON comes on stdin or from a file.
#   catalog FILE                 marketplace name, then "<plugin><TAB><source>"
#   marketplace NAME             "<kind><TAB><detail><TAB><location>" or nothing
#   installed ID...              "<id><TAB><version>" for each user-scope match
#   versions LOC ID=SOURCE...    "<id><TAB><catalog version>" where one is known
# Empty fields are written as "-". Exit 3 on JSON that does not parse.
PY=""
read -r -d '' PY <<'PYEOF' || true
import json, os, re, sys

NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")

def clean(v):
    v = "" if v is None else str(v)
    v = re.sub(r"[\t\r\n]", " ", v).strip()
    return v if v else "-"

def load(fh, tolerant=False):
    try:
        return json.load(fh)
    except Exception as exc:
        if tolerant:
            return None
        sys.stderr.write("invalid JSON: %s\n" % exc)
        sys.exit(3)

def items(data, key):
    if isinstance(data, dict):
        data = data.get(key, [])
    return [e for e in data if isinstance(e, dict)] if isinstance(data, list) else []

cmd = sys.argv[1]
if cmd == "catalog":
    with open(sys.argv[2]) as fh:
        data = load(fh)
    if not isinstance(data, dict) or not NAME.match(str(data.get("name", ""))):
        sys.stderr.write("marketplace.json has no usable name\n")
        sys.exit(3)
    print(data["name"])
    for e in items(data, "plugins"):
        if NAME.match(str(e.get("name", ""))):
            src = e.get("source")
            print("%s\t%s" % (e["name"], clean(src if isinstance(src, str) else "")))
elif cmd == "marketplace":
    data = load(sys.stdin)
    for e in items(data, "marketplaces"):
        if e.get("name") == sys.argv[2]:
            kind = e.get("source")
            kind = kind if isinstance(kind, str) else (kind or {}).get("source", "")
            detail = e.get("path") or e.get("repo") or e.get("url") or ""
            print("%s\t%s\t%s" % (clean(kind), clean(detail), clean(e.get("installLocation"))))
            break
elif cmd == "installed":
    data = load(sys.stdin)
    want = set(sys.argv[2:])
    for e in items(data, "installed"):
        if e.get("id") in want and e.get("scope", "user") == "user":
            print("%s\t%s" % (e["id"], clean(e.get("version"))))
elif cmd == "versions":
    data = load(sys.stdin, tolerant=True)
    loc = sys.argv[2]
    found = {}
    for e in items(data, "available"):
        v = e.get("version")
        if isinstance(v, str) and v and e.get("pluginId"):
            found[e["pluginId"]] = v
    for pair in sys.argv[3:]:
        pid, _, src = pair.partition("=")
        ver = found.get(pid)
        if not ver and loc != "-" and src.startswith("./"):
            base = os.path.realpath(loc)
            path = os.path.realpath(os.path.join(base, src, ".claude-plugin", "plugin.json"))
            if path.startswith(base + os.sep):
                try:
                    with open(path) as fh:
                        v = json.load(fh).get("version")
                    ver = v if isinstance(v, str) and v else None
                except Exception:
                    ver = None
        if ver:
            print("%s\t%s" % (pid, clean(ver)))
PYEOF

py() { "$PYTHON" -I -c "$PY" "$@"; }

find_python() {
  local c list
  list=$(type -ap python3 2>/dev/null)
  while IFS= read -r c; do
    [ -n "$c" ] && [ -x "$c" ] || continue
    if "$c" -I -c 'import json' >/dev/null 2>&1; then PYTHON="$c"; return 0; fi
  done <<EOF
/usr/bin/python3
$list
EOF
  return 1
}

# lookup TSV KEY: print the second column of the line whose first column is KEY.
lookup() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == k { print $2; exit }'; }

# ver_newer A B: succeed when A is strictly newer than B; both must be plain
# dotted integers, otherwise they cannot be ordered and it fails.
ver_newer() {
  local a=() b=() i x y n
  [[ $1 =~ ^[0-9]+(\.[0-9]+)*$ ]] && [[ $2 =~ ^[0-9]+(\.[0-9]+)*$ ]] || return 1
  IFS=. read -r -a a <<< "$1"
  IFS=. read -r -a b <<< "$2"
  n=${#a[@]}; [ "${#b[@]}" -gt "$n" ] && n=${#b[@]}
  for ((i = 0; i < n; i++)); do
    x=$((10#${a[i]:-0})); y=$((10#${b[i]:-0}))
    [ "$x" -gt "$y" ] && return 0
    [ "$x" -lt "$y" ] && return 1
  done
  return 1
}

# run_claude ARGS...: one `claude` call. Dry run prints it and runs nothing.
# A failure prints the command and the CLI's output, counts, and returns 1.
run_claude() {
  local out rc
  if [ "$DRY" -eq 1 ]; then printf '  [dry-run] claude %s\n' "$*"; return 0; fi
  printf '  claude %s\n' "$*"
  out=$("$CLAUDE" "$@" 2>&1); rc=$?
  if [ "$rc" -ne 0 ]; then
    FAILS=$((FAILS + 1))
    printf '  FAILED (exit %s): claude %s\n' "$rc" "$*" >&2
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    return 1
  fi
  [ -z "$out" ] || printf '%s\n' "$out" | tail -n 3 | sed 's/^/    /'
  return 0
}

parse_args() {
  local v opt
  while [ $# -gt 0 ]; do
    case "$1" in
      --upgrade)        UPGRADE=1 ;;
      --no-upgrade)     NO_UPGRADE=1 ;;
      -f|--force-defaults) FORCE=1 ;;
      -n|--dry-run)     DRY=1 ;;
      --uninstall)      UNINSTALL=1 ;;
      --statusline)     STATUSLINE=1 ;;
      --replace-source) REPLACE=1 ;;
      --only|--only=*|--from|--from=*)
        opt="${1%%=*}"
        case "$1" in
          *=*) v="${1#*=}" ;;
          *)   [ $# -gt 1 ] || usage_err "$1 needs a value"; v="$2"; shift ;;
        esac
        case "$opt" in
          --only)
            [[ $v =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || usage_err "--only needs a plugin name, not: $v"
            ONLY="$ONLY$v " ;;
          *)
            case "$v" in
              checkout|github) FROM="$v" ;;
              *) usage_err "--from takes checkout or github, not: $v" ;;
            esac ;;
        esac ;;
      -h|--help)        usage; exit 0 ;;
      *)                usage_err "unknown argument: $1" ;;
    esac
    shift
  done
  [ "${GU_FORCE:-}" = 1 ] && FORCE=1
  [ "$UPGRADE" -eq 0 ] || [ "$NO_UPGRADE" -eq 0 ] || usage_err "--upgrade and --no-upgrade contradict each other"
  if [ "$UNINSTALL" -eq 1 ] && { [ "$UPGRADE" -eq 1 ] || [ "$NO_UPGRADE" -eq 1 ]; }; then
    usage_err "--uninstall takes no --upgrade or --no-upgrade"
  fi
  [ "$UNINSTALL" -eq 0 ] || [ "$REPLACE" -eq 0 ] || usage_err "--uninstall takes no --replace-source"
  case "${GU_SETUP_ANSWER:-yes}" in
    yes|no) ;;
    *) usage_err "GU_SETUP_ANSWER must be yes or no, not: $GU_SETUP_ANSWER" ;;
  esac
}

# wanted NAME: succeed when NAME is in scope (no --only, or named by one).
wanted() { [ "$ONLY" = " " ] || [ "${ONLY#* "$1" }" != "$ONLY" ]; }

load_catalog() {
  local out line i=0 n s
  [ -f "$ROOT/$MARKETPLACE_FILE" ] \
    || die "no $MARKETPLACE_FILE next to setup.sh; run it from a good-utils checkout"
  out=$(py catalog "$ROOT/$MARKETPLACE_FILE") || die "cannot read $ROOT/$MARKETPLACE_FILE"
  MP_NAME=$(printf '%s\n' "$out" | sed -n 1p)
  while IFS=$'\t' read -r n s; do
    [ -n "$n" ] || continue
    PNAMES[i]="$n"; PSRCS[i]="$s"; i=$((i + 1))
  done <<EOF
$(printf '%s\n' "$out" | sed 1d)
EOF
  [ "${#PNAMES[@]}" -gt 0 ] || die "$MARKETPLACE_FILE lists no plugins"
  # Every --only must name a listed plugin.
  for n in $ONLY; do
    line=0
    for s in "${PNAMES[@]}"; do [ "$s" = "$n" ] && line=1; done
    [ "$line" -eq 1 ] || usage_err "--only $n: not a plugin of the $MP_NAME marketplace (it lists: ${PNAMES[*]})"
  done
}

# load_setup: read the legacy names from setup.yaml with the shared parser. Strict:
# a key it does not know, a bad name, or a name the marketplace still lists stops
# the run before anything changes.
load_setup() {
  local out k v p
  [ -f "$ROOT/$SETUP_FILE" ] || die "no $SETUP_FILE next to setup.sh; run it from a good-utils checkout"
  [ -f "$ROOT/$YAML_LIB" ] || die "no $YAML_LIB in this checkout"
  # shellcheck source=lib/yaml-subset.bash
  . "$ROOT/$YAML_LIB" || die "cannot load $ROOT/$YAML_LIB"
  out=$(yaml_subset_parse "$ROOT/$SETUP_FILE" 1) || die "cannot read $ROOT/$SETUP_FILE (the line is named above)"
  while IFS=$'\t' read -r k v; do
    [ -n "$k" ] || continue
    case "$k" in
      link_prefix|min_python) ;;   # bootstrap.sh's; setup.sh has no use for them
      legacy_plugins\[\])
        [[ $v =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "$SETUP_FILE: legacy_plugins has a bad plugin name: $v"
        for p in "${PNAMES[@]}"; do
          [ "$p" != "$v" ] || die "$SETUP_FILE: legacy_plugins names $v, which $MARKETPLACE_FILE lists"
        done
        LEGACY[${#LEGACY[@]}]="$v" ;;
      legacy_marketplaces\[\])
        [[ $v =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "$SETUP_FILE: legacy_marketplaces has a bad name: $v"
        [ "$v" != "$MP_NAME" ] || die "$SETUP_FILE: legacy_marketplaces names $v, the name $MARKETPLACE_FILE uses now"
        LEGACY_MP[${#LEGACY_MP[@]}]="$v" ;;
      *) die "$SETUP_FILE: unknown key: $k" ;;
    esac
  done <<EOF
$out
EOF
}

# read_marketplace [NAME]: set MP_SRC, MP_DETAIL, MP_LOC for the marketplace NAME
# (default: this one), empty when it is not added. Returns 1 when the CLI's answer cannot be read.
read_marketplace() {
  local json line
  MP_SRC=""; MP_DETAIL=""; MP_LOC=""
  json=$("$CLAUDE" plugin marketplace list --json 2>/dev/null) || return 1
  line=$(printf '%s' "$json" | py marketplace "${1:-$MP_NAME}") || return 1
  [ -n "$line" ] || return 0
  IFS=$'\t' read -r MP_SRC MP_DETAIL MP_LOC <<< "$line"
  [ "$MP_DETAIL" = "-" ] && MP_DETAIL=""
  [ "$MP_LOC" = "-" ] && MP_LOC=""
  [ "$MP_SRC" = "-" ] && MP_SRC="unknown"
  return 0
}

# github_slug KIND DETAIL: print owner/repo (lower case) for a GitHub source.
github_slug() {
  local d="$2"
  case "$1" in
    github) ;;
    git)
      d="${d#https://github.com/}"; d="${d#http://github.com/}"
      d="${d#ssh://git@github.com/}"; d="${d#git@github.com:}"
      d="${d#git://github.com/}" ;;
    *) return 1 ;;
  esac
  d="${d%/}"; d="${d%.git}"
  case "$d" in */*/*|*:*|"") return 1 ;; esac
  printf '%s\n' "$d" | tr '[:upper:]' '[:lower:]'
}

# mp_matches: succeed when the added marketplace comes from the source --from names.
mp_matches() {
  local want got
  if [ "$FROM" = checkout ]; then
    [ "$MP_SRC" = directory ] && [ -d "$MP_DETAIL" ] && [ "$(cd "$MP_DETAIL" && pwd -P)" = "$ROOT" ]
  else
    want=$(printf '%s' "$GITHUB_SLUG" | tr '[:upper:]' '[:lower:]')
    got=$(github_slug "$MP_SRC" "$MP_DETAIL") && [ "$got" = "$want" ]
  fi
}

describe_added() {
  case "$MP_SRC" in
    directory) printf 'a checkout, %s' "$MP_DETAIL" ;;
    github)    printf 'GitHub, %s' "$MP_DETAIL" ;;
    git)       printf 'git, %s' "$MP_DETAIL" ;;
    *)         printf '%s, %s' "$MP_SRC" "${MP_DETAIL:-unknown}" ;;
  esac
}

describe_wanted() {
  if [ "$FROM" = checkout ]; then printf 'this checkout, %s' "$ROOT"
  else printf 'GitHub, %s' "$GITHUB_SLUG"; fi
}

# other_from: the --from value that matches what is added (checkout or github).
other_from() { if [ "$FROM" = checkout ]; then echo github; else echo checkout; fi; }

# check_source: --uninstall only. Stop with exit 1, changing nothing, when the
# marketplace is added from a source other than the one this run is for: an
# uninstall must not remove a marketplace somebody else's source provides.
check_source() {
  mp_matches && return 0
  say "setup.sh: the $MP_NAME marketplace is already added from a different source; nothing changed."
  say "  added from:    $(describe_added)"
  say "  this run uses: $(describe_wanted)"
  say "  Run setup.sh --from $(other_from) --uninstall to remove what is added,"
  say "  or run claude plugin marketplace remove $MP_NAME yourself."
  exit 1
}

# decide_swap: set ANSWER to yes, no or report for the swap of a different source.
#   --replace-source: yes. GU_SETUP_ANSWER: its value. A terminal on stdin and
#   stdout: ask once, default NO, because the swap removes the marketplace.
#   Otherwise report. -f and --upgrade do not answer it. Not called in $( ).
decide_swap() {
  local ans
  if [ "$REPLACE" -eq 1 ]; then ANSWER=yes; return; fi
  if [ -n "${GU_SETUP_ANSWER:-}" ]; then ANSWER="$GU_SETUP_ANSWER"; return; fi
  if [ -t 0 ] && [ -t 1 ]; then
    printf 'Swap the %s marketplace to this source? [y/N] ' "$MP_NAME"
    IFS= read -r ans || ans="n"
    ans=$(printf '%s' "$ans" | tr '[:upper:]' '[:lower:]')
    if [ "$ans" = y ] || [ "$ans" = yes ]; then ANSWER=yes; else ANSWER=no; fi
    return
  fi
  ANSWER=report
}

# swap_source: the marketplace is added from a different source. Show both and
# the two commands, ask once (decide_swap), then remove the marketplace; the
# caller adds it again from this run's source. Returns 0 when the marketplace is
# removed and the caller should add it; returns 1 when the run must stop quietly
# (a dry run, or a failed remove with the failure counted); exits 1 on a no.
swap_source() {
  local src="$ROOT"
  [ "$FROM" = github ] && src="$GITHUB_SLUG"
  say "setup.sh: the $MP_NAME marketplace is already added from a different source."
  say "  added from:    $(describe_added)"
  say "  this run uses: $(describe_wanted)"
  say "  Swapping runs:"
  say "    claude plugin marketplace remove $MP_NAME"
  say "    claude plugin marketplace add $src --scope $SCOPE"
  say "  Plugins installed from the old source may go with it; the ones missing afterwards are installed again."
  if [ "$DRY" -eq 1 ]; then
    say "  [dry-run] nothing is asked or run; the plugins are read again after a real swap."
    return 1
  fi
  decide_swap
  case "$ANSWER" in
    yes) ;;
    no)
      say "Left as it is; nothing changed. Run setup.sh --from $(other_from) to work with what is added."
      exit 1 ;;
    *)
      say "Nothing changed: there is no terminal to ask on. Run setup.sh --replace-source to swap it,"
      say "or setup.sh --from $(other_from) to work with what is added."
      exit 1 ;;
  esac
  OLD_DETAIL="$MP_DETAIL"
  if ! run_claude plugin marketplace remove "$MP_NAME"; then
    say "The marketplace was not removed, so nothing was swapped."
    return 1
  fi
  CHANGED=1
  MP_SRC=""; MP_DETAIL=""; MP_LOC=""
  return 0
}

# mp_is_ours: succeed when the marketplace read last is this repository: GitHub
# GITHUB_SLUG, or a folder that is a good-utils checkout (this one or another).
# Anything else only happens to share a name and is never touched.
mp_is_ours() {
  local got
  if [ "$MP_SRC" = directory ]; then
    [ -f "$MP_DETAIL/$SETUP_FILE" ] && [ -f "$MP_DETAIL/plugins/gu/.claude-plugin/plugin.json" ]
  else
    got=$(github_slug "$MP_SRC" "$MP_DETAIL") \
      && [ "$got" = "$(printf '%s' "$GITHUB_SLUG" | tr '[:upper:]' '[:lower:]')" ]
  fi
}

# old_ids OLD: print the ids installed at user scope from the marketplace OLD;
# with --only, only the named plugins.
old_ids() {
  local old="$1" ids=() n json
  for n in "${PNAMES[@]}"; do wanted "$n" && ids[${#ids[@]}]="$n@$old"; done
  if [ "$ONLY" = " " ]; then
    for ((n = 0; n < ${#LEGACY[@]}; n++)); do ids[${#ids[@]}]="${LEGACY[n]}@$old"; done
  fi
  json=$("$CLAUDE" plugin list --json 2>/dev/null) || return 1
  printf '%s' "$json" | py installed "${ids[@]}" | cut -f1
}

# carry_settings OLD: the user's own wtf.yaml lives in a folder named after the
# marketplace, so copy it to the new name's folder before the old one goes. An
# existing file there is never overwritten.
carry_settings() {
  local data="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/data" n from to
  for n in "${PNAMES[@]}"; do
    from="$data/$n-$1/wtf.yaml"; to="$data/$n-$MP_NAME/wtf.yaml"
    { [ -f "$from" ] && [ ! -e "$to" ]; } || continue
    if [ "$DRY" -eq 1 ]; then say "  [dry-run] copy $from to $to"; continue; fi
    if mkdir -p "$data/$n-$MP_NAME" && cp -p "$from" "$to"; then
      say "  copied your settings: $from -> $to"
    else
      FAILS=$((FAILS + 1))
      printf '  FAILED: cannot copy %s to %s\n' "$from" "$to" >&2
      return 1
    fi
  done
}

# drop_old OLD: uninstall what the marketplace OLD provides, then remove it (kept
# with --only). Stops at the first failure; a rerun resumes from what is left.
drop_old() {
  local old="$1" id ids
  ids=$(old_ids "$old") || { FAILS=$((FAILS + 1)); say "  FAILED: cannot read the installed plugins" >&2; return 1; }
  for id in $ids; do
    run_claude plugin uninstall "$id" --scope "$SCOPE" || return 1
    CHANGED=1
  done
  [ "$ONLY" = " " ] || [ "$UNINSTALL" -eq 0 ] || return 0
  run_claude plugin marketplace remove "$old" || return 1
  CHANGED=1
}

# decide_move SAME: set ANSWER to yes, no or report for moving an old marketplace
# name. SAME is 1 when it was added from this run's source. See the header.
decide_move() {
  if [ "$1" -eq 0 ]; then decide_swap; return; fi
  if [ "$REPLACE" -eq 1 ]; then ANSWER=yes; return; fi
  if [ "$NO_UPGRADE" -eq 1 ]; then ANSWER=no; return; fi
  decide
}

# move_old: install runs. Move every old marketplace name that provides this
# repository out of the way, so that main_install adds it under the new name.
# Exits 1 when the user leaves it or a step fails: adding the new name beside
# the old one would run the same hooks twice.
move_old() {
  local i old same src="$ROOT"
  [ "$FROM" = github ] && src="$GITHUB_SLUG"
  for ((i = 0; i < ${#LEGACY_MP[@]}; i++)); do
    old="${LEGACY_MP[i]}"
    read_marketplace "$old" || die "cannot read the marketplaces"
    [ -n "$MP_SRC" ] || continue
    if ! mp_is_ours; then
      say "a marketplace named $old is added from $(describe_added), which is not good-utils; left alone"
      continue
    fi
    same=0; mp_matches && same=1
    say "setup.sh: the marketplace was renamed from $old to $MP_NAME, and $old is still added from $(describe_added)."
    say "  Moving it runs:"
    say "    claude plugin uninstall <plugin>@$old --scope $SCOPE"
    say "    claude plugin marketplace remove $old"
    say "    claude plugin marketplace add $src --scope $SCOPE"
    say "    claude plugin install <plugin>@$MP_NAME --scope $SCOPE"
    if [ "$DRY" -eq 0 ]; then
      decide_move "$same"
      case "$ANSWER" in
        yes) ;;
        no) say "Left as it is; nothing changed. Run setup.sh --replace-source to move it."; exit 1 ;;
        *)  say "Nothing changed: there is no terminal to ask on. Run setup.sh --replace-source to move it."; exit 1 ;;
      esac
    fi
    OLD_DETAIL="$MP_DETAIL"
    { carry_settings "$old" && drop_old "$old"; } || die "$old was not moved; fix the failure above and run setup.sh again"
  done
}

# remove_old: --uninstall. Remove an old name added from this run's source.
remove_old() {
  local i old
  for ((i = 0; i < ${#LEGACY_MP[@]}; i++)); do
    old="${LEGACY_MP[i]}"
    read_marketplace "$old" || die "cannot read the marketplaces"
    [ -n "$MP_SRC" ] || continue
    if mp_is_ours && mp_matches; then
      drop_old "$old" || true
    else
      say "a marketplace named $old is added from $(describe_added); left alone"
    fi
  done
}

# load_state: read installed and catalog versions into INST_TSV and CAT_TSV.
load_state() {
  local json pairs=() ids=() i
  for ((i = 0; i < ${#PNAMES[@]}; i++)); do
    wanted "${PNAMES[i]}" || continue
    ids[${#ids[@]}]="${PNAMES[i]}@$MP_NAME"
    pairs[${#pairs[@]}]="${PNAMES[i]}@$MP_NAME=${PSRCS[i]}"
  done
  if [ "$ONLY" = " " ]; then
    for ((i = 0; i < ${#LEGACY[@]}; i++)); do ids[${#ids[@]}]="${LEGACY[i]}@$MP_NAME"; done
  fi
  json=$("$CLAUDE" plugin list --json 2>/dev/null) || die "cannot read the installed plugins (claude plugin list --json failed)"
  INST_TSV=$(printf '%s' "$json" | py installed "${ids[@]}") || die "cannot parse the output of claude plugin list --json"
  CAT_TSV=$("$CLAUDE" plugin list --available --json 2>/dev/null | py versions "${MP_LOC:--}" "${pairs[@]}") || CAT_TSV=""
}

# classify VERBOSE: fill TO_INSTALL and the pending plugin updates from the
# state read; with VERBOSE=1 also print one status line per plugin.
classify() {
  local i n id inst cat
  TO_INSTALL=(); PL_NAME=(); PL_NOTE=(); LEG_PENDING=()
  for ((i = 0; i < ${#PNAMES[@]}; i++)); do
    n="${PNAMES[i]}"
    wanted "$n" || continue
    id="$n@$MP_NAME"
    inst=$(lookup "$INST_TSV" "$id")
    cat=$(lookup "$CAT_TSV" "$id")
    if [ -z "$inst" ]; then
      TO_INSTALL[${#TO_INSTALL[@]}]="$n"
      [ "$1" -eq 0 ] || say "  $id: not installed"
    elif [ -z "$cat" ]; then
      [ "$1" -eq 0 ] || say "  $id: installed $inst; the catalog version is unknown, so nothing to compare"
    elif [ "$inst" = "$cat" ]; then
      [ "$1" -eq 0 ] || say "  $id: installed $inst, up to date"
    elif ver_newer "$inst" "$cat"; then
      [ "$1" -eq 0 ] || say "  $id: installed $inst, catalog $cat: differs (installed is newer; left alone)"
    else
      [ "$1" -eq 0 ] || say "  $id: installed $inst, catalog $cat: differs"
      [ "$NO_UPGRADE" -eq 1 ] || { PL_NAME[${#PL_NAME[@]}]="$n"; PL_NOTE[${#PL_NOTE[@]}]="$inst -> $cat"; }
    fi
  done
  # A leftover plugin the repository no longer ships. --only limits the run to
  # the named plugins, so then none is touched. --no-upgrade says it stays.
  [ "$ONLY" = " " ] || return 0
  for ((i = 0; i < ${#LEGACY[@]}; i++)); do
    id="${LEGACY[i]}@$MP_NAME"
    inst=$(lookup "$INST_TSV" "$id")
    [ -n "$inst" ] || continue
    if [ "$NO_UPGRADE" -eq 1 ]; then
      [ "$1" -eq 0 ] || say "  $id: installed $inst, no longer shipped; left installed (--no-upgrade), so its hooks may run twice"
    else
      LEG_PENDING[${#LEG_PENDING[@]}]="${LEGACY[i]}"
      [ "$1" -eq 0 ] || say "  $id: installed $inst, no longer shipped; removal offered below"
    fi
  done
}

# decide: set ANSWER to yes, no or report for the pending upgrades.
#   --upgrade, -f: yes. GU_SETUP_ANSWER: its value. A terminal on stdin and
#   stdout: ask once, default yes. Otherwise report. It sets a global and is not
#   called in $( ), because stdout must stay the terminal for the test.
ANSWER=""
decide() {
  local ans
  if [ "$UPGRADE" -eq 1 ] || [ "$FORCE" -eq 1 ]; then ANSWER=yes; return; fi
  if [ -n "${GU_SETUP_ANSWER:-}" ]; then ANSWER="$GU_SETUP_ANSWER"; return; fi
  if [ -t 0 ] && [ -t 1 ]; then
    printf 'Run these now? [Y/n] '
    IFS= read -r ans || ans="n"
    ans=$(printf '%s' "$ans" | tr '[:upper:]' '[:lower:]')
    if [ -z "$ans" ] || [ "$ans" = y ] || [ "$ans" = yes ]; then ANSWER=yes; else ANSWER=no; fi
    return
  fi
  ANSWER=report
}

# --- the status line: every change is the installer's, never this script's ---
# sl_find: set SL_INST; when the installer is not in this checkout, count a failure.
sl_find() {
  SL_INST="$ROOT/$STATUSLINE_INSTALLER"
  [ -f "$SL_INST" ] && return 0
  FAILS=$((FAILS + 1))
  printf 'status line: the installer is only available from a checkout, and this one lacks it: %s\n' "$SL_INST" >&2
  return 1
}

# sl_run ARGS...: one installer call in the caller's environment (CLAUDE_CONFIG_DIR
# passes through); sets SL_OUT (stdout and stderr) and SL_RC.
sl_run() {
  SL_OUT=$("$BASH" "$SL_INST" "$@" 2>&1 </dev/null); SL_RC=$?
}

# sl_show: the installer's output, indented, on stdout.
sl_show() { [ -z "$SL_OUT" ] || printf '%s\n' "$SL_OUT" | sed 's/^/    /'; }

# sl_fail ARGS...: report a failed installer call, count it.
sl_fail() {
  FAILS=$((FAILS + 1))
  printf '  FAILED (exit %s): %s %s\n' "$SL_RC" "$SL_INST" "$*" >&2
  printf '%s\n' "$SL_OUT" | sed 's/^/    /' >&2
}

# sl_read_status: ask the installer for the state (SL_STATE, SL_FILES,
# SL_COMMAND). Returns 1, with the failure counted, when it cannot say.
sl_read_status() {
  local line
  SL_STATE=""; SL_FILES=""; SL_COMMAND=""
  sl_run --status
  if [ "$SL_RC" -ne 0 ]; then sl_fail --status; return 1; fi
  while IFS= read -r line; do
    case "$line" in
      "state: "*)   SL_STATE="${line#state: }" ;;
      "files: "*)   SL_FILES="${line#files: }" ;;
      "command: "*) SL_COMMAND="${line#command: }" ;;
    esac
  done <<EOF
$SL_OUT
EOF
  case "$SL_STATE:$SL_FILES" in
    none:current|none:stale|none:missing|ours:current|ours:stale|ours:missing|other:current|other:stale|other:missing) return 0 ;;
  esac
  SL_RC=0
  sl_fail --status "(unreadable state: ${SL_STATE:-none}, ${SL_FILES:-none})"
  return 1
}

# sl_prepare: with --statusline on an install run, read the state, say what it
# is, and set SL_PENDING for the one question. --no-upgrade keeps the pending
# item silent; an existing statusLine that is not ours is reported either way.
sl_prepare() {
  SL_PENDING=""
  [ "$STATUSLINE" -eq 1 ] || return 0
  sl_find && sl_read_status || return 0
  case "$SL_STATE" in
    other)
      SL_OTHER=1
      say "status line: another status line is set (${SL_COMMAND:-no command string}); left alone"
      say "  run $STATUSLINE_SKILL to integrate it (compose or replace)" ;;
    none)
      note "status line: not installed"
      [ "$NO_UPGRADE" -eq 1 ] || SL_PENDING="Install the gu status line" ;;
    *)
      if [ "$SL_FILES" = current ]; then
        say "status line: up to date"
      else
        note "status line: installed, files $SL_FILES"
        [ "$NO_UPGRADE" -eq 1 ] || SL_PENDING="Refresh the gu status line"
      fi ;;
  esac
}

# sl_dry_line: what a dry run shows for the status line: the installer's own -n.
sl_dry_line() { printf '  [dry-run] %s -n\n' "$SL_INST"; }

# sl_install: the installer, after a yes (a dry run only prints it).
sl_install() {
  [ -n "$SL_PENDING" ] || return 0
  if [ "$DRY" -eq 1 ]; then sl_dry_line; return 0; fi
  printf '  %s\n' "$SL_INST"
  sl_run
  case "$SL_RC" in
    0) SL_CHANGED=1; sl_show ;;
    3) SL_OTHER=1; sl_show   # another status line appeared since --status
       say "  run $STATUSLINE_SKILL to integrate it (compose or replace)" ;;
    *) sl_fail ;;
  esac
}

# sl_uninstall: --uninstall --statusline. The state is read first; a status line
# that is not ours, with no folder of ours left, is not touched.
sl_uninstall() {
  sl_find && sl_read_status || return 0
  if [ "$SL_STATE" != ours ] && [ "$SL_FILES" = missing ]; then
    if [ "$SL_STATE" = other ]; then say "status line: another status line is set; left alone"
    else say "status line: not installed"; fi
    return 0
  fi
  if [ "$DRY" -eq 1 ]; then printf '  [dry-run] %s --uninstall -n\n' "$SL_INST"; return 0; fi
  printf '  %s --uninstall\n' "$SL_INST"
  sl_run --uninstall
  if [ "$SL_RC" -eq 0 ]; then SL_CHANGED=1; sl_show; else sl_fail --uninstall; fi
}

show_pending() {
  local i
  if [ "$MP_PENDING" -eq 1 ] || [ "${#PL_NAME[@]}" -gt 0 ]; then
    say "Upgrades available:"
  else
    say "Pending:"
  fi
  [ "$MP_PENDING" -eq 0 ] || say "  claude plugin marketplace update $MP_NAME    (refresh the catalog, then check versions again)"
  for ((i = 0; i < ${#PL_NAME[@]}; i++)); do
    say "  claude plugin update ${PL_NAME[i]}@$MP_NAME --scope $SCOPE    (${PL_NOTE[i]})"
  done
  for ((i = 0; i < ${#LEG_PENDING[@]}; i++)); do
    say "  claude plugin uninstall ${LEG_PENDING[i]}@$MP_NAME --scope $SCOPE    (no longer shipped by this marketplace)"
  done
  [ -z "$SL_PENDING" ] || say "  $SL_INST    ($SL_PENDING)"
}

# offer_upgrades: the one question, then the upgrades.
offer_upgrades() {
  local answer i
  [ "$NO_UPGRADE" -eq 0 ] || return 0
  [ "$MP_PENDING" -eq 1 ] || [ "${#PL_NAME[@]}" -gt 0 ] || [ "${#LEG_PENDING[@]}" -gt 0 ] || [ -n "$SL_PENDING" ] || return 0
  show_pending
  if [ "$DRY" -eq 1 ]; then
    if [ "$UPGRADE" -eq 1 ] || [ "$FORCE" -eq 1 ]; then answer=yes; else answer=ask; fi
    if [ "$answer" = ask ]; then
      say "  [dry-run] these would be offered in one question; nothing is asked or run."
      [ -z "$SL_PENDING" ] || sl_dry_line
      return 0
    fi
  else
    decide
    answer="$ANSWER"
  fi
  case "$answer" in
    no)
      if [ "$MP_PENDING" -eq 1 ] || [ "${#PL_NAME[@]}" -gt 0 ]; then say "Upgrades left as they are."
      elif [ "${#LEG_PENDING[@]}" -gt 0 ]; then say "Leftover plugins left installed."
      else say "Status line left as it is."; fi
      return 0 ;;
    report)
      say "Not run: there is no terminal to ask on. Run the commands above, or run setup.sh --upgrade."
      return 0 ;;
  esac
  if [ "$MP_PENDING" -eq 1 ]; then
    if run_claude plugin marketplace update "$MP_NAME" && [ "$DRY" -eq 0 ]; then
      CHANGED=1
      load_state
      classify 0
      [ "${#PL_NAME[@]}" -gt 0 ] || say "  after the refresh every plugin matches the catalog"
    fi
  fi
  for ((i = 0; i < ${#PL_NAME[@]}; i++)); do
    run_claude plugin update "${PL_NAME[i]}@$MP_NAME" --scope "$SCOPE" && CHANGED=1
  done
  for ((i = 0; i < ${#LEG_PENDING[@]}; i++)); do
    run_claude plugin uninstall "${LEG_PENDING[i]}@$MP_NAME" --scope "$SCOPE" && CHANGED=1
  done
  sl_install
}

main_install() {
  local i
  say "gu setup: marketplace $MP_NAME, user scope"
  move_old
  read_marketplace || die "cannot read the marketplaces"
  if [ -n "$MP_SRC" ] && ! mp_matches; then
    swap_source || return 0
  fi
  if [ -z "$MP_SRC" ]; then
    say "marketplace $MP_NAME: not added; adding from $(describe_wanted)"
    local src="$ROOT"; [ "$FROM" = github ] && src="$GITHUB_SLUG"
    if ! run_claude plugin marketplace add "$src" --scope "$SCOPE"; then
      say "The marketplace was not added, so no plugin was touched."
      [ -z "$OLD_DETAIL" ] || say "The old source was removed first. To get it back: claude plugin marketplace add $OLD_DETAIL --scope $SCOPE"
      sl_prepare
      offer_upgrades
      return
    fi
    CHANGED=1
    if [ "$DRY" -eq 0 ]; then
      read_marketplace || die "cannot read the marketplaces after adding $MP_NAME"
    fi
  else
    say "marketplace $MP_NAME: already added from $(describe_added)"
    if [ "$FROM" = checkout ]; then
      note "  the catalog is read in place from the checkout: run git pull in $ROOT to refresh it"
    else
      [ "$NO_UPGRADE" -eq 1 ] || MP_PENDING=1
    fi
  fi
  load_state
  say "plugins:"
  classify 1
  for ((i = 0; i < ${#TO_INSTALL[@]}; i++)); do
    run_claude plugin install "${TO_INSTALL[i]}@$MP_NAME" --scope "$SCOPE" && CHANGED=1
  done
  sl_prepare
  offer_upgrades
}

main_uninstall() {
  local i n id
  say "gu setup: removing marketplace $MP_NAME and its plugins, user scope"
  [ -z "$MP_SRC" ] || check_source
  remove_old
  read_marketplace || die "cannot read the marketplaces"
  load_state
  for ((i = 0; i < ${#PNAMES[@]}; i++)); do
    n="${PNAMES[i]}"; wanted "$n" || continue
    id="$n@$MP_NAME"
    if [ -n "$(lookup "$INST_TSV" "$id")" ]; then
      run_claude plugin uninstall "$id" --scope "$SCOPE" && CHANGED=1
    else
      say "  $id: not installed"
    fi
  done
  if [ "$ONLY" = " " ]; then
    for ((i = 0; i < ${#LEGACY[@]}; i++)); do
      id="${LEGACY[i]}@$MP_NAME"
      [ -z "$(lookup "$INST_TSV" "$id")" ] || { run_claude plugin uninstall "$id" --scope "$SCOPE" && CHANGED=1; }
    done
  fi
  if [ "$ONLY" != " " ]; then
    say "marketplace $MP_NAME: kept, because --only limits this run"
  elif [ -z "$MP_SRC" ]; then
    say "marketplace $MP_NAME: not added"
  elif [ "$FAILS" -gt 0 ]; then
    say "marketplace $MP_NAME: kept, because an uninstall failed (run setup.sh --uninstall again)"
  else
    run_claude plugin marketplace remove "$MP_NAME" && CHANGED=1
  fi
  [ "$STATUSLINE" -eq 0 ] || sl_uninstall
}

main() {
  local uid
  parse_args "$@"
  uid="${GU_SETUP_UID:-$(id -u)}"
  [ "$uid" != 0 ] || die "refusing to run as root: user scope is the invoking user's ~/.claude, and root would install into its own"
  CLAUDE=$(command -v claude) || die "the claude CLI is not on PATH; install Claude Code first ($CLAUDE_DOCS_URL), then run setup.sh again"
  find_python || die "no usable python3 (one that runs: python3 -I -c 'import json')"
  ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || die "cannot find the folder of setup.sh"
  load_catalog
  load_setup
  read_marketplace || die "cannot read the marketplaces (claude plugin marketplace list --json failed)"
  if [ "$UNINSTALL" -eq 1 ]; then main_uninstall; else main_install; fi
  if [ "$DRY" -eq 0 ] && [ "$CHANGED" -eq 1 ]; then
    say "Restart your Claude Code sessions (or run /reload-plugins) to apply the changes."
  fi
  if [ "$DRY" -eq 0 ] && [ "$SL_CHANGED" -eq 1 ] && [ "$UNINSTALL" -eq 0 ]; then
    say "The status line appears on its next refresh."
  fi
  if [ "$SL_OTHER" -eq 1 ]; then
    say "setup.sh: the existing status line was left alone; run $STATUSLINE_SKILL to integrate it."
  fi
  if [ "$FAILS" -gt 0 ]; then
    say "setup.sh: $FAILS call(s) failed; the rest ran. Fix the cause and run setup.sh again."
    exit 1
  fi
  exit 0
}

main "$@"
