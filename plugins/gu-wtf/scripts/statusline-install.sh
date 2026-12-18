#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        plugins/gu-wtf/scripts/statusline-install.sh
# DESCRIPTION: The one implementation that installs, refreshes and removes the
#   gu-wtf status line in the user's Claude Code settings. Both entry points
#   call it: the /gu-wtf:statusline skill and `setup.sh --statusline`.
#
#   A plugin's install folder changes with every version, so the statusLine
#   command cannot point into it. This script copies statusline.sh and
#   hook-json.sh from its own folder (found through any symlinks) to
#   <config dir>/gu-wtf/ and points the statusLine command there:
#
#     <config dir>            ${CLAUDE_CONFIG_DIR:-$HOME/.claude}; it must be absolute
#     <config dir>/settings.json   the user settings file; only its statusLine
#                             key is ever changed
#     <config dir>/gu-wtf/    statusline.sh, hook-json.sh, VERSION (the plugin
#                             version from ../.claude-plugin/plugin.json, or
#                             "unknown"), and with --compose or --replace
#                             previous-statusline.json (the statusLine object
#                             that was there before, saved verbatim); with
#                             --compose also statusline-compose.sh
#
#   States, as --status prints them:
#     state: none     settings.json has no statusLine key (or does not exist)
#     state: ours     its command is <config dir>/gu-wtf/statusline.sh or
#                     statusline-compose.sh (the form this script writes)
#     state: other    anything else
#     files: current  both copied files are byte-equal to the ones next to
#                     this script, VERSION matches, and in compose mode
#                     statusline-compose.sh is what this version generates
#     files: stale    present but different (after a plugin update)
#     files: missing  not installed
#
#   What each mode does, by state:
#     (install)    none: copy the files, set statusLine. ours: refresh stale
#                  files, else change nothing. other: REFUSE (exit 3), show the
#                  existing statusLine and the commands that integrate it;
#                  nothing is written, not even the folder.
#     --compose    other: save the existing statusLine, install
#                  statusline-compose.sh, point the command at it; the other
#                  keys of the old object (padding, refreshInterval, ...) are
#                  kept. none: a plain install. ours: refresh.
#     --replace    other: save the existing statusLine, set ours. none: a
#                  plain install. ours (compose): switch to plain, keep the save.
#     --uninstall  ours: put the saved statusLine back (or remove the key when
#                  none was saved), then remove the folder. none or other: the
#                  statusLine is left alone; a folder a stopped run left behind
#                  is cleaned (previous-statusline.json is kept unless it
#                  equals the current statusLine).
#
#   The compose wrapper reads stdin once, runs the saved command with `sh -c`
#   and the same stdin and environment, keeps its first output line (cut at 500
#   characters), and prints "<that line> | <our line>". When the saved command
#   fails, prints nothing, or runs past 2 seconds, only our line is printed.
#   The watchdog uses process groups (set -m), so a slow command and anything
#   it started are killed; the wrapper always exits 0. This installer only
#   stores the saved command; it never runs it.
#
#   settings.json is edited by python3 -I (found by hook-json.sh's hj_python),
#   with every value passed through argv or the environment, never pasted into
#   the python source. It refuses a file that is not a JSON object (and NaN,
#   Infinity, a duplicate key, text that is not UTF-8), keeps every other key
#   and the key order, writes indent 2 with a trailing newline, ensure_ascii
#   off. When settings.json is a symlink, the file it points at is rewritten
#   and the link stays.
#
#   Bash 3.2 compatible (macOS /bin/bash): no mapfile, no ${var,,}, no
#   readlink -f, no here-documents.
# USAGE:       statusline-install.sh [-n|--dry-run] [--preview]
#              statusline-install.sh [-n|--dry-run] [--preview] --compose
#              statusline-install.sh [-n|--dry-run] [--preview] --replace
#              statusline-install.sh [-n|--dry-run] [--preview] --uninstall
#              statusline-install.sh --status
#              statusline-install.sh -h | --help
# OPTIONS:     --status     print state, files, command and settings lines; change nothing
#              --preview    print the statusLine change as a diff and the files
#                           the mode would write; write nothing; exit 0 (a
#                           refusal is described, not an error)
#              -n, --dry-run  print every file write and the settings change;
#                           write nothing; the exit status is the one the real
#                           run would have
#              --compose, --replace, --uninstall   see above (at most one)
# ENV:         CLAUDE_CONFIG_DIR   the Claude Code config folder (default
#                                  $HOME/.claude); must be an absolute path
#              GU_WTF_PYTHON_CANDIDATES   see hook-json.sh (tests only)
# EXIT:        0 done, or nothing to do
#              1 failure: settings.json is not valid JSON or not an object, a
#                file cannot be read or written, no usable python3, a source
#                file is missing, --compose on a statusLine without a command
#                string, or a different saved statusLine is in the way
#                (each prints "statusline-install: <what>" on stderr)
#              2 usage error
#              3 refused: a statusLine that is not ours exists and no mode was given
# OUTPUT:      --status: four "key: value" lines (state, files, command,
#              settings). Other modes: one line per action on stdout. Nothing
#              from settings.json beyond the statusLine object is ever printed.
# STATE:       Writes only <config dir>/gu-wtf/ and <config dir>/settings.json
#              (plus settings.json.bak.<YYYYmmddHHMMSS>[.N] backups). Before the
#              one settings change of a run it copies settings.json to a new
#              backup name (never an existing one), with the same mode. A new
#              settings.json gets mode 0600; an existing one keeps its mode.
#              Every file is written to a temp file in the same folder and
#              renamed, so each file is either old or new, never half written.
#              Backups are never removed by this script.
# FAILURE MODES:
#   - Order: files first, then settings.json. A stop between the two leaves
#     unused files in <config dir>/gu-wtf/ and the old settings.json; running
#     the same command again finishes the job (every step is idempotent).
#   - A stop during --uninstall after the settings change and before the folder
#     is removed leaves the folder; running --uninstall again removes it.
#   - A failed write leaves the old settings.json and (when the backup was
#     made) the backup; a stray .settings.json.*.tmp may remain after a kill
#     and can be deleted; so may a <file>.tmp.<pid> in <config dir>/gu-wtf/.
#   - Invalid JSON is refused as "file:line: reason" and the file is untouched.
#   - Two runs at once: each makes its own backup; the last rename wins.
#   - Recovery by hand: copy the newest settings.json.bak.* back over
#     settings.json, and delete <config dir>/gu-wtf/.
#   - The compose wrapper never fails a refresh: any error shows our line alone.
# -----------------------------------------------------------------------------
set -uo pipefail

