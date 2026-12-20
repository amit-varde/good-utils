#!/usr/bin/env bash
# =============================================================================
# File:        bootstrap.sh
# =============================================================================
#
# DESCRIPTION: Install everything this repository offers, from a checkout, in
#   one run. It adds nothing of its own to what setup.sh already does for the
#   Claude Code plugin; it runs setup.sh, then does the part setup.sh does not:
#
#     1  prerequisites   git, gh, python3 (min_python or newer), pyyaml and the
#                        claude CLI are checked and reported. For each one that
#                        is missing the install command is printed. Nothing is
#                        installed: that needs privileges this script does not
#                        ask for. A missing prerequisite does not stop the run.
#     2  the plugin      setup.sh (never re-implemented here): the marketplace
#                        gu by this checkout's full path, the plugin gu@good-utils at
#                        user scope, upgrades, a leftover gu-wtf plugin removed, a
#                        marketplace added from another source swapped after
#                        one question, and the gu status line as one more item
#                        of setup.sh's one question.
#     3  the commands    gu and each tool in bin/ linked into <prefix>/bin, but
#                        only when no gu is on PATH yet (--link forces it), so
#                        a gu from Homebrew or install.sh is never shadowed. The
#                        list of links is written before the first one is made.
#
#   Run it from the main checkout of good-utils, not from a worktree: the
#   marketplace and the links point into this folder and break when it is
#   removed. It says so when it finds itself in a worktree.
#
#   setup.yaml (beside this file; the subset lib/yaml-subset.bash accepts) holds
#   link_prefix and min_python. It also holds legacy_plugins and
#   legacy_marketplaces, which setup.sh reads.
#
# USAGE:       bootstrap.sh [options]
#              bootstrap.sh --uninstall [options]
#              bootstrap.sh -h | --help
#
# OPTIONS:     -f, --force-defaults the recommended answers in setup.sh's one
#                                   question (installs and upgrades; the status
#                                   line is installed). It does not answer the
#                                   marketplace swap: pass --replace-source.
#              -n, --dry-run        print every change, make none (setup.sh -n)
#              --uninstall          remove the links this script made (from its
#                                   list), then run setup.sh --uninstall, which
#                                   also removes a status line that is ours
#              --from checkout|github  the marketplace source for setup.sh
#                                   (default checkout). The links point into this
#                                   checkout either way.
#              --replace-source     answer yes to setup.sh's swap question
#              --prefix DIR         link into DIR/bin (default link_prefix)
#              --link               link even when a gu is on PATH
#              --no-link            do not link (and, with --uninstall, do not
#                                   remove links)
#              --no-plugin          do not run setup.sh
#              --no-statusline      do not offer the status line
#              -h, --help           this text
#
# ENVIRONMENT: GU_BOOTSTRAP_PYTHON  the interpreter checked as python3 (used by
#                                   the tests)
#              GU_BOOTSTRAP_UID     pretend to be this user id for the root
#                                   check (used by the tests; it can only make
#                                   the script refuse, never allow)
#              GU_FORCE=1           same as -f
#
# NEEDS:       bash 3.2 or newer. setup.sh needs the claude CLI and python3.
#
# EXIT:        0 everything asked for is done
#              1 not done: setup.sh failed or declined, a link could not be made,
#                or a prerequisite is missing (the rest still ran)
#              2 usage error
#
# STATE:       <prefix>/bin/<name>        symlinks, one per tool, each pointing
#                                         into this checkout
#              <prefix>/share/gu/bootstrap-links.txt
#                                         "<link><TAB><target>" per line; the
#                                         only record of what to remove. Written
#                                         through a temporary file and a rename.
#              plus what setup.sh changes in ~/.claude (its header). No other
#              state, no lock. Shell startup files are never edited.
#
# FAILURE MODES: every step checks before it acts, so a killed run is finished
#   by running it again. The list is written before the links, so a kill never
#   leaves a link the list does not name; it can leave names in the list whose
#   link does not exist yet, and --uninstall skips those. A name that is already
#   taken by a file or by a link that is not recorded here is left alone, counted
#   as a failure and named. --uninstall removes a link only when it is a symlink
#   to the target recorded for it. A failing setup.sh does not skip the links
#   and the other way round; the exit status is 1 and each cause is printed.
#   Recovery of a swapped marketplace is in setup.sh's header.
# =============================================================================
set -uo pipefail

