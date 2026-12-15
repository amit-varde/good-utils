# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: branches [repo] [--base B] [--no-gh] [--all] - the same command as `gu br list`, under its older name
# Both names work and always print the same thing: this file only picks br.sh's list verb,
# the way cmd/unlock.sh picks cmd/lock.sh's unlock. Nothing to keep in step by hand.
. "$GU_HOME/cmd/br.sh"
main() { br_list "$@"; }
