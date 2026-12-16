# shellcheck shell=bash  # sourced by cmd/dev.sh and cmd/pins.sh, so no shebang of its own
# -----------------------------------------------------------------------------
# File:        plugins/gu/libexec/py/python.bash
# DESCRIPTION: Find the Python that runs `gu dev` and `gu pins`, and check it has
#   what they need: Python 3.11 or newer, and for `gu dev` the pyyaml package.
#   When something is missing it names the command that installs it. On a
#   terminal it offers to run that command; anywhere else (a skill, a script,
#   CI) it only prints it. It never installs anything without a "y".
# USAGE:       gu_py_need 0|1   (1 = pyyaml is needed too)
#              then run "$GU_PY" "$GU_HOME/py/run-release-mgt.py" dev|pins ...
# ENVIRONMENT: GU_PYTHON  interpreter to use (default: python3 on PATH)
# FAILURE:     returns 2 with a "gu: ..." message on stderr when a requirement is
#              missing and was not installed. Nothing has been changed by then:
#              the checks run before the command does.
# STATE:       none, unless the user answers "y", in which case the install
#              command's own package manager (brew, apt-get, dnf or pip) writes
#              what it installs. Re-running is safe: a met requirement is not
#              installed again.
# -----------------------------------------------------------------------------

GU_PY_MIN="3.11"

gu_py_ok() {          # $1 interpreter -> 0 when it runs and is new enough
  "$1" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' >/dev/null 2>&1
}
gu_py_has_yaml() {    # $1 interpreter -> 0 when it can import yaml
  "$1" -c 'import yaml' >/dev/null 2>&1
}

# The install command for what is missing, in GU_PY_FIX (an array; empty when none is known).
gu_py_fix_python() {
  GU_PY_FIX=()
  if command -v brew >/dev/null 2>&1; then GU_PY_FIX=(brew install python)
  elif command -v apt-get >/dev/null 2>&1; then GU_PY_FIX=(sudo apt-get install -y python3)
  elif command -v dnf >/dev/null 2>&1; then GU_PY_FIX=(sudo dnf install -y python3)
  fi
}
gu_py_fix_yaml() {    # $1 interpreter
  local real brew_prefix venv
  GU_PY_FIX=()
  venv=$("$1" -c 'import sys; print(1 if sys.prefix != sys.base_prefix else 0)' 2>/dev/null)
  real=$("$1" -c 'import os, sys; print(os.path.realpath(sys.executable))' 2>/dev/null)
  brew_prefix=$(brew --prefix 2>/dev/null)
  if [ "$venv" = 1 ]; then
    GU_PY_FIX=("$1" -m pip install pyyaml)       # a virtualenv has no user site
  elif [ -n "$brew_prefix" ] && [ -n "$real" ] && [ "${real#"$brew_prefix"/}" != "$real" ]; then
    GU_PY_FIX=(brew install pyyaml)              # Homebrew's Python refuses pip --user (PEP 668)
  elif [ "${real#/usr/bin/}" != "$real" ] && command -v apt-get >/dev/null 2>&1; then
    GU_PY_FIX=(sudo apt-get install -y python3-yaml)
  elif [ "${real#/usr/bin/}" != "$real" ] && command -v dnf >/dev/null 2>&1; then
    GU_PY_FIX=(sudo dnf install -y python3-pyyaml)
  else
    GU_PY_FIX=("$1" -m pip install --user pyyaml)
  fi
}

# $1 what is missing. Offers GU_PY_FIX on a terminal; returns 0 only when it ran and succeeded.
gu_py_offer() {
  local what="$1" answer
  if [ ${#GU_PY_FIX[@]} -eq 0 ]; then
    echo "gu: $what. Install it, or point GU_PYTHON at a Python that has it. Nothing was changed." >&2
    return 2
  fi
  # -f never answers this: installing software is the user's call, not a default.
  if [ -t 0 ] && [ -t 2 ] && [ "${GU_FORCE:-}" != 1 ]; then
    printf 'gu: %s.\nInstall it now with: %s ? [y/N] ' "$what" "${GU_PY_FIX[*]}" >&2
    read -r answer || answer=""
    case "$answer" in
      y|Y|yes|YES) "${GU_PY_FIX[@]}" >&2 && return 0
                   echo "gu: '${GU_PY_FIX[*]}' failed. Nothing else was changed." >&2; return 2 ;;
    esac
  fi
  echo "gu: $what. Install it with: ${GU_PY_FIX[*]}" >&2
  echo "gu: then run the command again (or set GU_PYTHON to a Python that has it). Nothing was changed." >&2
  return 2
}

# $1 = 1 when pyyaml is needed. Sets GU_PY; returns 0, or 2 after saying what is missing.
gu_py_need() {
  local want_yaml="${1:-0}"
  GU_PY="${GU_PYTHON:-}"
  if [ -z "$GU_PY" ]; then GU_PY=$(command -v python3 2>/dev/null) || GU_PY=""; fi
  if [ -z "$GU_PY" ] || ! gu_py_ok "$GU_PY"; then
    gu_py_fix_python
    gu_py_offer "Python $GU_PY_MIN or newer is needed${GU_PY:+ ($GU_PY is older or does not run)}" || return 2
    GU_PY="${GU_PYTHON:-$(command -v python3 2>/dev/null)}"
    if [ -z "$GU_PY" ] || ! gu_py_ok "$GU_PY"; then
      echo "gu: still no Python $GU_PY_MIN or newer on PATH; open a new shell, or set GU_PYTHON. Nothing was changed." >&2
      return 2
    fi
  fi
  [ "$want_yaml" = 1 ] || return 0
  gu_py_has_yaml "$GU_PY" && return 0
  gu_py_fix_yaml "$GU_PY"
  gu_py_offer "pyyaml is not installed for $GU_PY" || return 2
  gu_py_has_yaml "$GU_PY" && return 0
  echo "gu: pyyaml is still not importable by $GU_PY; set GU_PYTHON to the Python it was installed for. Nothing was changed." >&2
  return 2
}