# --- settings (not data a user changes; tests/test-gu-wtf.sh checks them) ----
SL_ME="statusline-install"
SL_FOLDER="gu-wtf"                       # under the config dir
SL_COPY_FILES="statusline.sh hook-json.sh"
SL_COMPOSE_WAIT=2                        # seconds the compose wrapper waits
SL_COMPOSE_MAX=500                       # characters kept of the previous line

say() { printf '%s\n' "$*"; }
die() { printf '%s: %s\n' "$SL_ME" "$*" >&2; exit 1; }
usage_err() { printf '%s: %s\nTry: statusline-install.sh --help\n' "$SL_ME" "$*" >&2; exit 2; }

usage() {
  printf '%s\n' \
    "Install, refresh or remove the gu-wtf status line in Claude Code's user settings." \
    "" \
    "usage: statusline-install.sh [-n|--dry-run] [--preview] [--compose|--replace|--uninstall]" \
    "       statusline-install.sh --status" \
    "" \
    "  (no mode)     install; refuses (exit 3) when another statusLine exists" \
    "  --compose     keep the existing status line and append ours after \" | \"" \
    "  --replace     save the existing status line and use ours instead" \
    "  --uninstall   restore the saved status line (or remove ours) and the files" \
    "  --status      print state (none|ours|other), files (current|stale|missing)," \
    "                command and settings; change nothing" \
    "  --preview     show the statusLine change as a diff and the files; write nothing" \
    "  -n, --dry-run print every write; write nothing" \
    "  -h, --help    this text" \
    "" \
    "Config folder: \${CLAUDE_CONFIG_DIR:-\$HOME/.claude}. Every settings change" \
    "is preceded by a backup, settings.json.bak.<timestamp>." \
    "Exit: 0 done or nothing to do, 1 failure, 2 usage error, 3 refused."
}