# --- settings (not data a user changes; tests/test-bootstrap.sh checks them) -
SETUP_FILE="setup.yaml"
YAML_LIB="lib/yaml-subset.bash"
SETUP_SCRIPT="setup.sh"
GU_BIN="plugins/gu/bin/gu"          # under the checkout; the one command that is not in bin/
TOOLS_DIR="bin"                     # every executable file in it is linked
LIST_NAME="bootstrap-links.txt"     # in <prefix>/share/gu
CLAUDE_DOCS_URL="https://code.claude.com/docs"

# --- state of this run -------------------------------------------------------
ROOT=""
LINK_PREFIX=""      # from setup.yaml, or --prefix
MIN_PYTHON=""       # from setup.yaml
PREFIX_ARG=""
BINDIR=""
SHARE=""
LIST=""
FORCE=0
DRY=0
UNINSTALL=0
FROM=""
REPLACE=0
LINK_MODE="auto"    # auto, force or none
NO_PLUGIN=0
NO_STATUSLINE=0
FAILS=0
MISSING=0
LINKED=0            # links made this run
PYTHON_CMD=""

say()       { printf '%s\n' "$*"; }
die()       { printf 'bootstrap.sh: %s\n' "$*" >&2; exit 1; }
usage_err() { printf 'bootstrap.sh: %s\nTry: bootstrap.sh --help\n' "$*" >&2; exit 2; }

usage() {
  cat <<'EOF'
Install everything good-utils offers from this checkout: the Claude Code plugin
(through setup.sh), and the gu command and bin/ tools on your PATH.

usage: bootstrap.sh [options]
       bootstrap.sh --uninstall [options]

  -f, --force-defaults  the recommended answers in setup.sh's one question
                        (does not answer the marketplace swap)
  -n, --dry-run         print every change, make none
  --uninstall           remove the links made here, then run setup.sh --uninstall
  --from checkout|github  the marketplace source for setup.sh (default checkout)
  --replace-source      answer yes to setup.sh's swap question
  --prefix DIR          link into DIR/bin (default: link_prefix in setup.yaml)
  --link                link even when a gu is already on PATH
  --no-link             do not link (nor remove links with --uninstall)
  --no-plugin           do not run setup.sh
  --no-statusline       do not offer the status line
  -h, --help            this text

Prerequisites (git, gh, python3, pyyaml, claude) are checked and reported, never
installed. Run it from the main checkout, not from a worktree.
Exit: 0 done, 1 not done (the reason is printed), 2 usage error.
EOF
}

