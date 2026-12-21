# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: spend [report|setup] [--session ID] [--since YYYY-MM-DD] [--json] - estimated cost per Claude Code session, forks and started sessions as a tree (gu spend --help)
# The work is done by libexec/py/spend (Python 3.11+ and pyyaml; python.bash checks both
# first and offers to install what is missing). `setup` installs the pinned ccusage with npm.
# Writes only ~/.claude/spend (the ledger and ccusage). Exit: 0 ok, 1 a precondition is not
# met, 2 the data could not be read or a requirement is missing (nothing changed).
# shellcheck source=../py/python.bash
. "$GU_HOME/py/python.bash"

main() {
  gu_py_need 1 || return 2
  "$GU_PY" "$GU_HOME/py/run-spend.py" "$@"
}