# --- python: every JSON read and write ---------------------------------------
# python3 -I -c "$SL_PY" COMMAND ARGS... ; data comes from argv and these
# variables: SL_PLAIN, SL_COMPOSE (newline-separated commands that count as
# ours), SL_CMD (the command to set), SL_PREV (path of previous-statusline.json),
# SL_DRY (1: print, do not write). Every failure prints one
# "statusline-install: ..." line on stderr and exits 1; exit 5 is "a different
# saved statusLine is in the way".
#   inspect SETTINGS        exists, state, kind, compose_ok, command lines
#   show SETTINGS           the statusLine object as {"statusLine": ...}
#   save-previous SETTINGS DEST   write the statusLine value to DEST (atomic),
#                           or confirm DEST already holds the same value
#   prev-command FILE       the command string of a saved statusLine
#   same-previous SETTINGS FILE   exit 0 when FILE holds the current statusLine
#   apply SETTINGS ACTION   ACTION: plain | compose | restore | remove
#   version PLUGIN_JSON     the "version" string, or "unknown"
SL_PY='
import difflib, json, os, sys, tempfile, time

ME = "statusline-install"


def fail(msg, code=1):
    sys.stderr.write(ME + ": " + msg + "\n")
    sys.exit(code)


def no_constant(name):
    raise ValueError("not valid JSON: " + name)