parse_args() {
  local v
  while [ $# -gt 0 ]; do
    case "$1" in
      -f|--force-defaults) FORCE=1 ;;
      -n|--dry-run)        DRY=1 ;;
      --uninstall)         UNINSTALL=1 ;;
      --replace-source)    REPLACE=1 ;;
      --link)              LINK_MODE=force ;;
      --no-link)           LINK_MODE=none ;;
      --no-plugin)         NO_PLUGIN=1 ;;
      --no-statusline)     NO_STATUSLINE=1 ;;
      --from|--from=*|--prefix|--prefix=*)
        case "$1" in
          *=*) v="${1#*=}" ;;
          *)   [ $# -gt 1 ] || usage_err "$1 needs a value"; v="$2" ;;
        esac
        case "$1" in
          --from|--from=*)
            case "$v" in
              checkout|github) FROM="$v" ;;
              *) usage_err "--from takes checkout or github, not: $v" ;;
            esac ;;
          *)
            [ -n "$v" ] || usage_err "--prefix needs a directory"
            case "$v" in /*) ;; *) usage_err "--prefix needs an absolute path, not: $v" ;; esac
            case "$v" in *$'\n'*) usage_err "--prefix must not hold a line break" ;; esac
            PREFIX_ARG="$v" ;;
        esac
        case "$1" in *=*) ;; *) shift ;; esac ;;
      -h|--help) usage; exit 0 ;;
      *)         usage_err "unknown argument: $1" ;;
    esac
    shift
  done
  [ "${GU_FORCE:-}" = 1 ] && FORCE=1
  if [ "$UNINSTALL" -eq 1 ] && { [ "$REPLACE" -eq 1 ] || [ "$LINK_MODE" = force ]; }; then
    usage_err "--uninstall takes no --replace-source and no --link"
  fi
}

# load_conf: link_prefix and min_python from setup.yaml, with the shared parser.
# Strict: an unknown key or a bad value stops the run before anything changes.
load_conf() {
  local out k v
  [ -f "$ROOT/$SETUP_FILE" ] || die "no $SETUP_FILE next to bootstrap.sh; run it from a good-utils checkout"
  [ -f "$ROOT/$YAML_LIB" ] || die "no $YAML_LIB in this checkout"
  # shellcheck source=lib/yaml-subset.bash
  . "$ROOT/$YAML_LIB" || die "cannot load $ROOT/$YAML_LIB"
  out=$(yaml_subset_parse "$ROOT/$SETUP_FILE" 1) || die "cannot read $ROOT/$SETUP_FILE (the line is named above)"
  while IFS=$'\t' read -r k v; do
    [ -n "$k" ] || continue
    case "$k" in
      link_prefix) LINK_PREFIX="$v" ;;
      min_python)  MIN_PYTHON="$v" ;;
      legacy_plugins\[\]|legacy_marketplaces\[\]) ;;   # setup.sh's
      *) die "$SETUP_FILE: unknown key: $k" ;;
    esac
  done <<EOF
$out
EOF
  [ -n "$LINK_PREFIX" ] || die "$SETUP_FILE: link_prefix is not set"
  [[ $MIN_PYTHON =~ ^[0-9]+\.[0-9]+$ ]] || die "$SETUP_FILE: min_python must look like 3.11, not: ${MIN_PYTHON:-unset}"
  case "$LINK_PREFIX" in
    \~/*) [ -n "${HOME:-}" ] || die "HOME is not set; pass --prefix DIR"; LINK_PREFIX="$HOME/${LINK_PREFIX#\~/}" ;;
  esac
  case "$LINK_PREFIX" in /*) ;; *) die "$SETUP_FILE: link_prefix must be absolute or start with ~/, not: $LINK_PREFIX" ;; esac
}

set_paths() {
  local p="${PREFIX_ARG:-$LINK_PREFIX}"
  while [ "$p" != / ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
  BINDIR="$p/bin"
  SHARE="$p/share/gu"
  LIST="$SHARE/$LIST_NAME"
}

# --- 1  prerequisites --------------------------------------------------------
# install_cmd TOOL: the command that installs TOOL on this operating system.
install_cmd() {
  local os
  os=$(uname -s 2>/dev/null || echo unknown)
  case "$os:$1" in
    Darwin:git)    echo "brew install git" ;;
    Darwin:gh)     echo "brew install gh" ;;
    Darwin:python) echo "brew install python@$MIN_PYTHON" ;;
    Linux:git)     echo "sudo apt-get install -y git    (Debian or Ubuntu)" ;;
    Linux:gh)      echo "sudo apt-get install -y gh    (Debian or Ubuntu; other systems: https://github.com/cli/cli#installation)" ;;
    Linux:python)  echo "sudo apt-get install -y python3    (Debian or Ubuntu; it must be $MIN_PYTHON or newer)" ;;
    *:pyyaml)      echo "$PYTHON_CMD -m pip install --user pyyaml    (in a virtual environment if pip reports externally-managed-environment)" ;;
    *:claude)      echo "see $CLAUDE_DOCS_URL" ;;
    *)             echo "install $1 with your package manager" ;;
  esac
}

# prereq_missing TOOL WHY: report one missing prerequisite.
prereq_missing() {
  MISSING=$((MISSING + 1))
  say "  MISSING $1: $2"
  say "          install: $(install_cmd "$1")"
}

check_prereqs() {
  local ver major minor wmaj wmin
  PYTHON_CMD="${GU_BOOTSTRAP_PYTHON:-python3}"
  say "prerequisites:"
  if command -v git >/dev/null 2>&1; then say "  ok   git: $(command -v git)"; else prereq_missing git "not on PATH"; fi
  if command -v gh >/dev/null 2>&1; then say "  ok   gh: $(command -v gh)"; else prereq_missing gh "not on PATH"; fi
  if ! command -v "$PYTHON_CMD" >/dev/null 2>&1; then
    prereq_missing python "python3 is not on PATH"
    prereq_missing pyyaml "needs python3 first"
  else
    ver=$("$PYTHON_CMD" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null) || ver=""
    if [[ $ver =~ ^[0-9]+\.[0-9]+$ ]]; then
      major=${ver%%.*}; minor=${ver#*.}; wmaj=${MIN_PYTHON%%.*}; wmin=${MIN_PYTHON#*.}
      if [ "$major" -gt "$wmaj" ] || { [ "$major" -eq "$wmaj" ] && [ "$minor" -ge "$wmin" ]; }; then
        say "  ok   python3 $ver: $(command -v "$PYTHON_CMD")"
      else
        prereq_missing python "python3 is $ver, $MIN_PYTHON or newer is needed"
      fi
    else
      prereq_missing python "cannot read the version of $PYTHON_CMD"
    fi
    if "$PYTHON_CMD" -c 'import yaml' >/dev/null 2>&1; then say "  ok   pyyaml"; else prereq_missing pyyaml "python3 cannot import yaml"; fi
  fi
  if command -v claude >/dev/null 2>&1; then say "  ok   claude: $(command -v claude)"; else prereq_missing claude "not on PATH (setup.sh needs it)"; fi
}

# --- 2  the plugin -----------------------------------------------------------
run_setup() {
  local args=() rc
  [ "$FORCE" -eq 0 ] || args[${#args[@]}]=-f
  [ "$DRY" -eq 0 ] || args[${#args[@]}]=-n
  [ -z "$FROM" ] || { args[${#args[@]}]=--from; args[${#args[@]}]="$FROM"; }
  [ "$REPLACE" -eq 0 ] || args[${#args[@]}]=--replace-source
  [ "$NO_STATUSLINE" -eq 1 ] || args[${#args[@]}]=--statusline
  say
  say "plugin: $SETUP_SCRIPT ${args[*]+${args[*]}}"
  "${BASH:-bash}" "$ROOT/$SETUP_SCRIPT" ${args[@]+"${args[@]}"}
  rc=$?
  if [ "$rc" -ne 0 ]; then
    FAILS=$((FAILS + 1))
    say "bootstrap.sh: $SETUP_SCRIPT exited $rc; its output above says why. The rest of this run goes on."
  fi
}

run_setup_uninstall() {
  local args=(--uninstall) rc
  [ "$DRY" -eq 0 ] || args[${#args[@]}]=-n
  [ -z "$FROM" ] || { args[${#args[@]}]=--from; args[${#args[@]}]="$FROM"; }
  [ "$NO_STATUSLINE" -eq 1 ] || args[${#args[@]}]=--statusline
  say
  say "plugin: $SETUP_SCRIPT ${args[*]}"
  "${BASH:-bash}" "$ROOT/$SETUP_SCRIPT" "${args[@]}"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    FAILS=$((FAILS + 1))
    say "bootstrap.sh: $SETUP_SCRIPT exited $rc; its output above says why."
  fi
}

# --- 3  the commands ---------------------------------------------------------
# link_pairs: print "<link><TAB><target>" for gu and every executable in bin/.
link_pairs() {
  local f n
  [ -x "$ROOT/$GU_BIN" ] && printf '%s\t%s\n' "$BINDIR/gu" "$ROOT/$GU_BIN"
  for f in "$ROOT/$TOOLS_DIR"/*; do
    [ -f "$f" ] && [ -x "$f" ] || continue
    n=${f##*/}
    printf '%s\t%s\n' "$BINDIR/$n" "$f"
  done
}

