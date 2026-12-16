# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: pins [--report] [--require-reachable] [--require-pinned | --require-branch NAME] [--fetch-timeout SECONDS] - audit the submodule pointers of the repo you are in: SHA, tag and tracking mode of each, and whether origin has it
# Read-only apart from `git fetch --depth=1 origin <sha>` in a submodule for --require-reachable.
# Runs libexec/py/release_mgt/pins.py (Python 3.11+, no pyyaml). With no check named it reports.
# Exit: 0 every check passed, 1 a check failed, 2 the repo could not be inspected or Python is missing.
# shellcheck source=../py/python.bash
. "$GU_HOME/py/python.bash"

main() {
  gu_py_need 0 || return 2
  "$GU_PY" "$GU_HOME/py/run-release-mgt.py" pins "$@"
}