def no_duplicates(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise ValueError("duplicate key " + json.dumps(key, ensure_ascii=False))
        out[key] = value
    return out


def parse(path, raw):
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        fail("%s:1: not UTF-8 text" % path)
    try:
        return json.loads(text, object_pairs_hook=no_duplicates, parse_constant=no_constant)
    except json.JSONDecodeError as exc:
        fail("%s:%d: invalid JSON: %s" % (path, exc.lineno, exc.msg))
    except ValueError as exc:
        fail("%s: %s" % (path, exc))


def read_raw(path):
    try:
        with open(path, "rb") as fh:
            return fh.read()
    except FileNotFoundError:
        return None
    except OSError as exc:
        fail("%s: cannot read: %s" % (path, exc.strerror))


def load_settings(path):
    """(exists, data). A missing file is an empty object; anything that is not
    a JSON object stops the run with file:line: reason."""
    raw = read_raw(path)
    if raw is None:
        return False, {}
    data = parse(path, raw)
    if not isinstance(data, dict):
        fail("%s:1: not a JSON object (the top level is a %s)" % (path, type(data).__name__))
    return True, data


def load_value(path):
    raw = read_raw(path)
    if raw is None:
        fail("%s: missing" % path)
    return parse(path, raw)


def env_list(name):
    return [line for line in os.environ.get(name, "").split("\n") if line]


def classify(data):
    if "statusLine" not in data:
        return "none", "-", None
    line = data["statusLine"]
    cmd = line.get("command") if isinstance(line, dict) else None
    if isinstance(cmd, str) and cmd in env_list("SL_PLAIN"):
        return "ours", "plain", cmd
    if isinstance(cmd, str) and cmd in env_list("SL_COMPOSE"):
        return "ours", "compose", cmd
    return "other", "-", cmd


def display(cmd):
    if not isinstance(cmd, str):
        return "-"
    if any(ord(c) < 32 for c in cmd):
        return json.dumps(cmd, ensure_ascii=False)
    return cmd


def render(value):
    return json.dumps(value, indent=2, ensure_ascii=False) + "\n"


def write_atomic(path, text, mode):
    """Write text to a temp file next to path, then rename it over path. When
    path is a symlink, the file it points at is replaced and the link stays."""
    target = os.path.realpath(path) if os.path.islink(path) else path
    folder = os.path.dirname(os.path.abspath(target))
    fd, tmp = tempfile.mkstemp(prefix="." + os.path.basename(target) + ".", suffix=".tmp", dir=folder)
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(text.encode("utf-8"))
            fh.flush()
            os.fchmod(fh.fileno(), mode)
            os.fsync(fh.fileno())
        os.replace(tmp, target)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def backup(path):
    """Copy path to path.bak.<stamp>[.N], never over an existing name."""
    raw = read_raw(path)
    mode = os.stat(path).st_mode & 0o7777
    base = "%s.bak.%s" % (path, time.strftime("%Y%m%d%H%M%S"))
    for n in range(0, 1000):
        name = base if n == 0 else "%s.%d" % (base, n)
        try:
            fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            continue
        with os.fdopen(fd, "wb") as fh:
            fh.write(raw)
            fh.flush()
            os.fchmod(fh.fileno(), mode)
            os.fsync(fh.fileno())
        return name
    fail("%s: no free backup name" % base)


def diff(path, old, new):
    before = render({"statusLine": old["statusLine"]}).splitlines() if "statusLine" in old else []
    after = render({"statusLine": new["statusLine"]}).splitlines() if "statusLine" in new else []
    lines = difflib.unified_diff(before, after, path + " statusLine (before)",
                                 path + " statusLine (after)", lineterm="")
    return "\n".join(lines)


def replaced(data, value):
    """data with statusLine set to value, in place when present, else last."""
    out = {}
    for key, old in data.items():
        out[key] = value if key == "statusLine" else old
    if "statusLine" not in out:
        out["statusLine"] = value
    return out


def main(argv):
    cmd = argv[1]
    if cmd == "inspect":
        exists, data = load_settings(argv[2])
        state, kind, line_cmd = classify(data)
        line = data.get("statusLine")
        ok = isinstance(line, dict) and isinstance(line.get("command"), str) and line["command"].strip() != ""
        sys.stdout.write("exists: %s\nstate: %s\nkind: %s\ncompose_ok: %s\ncommand: %s\n" % (
            "yes" if exists else "no", state, kind, "yes" if ok else "no", display(line_cmd)))
    elif cmd == "show":
        _, data = load_settings(argv[2])
        if "statusLine" in data:
            sys.stdout.write(render({"statusLine": data["statusLine"]}))
    elif cmd == "save-previous":
        _, data = load_settings(argv[2])
        if "statusLine" not in data:
            fail("%s: no statusLine to save" % argv[2])
        dest = argv[3]
        if os.path.lexists(dest):
            if load_value(dest) == data["statusLine"]:
                sys.stdout.write("kept: %s (already holds this statusLine)\n" % dest)
                return
            fail("%s holds a different saved statusLine; restore it with --uninstall "
                 "or move it away first" % dest, 5)
        if os.environ.get("SL_DRY") == "1":
            sys.stdout.write("would write: %s\n" % dest)
            return
        write_atomic(dest, render(data["statusLine"]), 0o600)
        sys.stdout.write("wrote: %s\n" % dest)
    elif cmd == "prev-command":
        value = load_value(argv[2])
        line = value.get("command") if isinstance(value, dict) else None
        if not isinstance(line, str) or line.strip() == "":
            fail("%s: the saved statusLine has no command string" % argv[2])
        sys.stdout.write(line)
    elif cmd == "same-previous":
        _, data = load_settings(argv[2])
        sys.exit(0 if "statusLine" in data and load_value(argv[3]) == data["statusLine"] else 1)
    elif cmd == "apply":
        path, action = argv[2], argv[3]
        exists, data = load_settings(path)
        if action == "plain":
            new = replaced(data, {"type": "command", "command": os.environ["SL_CMD"]})
        elif action == "compose":
            # The line being wrapped is the one in settings.json now; the
            # caller saved the same value to previous-statusline.json first.
            prev = data.get("statusLine")
            value = {}
            for key, old in (prev.items() if isinstance(prev, dict) else []):
                value[key] = old
            value["type"] = "command"
            value["command"] = os.environ["SL_CMD"]
            new = replaced(data, value)
        elif action == "restore":
            new = replaced(data, load_value(os.environ["SL_PREV"]))
        elif action == "remove":
            new = dict((k, v) for k, v in data.items() if k != "statusLine")
        else:
            fail("unknown action " + action)
        if exists and new == data and list(new) == list(data):
            sys.stdout.write("settings: unchanged (%s)\n" % path)
            return
        change = diff(path, data, new)
        if change:
            sys.stdout.write(change + "\n")
        if os.environ.get("SL_DRY") == "1":
            if exists:
                sys.stdout.write("would back up: %s to %s.bak.<timestamp>\n" % (path, path))
            sys.stdout.write("would write: %s\n" % path)
            return
        mode = 0o600
        if exists:
            mode = os.stat(path).st_mode & 0o7777
            sys.stdout.write("backup: %s\n" % backup(path))
        write_atomic(path, render(new), mode)
        sys.stdout.write("wrote: %s\n" % path)
    elif cmd == "version":
        raw = read_raw(argv[2])
        try:
            value = json.loads(raw.decode("utf-8")).get("version") if raw is not None else None
        except Exception:
            value = None
        ok = isinstance(value, str) and value and all(32 < ord(c) < 127 for c in value)
        sys.stdout.write((value if ok else "unknown") + "\n")
    else:
        fail("unknown python command " + cmd)


try:
    main(sys.argv)
except SystemExit:
    raise
except OSError as exc:
    fail("%s: %s" % (exc.filename or "file", exc.strerror or exc))
except BaseException as exc:
    fail("unexpected error: %s" % exc)
'

# --- where things are --------------------------------------------------------
# _sl_dir PATH: the physical folder holding PATH's real file, following
# symlinks one hop at a time (no readlink -f on macOS bash 3.2).
_sl_dir() {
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

# _sl_quote PATH: PATH as one shell word. statusLine.command runs in a shell,
# so a path with a space or a quote must be quoted. A plain path stays bare.
_sl_quote() {
  local p="$1" q="'\\''"
  case $p in
    *[!A-Za-z0-9_./+:@%=,-]*) printf "'%s'" "${p//\'/$q}" ;;
    *) printf '%s' "$p" ;;
  esac
}