# recorded_target LINK: the target OLD_RECORDS (the list as it was before this
# run rewrote it) holds for LINK, or nothing.
OLD_RECORDS=""
recorded_target() {
  printf '%s\n' "$OLD_RECORDS" | awk -F'\t' -v k="$1" '$1 == k { t = $2 } END { if (t != "") print t }'
}

# write_list PAIRS: merge PAIRS into the list (new entries replace old ones for
# the same link) through a temporary file and a rename.
write_list() {
  local pairs="$1" tmp new
  mkdir -p "$SHARE" || return 1
  tmp="$LIST.tmp.$$"; new="$LIST.new.$$"
  printf '%s\n' "$pairs" > "$new" || return 1
  { if [ -f "$LIST" ]; then awk -F'\t' 'NR == FNR { n[$1] = 1; next } NF == 2 && !($1 in n)' "$new" "$LIST"; fi
    cat "$new"; } > "$tmp" && mv "$tmp" "$LIST"
  local rc=$?
  rm -f "$new" "$tmp"
  return $rc
}

do_links() {
  local pairs gu_found link target cur rec
  say
  say "commands: gu and the tools in $TOOLS_DIR/ into $BINDIR"
  case "$LINK_MODE" in
    none) say "  not linking (--no-link)"; return 0 ;;
  esac
  gu_found=$(command -v gu 2>/dev/null || true)
  if [ -n "$gu_found" ] && [ "$gu_found" != "$BINDIR/gu" ] && [ "$LINK_MODE" != force ]; then
    say "  a gu is already on PATH: $gu_found"
    say "  not linking, so it is not shadowed. Run bootstrap.sh --link to link anyway."
    return 0
  fi
  pairs=$(link_pairs)
  if [ -z "$pairs" ]; then
    FAILS=$((FAILS + 1))
    say "  nothing to link: no $GU_BIN and no executable in $TOOLS_DIR/ under $ROOT"
    return 0
  fi
  if [ "$DRY" -eq 1 ]; then
    say "  [dry-run] write the list $LIST, then:"
    while IFS=$'\t' read -r link target; do say "  [dry-run] ln -s $target $link"; done <<EOF
