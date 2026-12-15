# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: locks [repo...] [--all-repos] - which repos/submodules are locked: repo|state|level|since|reason
# The same report as `gu lock --status`: this file only picks lock.sh's status verb, the way
# cmd/unlock.sh picks its unlock verb. Nothing to keep in step by hand.
. "$GU_HOME/cmd/lock.sh"
main() { lock_status "$@"; }