# --- the compose wrapper -----------------------------------------------------
# _sl_compose_text PREVIOUS_COMMAND: print the text of statusline-compose.sh.
# Both values are written with printf %q, so the wrapper reads them back as
# data, never as code.
# shellcheck disable=SC2016 # the wrapper text is literal on purpose
_sl_compose_text() {
  local prev="$1"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    '# statusline-compose.sh: written by gu-wtf statusline-install.sh --compose.' \
    '# Do not edit: --compose rewrites it and --uninstall removes it.' \
    '# Runs the status line command you had before (saved, as it was, in' \
    '# previous-statusline.json next to this file) with the same stdin and' \
    '# environment, keeps its first output line, and prints' \
    '# "<that line> | <gu-wtf line>". When that command fails, prints nothing or' \
    '# runs too long, only the gu-wtf line is printed. Always exits 0.' \
    '# A slow command is stopped with its whole process group (set -m), so it' \
    '# leaves nothing running; a killed wrapper leaves it at most WAIT seconds.'
  printf 'GU_SL_DIR=%q\n' "$SL_DIR"
  printf 'GU_SL_PREV=%q\n' "$prev"
  printf 'GU_SL_WAIT=%q\n' "$SL_COMPOSE_WAIT"
  printf 'GU_SL_MAX=%q\n' "$SL_COMPOSE_MAX"
  printf '%s\n' \
    'gu_sl_input=$(cat 2>/dev/null; printf x)' \
    'gu_sl_input=${gu_sl_input%x}' \
    '' \
    '# gu_sl_prev: run the previous command in its own process group with a' \
    '# watchdog; print what it printed; return its status (143 when stopped).' \
    'gu_sl_prev() {' \
    '  local pid wd rc' \
    '  set -m' \
    '  ( printf "%s" "$gu_sl_input" | sh -c "$GU_SL_PREV" 2>/dev/null ) &' \
    '  pid=$!' \
    '  ( sleep "$GU_SL_WAIT"; kill -TERM -- "-$pid" 2>/dev/null ) >/dev/null 2>&1 &' \
    '  wd=$!' \
    '  trap '"'"'kill -KILL -- "-$pid" "-$wd" 2>/dev/null; exit 0'"'"' TERM INT HUP' \
    '  wait "$pid"; rc=$?' \
    '  kill -KILL -- "-$pid" 2>/dev/null' \
    '  kill -KILL -- "-$wd" 2>/dev/null' \
    '  return "$rc"' \
    '}' \
    '' \
    'gu_sl_line=""' \
    'if [ -n "$GU_SL_PREV" ]; then' \
    '  gu_sl_line=$(gu_sl_prev) || gu_sl_line=""' \
    'fi' \
    "gu_sl_line=\${gu_sl_line%%\$'\\n'*}" \
    "gu_sl_line=\${gu_sl_line%\$'\\r'}" \
    'gu_sl_line=${gu_sl_line:0:$GU_SL_MAX}' \
    'case $gu_sl_line in' \
    '  *[![:space:]]*) ;;' \
    '  *) gu_sl_line="" ;;' \
    'esac' \
    'gu_sl_ours=$(printf "%s" "$gu_sl_input" | "$GU_SL_DIR/statusline.sh" 2>/dev/null)' \
    "gu_sl_ours=\${gu_sl_ours%%\$'\\n'*}" \
    'if [ -n "$gu_sl_line" ] && [ -n "$gu_sl_ours" ]; then' \
    '  printf "%s | %s\n" "$gu_sl_line" "$gu_sl_ours"' \
    'elif [ -n "$gu_sl_ours" ]; then' \
    '  printf "%s\n" "$gu_sl_ours"' \
    'elif [ -n "$gu_sl_line" ]; then' \
    '  printf "%s\n" "$gu_sl_line"' \
    'fi' \
    'exit 0'
}