$pairs
EOF
    return 0
  fi
  if ! mkdir -p "$BINDIR"; then
    FAILS=$((FAILS + 1)); say "  cannot create $BINDIR"; return 0
  fi
  OLD_RECORDS=""
  [ ! -f "$LIST" ] || OLD_RECORDS=$(cat "$LIST")
  if ! write_list "$pairs"; then
    FAILS=$((FAILS + 1)); say "  cannot write the list $LIST; no link was made"; return 0
  fi
  while IFS=$'\t' read -r link target; do
    if [ -L "$link" ]; then
      cur=$(readlink "$link")
      if [ "$cur" = "$target" ]; then say "  already linked: ${link##*/}"; continue; fi
      rec=$(recorded_target "$link")
      if [ -n "$rec" ] && [ "$cur" = "$rec" ] && [ "$rec" != "$target" ]; then
        # ours, from another checkout: point it here (the list already names the new target).
        if ln -sfn "$target" "$link"; then say "  relinked: ${link##*/} (was $cur)"; LINKED=$((LINKED + 1)); else FAILS=$((FAILS + 1)); say "  FAILED to relink $link"; fi
        continue
      fi
      FAILS=$((FAILS + 1)); say "  left alone: $link is a link to $cur, which this script did not make"
    elif [ -e "$link" ]; then
      FAILS=$((FAILS + 1)); say "  left alone: $link exists and is not a link"
    else
      if ln -s "$target" "$link"; then say "  linked: ${link##*/}"; LINKED=$((LINKED + 1)); else FAILS=$((FAILS + 1)); say "  FAILED to link $link"; fi
    fi
  done <<EOF
