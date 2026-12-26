#!/usr/bin/env bash
# =============================================================================
# File:        scripts/check-gu-python.sh
# =============================================================================
#
# DESCRIPTION: The checks of the Python behind `gu dev` and `gu pins`: ruff
#   lint and format, pytest, and the two shell tests that run the gu wrapper.
#   CI (Linux) and scripts/macos-checks.sh both call this, so they cannot drift.
#
# USAGE: scripts/check-gu-python.sh [-h | --help]
#
# ENVIRONMENT:
#   GU_PYTHON  The Python to use. Default: python on PATH, else python3.
#              It needs 3.11+, pyyaml, pytest; ruff must be on PATH.
#
# EXIT CODES: 0 all passed, 1 a check failed or a tool is missing.
#
# STATE: none. A failed or interrupted run is simply run again.
#
# =============================================================================
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.bash
source "$REPO/lib/common.bash"
handle_help "$@"
cd "$REPO"

PY="${GU_PYTHON:-$(command -v python || command -v python3 || true)}"
[ -n "$PY" ] || die "no python on PATH; set GU_PYTHON"
command -v ruff >/dev/null 2>&1 || die "ruff is not installed: $PY -m pip install 'ruff>=0.6'"

ruff check plugins/gu/libexec/py tests/py
ruff format --check plugins/gu/libexec/py tests/py
"$PY" -m pytest -q tests/py
GU_PYTHON="$PY" ./tests/test-gu-dev.sh
GU_PYTHON="$PY" ./tests/test-gu-spend.sh