# --- state of this run -------------------------------------------------------
MODE="install"      # install | compose | replace | uninstall | status
DRY=0
PREVIEW=0
SRC_DIR=""          # folder of this script (physical)
CONFIG=""           # the config folder
SETTINGS=""         # CONFIG/settings.json
SL_DIR=""           # CONFIG/gu-wtf
VERSION=""          # the plugin version
PY=""               # python3
CMD_PLAIN=""        # the statusLine command this script writes, plain
CMD_COMPOSE=""      # and for compose
ST_STATE="" ST_KIND="" ST_COMPOSE_OK="" ST_COMMAND=""
FILES=""            # current | stale | missing
DRY_FOLDER_SAID=0   # -n: "would create" was printed

py() { "$PY" -I -c "$SL_PY" "$@"; }

# py_env ...: py with the variables the python side reads.
py_env() {
  SL_PLAIN="$CMD_PLAIN"$'\n'"$SL_DIR/statusline.sh" \
  SL_COMPOSE="$CMD_COMPOSE"$'\n'"$SL_DIR/statusline-compose.sh" \
  SL_DRY="$DRY" py "$@"
}

parse_args() {
  set_mode() {
    [ "$MODE" = "install" ] || usage_err "only one of --status, --compose, --replace, --uninstall"
    MODE="$1"
  }
  while [ "$#" -gt 0 ]; do
    case $1 in
      --status) set_mode status ;;
      --compose) set_mode compose ;;
      --replace) set_mode replace ;;
      --uninstall) set_mode uninstall ;;
      --preview) PREVIEW=1 ;;
      -n|--dry-run) DRY=1 ;;
      -h|--help) usage; exit 0 ;;
      *) usage_err "unknown argument: $1" ;;
    esac
    shift
  done
  if [ "$MODE" = "status" ] && [ "$PREVIEW" -eq 1 ]; then
    usage_err "--status and --preview do not go together"
  fi
  [ "$PREVIEW" -eq 1 ] && DRY=1
  return 0
}