$pairs
EOF
  case ":$PATH:" in
    *":$BINDIR:"*) ;;
    *) say "  $BINDIR is not on PATH. Add it in your shell startup file: export PATH=\"$BINDIR:\$PATH\""
       say "  (this script edits no startup file)" ;;
  esac
}

undo_links() {
  local link target cur removed=0
  say
  say "commands: removing the links listed in $LIST"
  [ "$LINK_MODE" != none ] || { say "  not removing (--no-link)"; return 0; }
  if [ ! -f "$LIST" ]; then say "  no list, so no link was made here"; return 0; fi
  while IFS=$'\t' read -r link target; do
    [ -n "$link" ] || continue
    if [ -L "$link" ]; then
      cur=$(readlink "$link")
      if [ "$cur" = "$target" ]; then
        if [ "$DRY" -eq 1 ]; then say "  [dry-run] rm $link"; removed=$((removed + 1)); continue; fi
        if rm -f "$link"; then say "  removed: ${link##*/}"; removed=$((removed + 1)); else FAILS=$((FAILS + 1)); say "  FAILED to remove $link"; fi
      else
        say "  left alone: $link now points to $cur, not to $target"
      fi
    elif [ -e "$link" ]; then
      say "  left alone: $link is not a link"
    fi
  done < "$LIST"
  if [ "$DRY" -eq 1 ]; then say "  [dry-run] rm $LIST"; return 0; fi
  if [ "$FAILS" -eq 0 ]; then
    rm -f "$LIST" && rmdir "$SHARE" 2>/dev/null
  else
    say "  the list stays, because a removal failed; run bootstrap.sh --uninstall again"
  fi
  return 0
}

main() {
  local uid
  parse_args "$@"
  uid="${GU_BOOTSTRAP_UID:-$(id -u)}"
  [ "$uid" != 0 ] || die "refusing to run as root: user scope and the links belong to the invoking user"
  ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || die "cannot find the folder of bootstrap.sh"
  load_conf
  set_paths
  case "$ROOT" in
    */.claude/worktrees/*)
      say "bootstrap.sh: warning: this checkout is a worktree, $ROOT."
      say "  The marketplace and the links would point into it and break when it is removed."
      say "  Run bootstrap.sh from the main checkout instead." ;;
  esac

  if [ "$UNINSTALL" -eq 1 ]; then
    say "bootstrap: removing what bootstrap.sh installed from $ROOT"
    undo_links
    [ "$NO_PLUGIN" -eq 1 ] || run_setup_uninstall
  else
    say "bootstrap: installing from $ROOT"
    check_prereqs
    [ "$NO_PLUGIN" -eq 1 ] || run_setup
    do_links
  fi

  say
  if [ "$MISSING" -gt 0 ]; then
    say "bootstrap.sh: $MISSING prerequisite(s) are missing; the install commands are above."
  fi
  if [ "$FAILS" -gt 0 ]; then
    say "bootstrap.sh: $FAILS step(s) did not finish; each is named above. Fix the cause and run bootstrap.sh again."
  fi
  if [ "$FAILS" -gt 0 ] || [ "$MISSING" -gt 0 ]; then exit 1; fi
  if [ "$DRY" -eq 1 ]; then say "bootstrap.sh: dry run, nothing was changed."; else say "bootstrap.sh: done."; fi
  exit 0
}

main "$@"