setup_paths() {
  local f
  SRC_DIR=$(_sl_dir "${BASH_SOURCE[0]}") || die "cannot find the folder of this script"
  for f in $SL_COPY_FILES; do
    [ -f "$SRC_DIR/$f" ] && [ -r "$SRC_DIR/$f" ] || die "missing source file $SRC_DIR/$f"
  done
  # shellcheck source=hook-json.sh disable=SC1091
  . "$SRC_DIR/hook-json.sh" || die "cannot load $SRC_DIR/hook-json.sh"
  PY=$(hj_python 2>/dev/null) || {
    die "no usable python3 (one that can run 'python3 -I -c \"import json\"'); nothing was changed"
  }
  if [ -n "${CLAUDE_CONFIG_DIR-}" ]; then
    CONFIG=$CLAUDE_CONFIG_DIR
  else
    [ -n "${HOME-}" ] || die "HOME is not set and CLAUDE_CONFIG_DIR is empty"
    CONFIG=$HOME/.claude
  fi
  case $CONFIG in
    /*) ;;
    *) die "the config folder must be an absolute path: $CONFIG" ;;
  esac
  case $CONFIG in
    *$'\n'*|*$'\r'*) die "the config folder path contains a line break" ;;
  esac
  while [ "${#CONFIG}" -gt 1 ] && [ "${CONFIG%/}" != "$CONFIG" ]; do CONFIG=${CONFIG%/}; done
  SETTINGS=$CONFIG/settings.json
  SL_DIR=$CONFIG/$SL_FOLDER
  CMD_PLAIN=$(_sl_quote "$SL_DIR/statusline.sh")
  CMD_COMPOSE=$(_sl_quote "$SL_DIR/statusline-compose.sh")
  VERSION=$(py version "$SRC_DIR/../.claude-plugin/plugin.json") || VERSION="unknown"
}

inspect() {
  local out line
  out=$(py_env inspect "$SETTINGS") || exit 1
  # One "key: value" per line; split on newlines with globbing off (the
  # command may hold * or ?), no here-document.
  set -f
  local IFS=$'\n'
  for line in $out; do
    case $line in
      "state: "*) ST_STATE=${line#state: } ;;
      "kind: "*) ST_KIND=${line#kind: } ;;
      "compose_ok: "*) ST_COMPOSE_OK=${line#compose_ok: } ;;
      "command: "*) ST_COMMAND=${line#command: } ;;
    esac
  done
  set +f
  [ -n "$ST_STATE" ] || die "could not read the state of $SETTINGS"
}

# files_state KIND: set FILES. KIND is the mode the folder should be in
# (plain or compose); compose also needs the wrapper to match.
files_state() {
  local kind="$1" f any=0 bad=0 want got prev
  for f in $SL_COPY_FILES VERSION; do
    if [ -e "$SL_DIR/$f" ]; then any=1; else bad=1; fi
  done
  if [ "$any" -eq 0 ]; then FILES="missing"; return 0; fi
  if [ "$bad" -eq 1 ]; then FILES="stale"; return 0; fi
  for f in $SL_COPY_FILES; do
    cmp -s "$SRC_DIR/$f" "$SL_DIR/$f" || bad=1
  done
  got=$(cat "$SL_DIR/VERSION" 2>/dev/null) || bad=1
  [ "$got" = "$VERSION" ] || bad=1
  if [ "$kind" = "compose" ]; then
    if prev=$(py prev-command "$SL_DIR/previous-statusline.json" 2>/dev/null); then
      want=$(_sl_compose_text "$prev"; printf x)
      got=$(cat "$SL_DIR/statusline-compose.sh" 2>/dev/null; printf x)
      [ "$want" = "$got" ] || bad=1
    else
      bad=1
    fi
  fi
  if [ "$bad" -eq 1 ]; then FILES="stale"; else FILES="current"; fi
}

# put_file DEST MODE: write stdin to DEST through a temp file and a rename.
put_file() {
  local dest="$1" mode="$2" tmp
  if [ "$DRY" -eq 1 ]; then
    cat >/dev/null
    say "would write: $dest"
    return 0
  fi
  tmp="$dest.tmp.$$"
  if ! cat >"$tmp" || ! chmod "$mode" "$tmp" || ! mv -f "$tmp" "$dest"; then
    rm -f "$tmp"
    die "cannot write $dest"
  fi
  say "wrote: $dest"
}

make_folder() {
  if [ "$DRY" -eq 1 ]; then
    if [ ! -d "$SL_DIR" ] && [ "$DRY_FOLDER_SAID" -eq 0 ]; then say "would create: $SL_DIR/"; DRY_FOLDER_SAID=1; fi
    return 0
  fi
  if [ ! -d "$CONFIG" ]; then
    (umask 077 && mkdir -p "$CONFIG") || die "cannot create $CONFIG"
  fi
  if [ ! -d "$SL_DIR" ]; then
    mkdir -m 0755 "$SL_DIR" || die "cannot create $SL_DIR"
  fi
}

# copy_files KIND: bring the folder to the files of KIND (plain or compose).
# A compose wrapper is (re)written from previous-statusline.json.
copy_files() {
  local kind="$1" f prev
  make_folder
  for f in $SL_COPY_FILES; do
    if ! cmp -s "$SRC_DIR/$f" "$SL_DIR/$f"; then
      put_file "$SL_DIR/$f" 0755 <"$SRC_DIR/$f"
    fi
  done
  if [ "$(cat "$SL_DIR/VERSION" 2>/dev/null)" != "$VERSION" ]; then
    printf '%s\n' "$VERSION" | put_file "$SL_DIR/VERSION" 0644
  fi
  if [ "$kind" = "compose" ]; then
    if [ "$DRY" -eq 1 ] && [ ! -e "$SL_DIR/previous-statusline.json" ]; then
      say "would write: $SL_DIR/statusline-compose.sh"
      return 0
    fi
    prev=$(py prev-command "$SL_DIR/previous-statusline.json") || exit 1
    _sl_compose_text "$prev" | put_file "$SL_DIR/statusline-compose.sh" 0755
  fi
}

# drop_compose: remove a compose wrapper that is no longer used.
drop_compose() {
  [ -e "$SL_DIR/statusline-compose.sh" ] || return 0
  if [ "$DRY" -eq 1 ]; then say "would remove: $SL_DIR/statusline-compose.sh"; return 0; fi
  rm -f "$SL_DIR/statusline-compose.sh" || die "cannot remove $SL_DIR/statusline-compose.sh"
  say "removed: $SL_DIR/statusline-compose.sh"
}

save_previous() {
  local rc
  if [ "$DRY" -eq 1 ] && [ ! -d "$SL_DIR" ]; then
    say "would write: $SL_DIR/previous-statusline.json"
    return 0
  fi
  py_env save-previous "$SETTINGS" "$SL_DIR/previous-statusline.json"; rc=$?
  [ "$rc" -eq 0 ] || exit 1
}

# apply ACTION [CMD]: the one settings.json change of this run.
apply() {
  SL_CMD="${2-}" SL_PREV="$SL_DIR/previous-statusline.json" py_env apply "$SETTINGS" "$1" || exit 1
}

# remove_folder [KEEP_PREVIOUS]: delete the installed files and the folder.
remove_folder() {
  local keep="${1-0}" f
  [ -d "$SL_DIR" ] || return 0
  for f in statusline.sh hook-json.sh statusline-compose.sh VERSION previous-statusline.json; do
    [ -e "$SL_DIR/$f" ] || continue
    if [ "$f" = "previous-statusline.json" ] && [ "$keep" -eq 1 ]; then
      say "kept: $SL_DIR/$f (the status line it holds is not in settings.json)"
      continue
    fi
    if [ "$DRY" -eq 1 ]; then say "would remove: $SL_DIR/$f"; continue; fi
    rm -f "$SL_DIR/$f" || die "cannot remove $SL_DIR/$f"
    say "removed: $SL_DIR/$f"
  done
  [ "$DRY" -eq 1 ] && return 0
  if rmdir "$SL_DIR" 2>/dev/null; then
    say "removed: $SL_DIR/"
  else
    say "kept: $SL_DIR/ (it holds files this script did not write)"
  fi
}

refuse_other() {
  say "statusLine: another status line is set in $SETTINGS:"
  py show "$SETTINGS" || exit 1
  say "Nothing was changed. To keep it and add the gu-wtf line after it, run:"
  say "  $0 --compose"
  say "To save it (restorable with --uninstall) and use the gu-wtf line instead, run:"
  say "  $0 --replace"
  say "Or run /gu-wtf:statusline in Claude Code, which asks which you want."
  if [ "$PREVIEW" -eq 1 ]; then exit 0; fi
  exit 3
}

do_status() {
  files_state "$ST_KIND"
  say "state: $ST_STATE"
  say "files: $FILES"
  say "command: $ST_COMMAND"
  say "settings: $SETTINGS"
}

do_install() { # the mode: install, compose or replace
  local mode="$1"
  files_state "$ST_KIND"
  case $ST_STATE in
    none)
      [ "$mode" = "install" ] || say "statusLine: none set, so there is nothing to $mode; installing"
      copy_files plain
      apply plain "$CMD_PLAIN"
      ;;
    ours)
      if [ "$mode" = "replace" ] && [ "$ST_KIND" = "compose" ]; then
        copy_files plain
        apply plain "$CMD_PLAIN"
        drop_compose
        return 0
      fi
      if [ "$mode" = "compose" ] && [ "$ST_KIND" = "plain" ]; then
        say "statusLine: already the gu-wtf line, so there is no other line to compose with"
      fi
      if [ "$FILES" = "current" ]; then
        say "statusLine: current ($SL_DIR, version $VERSION); nothing to change"
        return 0
      fi
      say "statusLine: files are $FILES; refreshing $SL_DIR"
      copy_files "$ST_KIND"
      ;;
    other)
      case $mode in
        install) refuse_other ;;
        compose)
          [ "$ST_COMPOSE_OK" = "yes" ] || \
            die "the existing statusLine in $SETTINGS has no command string to compose with; use --replace"
          make_folder
          save_previous
          copy_files compose
          apply compose "$CMD_COMPOSE"
          ;;
        replace)
          make_folder
          save_previous
          copy_files plain
          apply plain "$CMD_PLAIN"
          drop_compose
          ;;
      esac
      ;;
  esac
  return 0
}

do_uninstall() {
  case $ST_STATE in
    ours)
      if [ -e "$SL_DIR/previous-statusline.json" ]; then
        apply restore
      else
        apply remove
      fi
      remove_folder 0
      ;;
    none|other)
      if [ "$ST_STATE" = "other" ]; then
        say "statusLine: not the gu-wtf line; settings.json is left alone"
      else
        say "statusLine: none set; settings.json is left alone"
      fi
      [ -d "$SL_DIR" ] || return 0
      say "cleaning $SL_DIR, left by an earlier run"
      if [ -e "$SL_DIR/previous-statusline.json" ] && \
         ! py same-previous "$SETTINGS" "$SL_DIR/previous-statusline.json" 2>/dev/null; then
        remove_folder 1
      else
        remove_folder 0
      fi
      ;;
  esac
  return 0
}

main() {
  parse_args "$@"
  setup_paths
  inspect
  [ "$PREVIEW" -eq 1 ] && say "preview: $MODE (nothing is written)"
  case $MODE in
    status) do_status ;;
    uninstall) do_uninstall ;;
    *) do_install "$MODE" ;;
  esac
  exit 0
}

main "$@"
