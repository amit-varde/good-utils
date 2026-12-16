# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: dev [--<command>|<command>] [options] [--dry-run] - branch, version and release workflow for a product repo and the submodules its workspace.yaml lists (gu dev --help)
# The work is done by libexec/py/release_mgt (Python 3.11+ and pyyaml; python.bash checks
# both first and offers to install what is missing). This file only maps gu's conventions
# onto it: a verb may be spelled --<verb>, and --dry-run may come anywhere, not only first.
# With no command it prints the help. Exit: 0 ok, 1 a precondition failed or a step refused,
# 2 the workspace could not be read or a requirement is missing (nothing changed).
# shellcheck source=../py/python.bash
. "$GU_HOME/py/python.bash"

GU_DEV_VERBS="start-minor start-bugfix start-patch start-feature start-major sync finish status
repo-versions repo-versions-update bump-version bump-versions ci pr pr-merge pins"

main() {
  local a help=0 dry=() args=()
  gu_subcmd "" "$GU_DEV_VERBS" "$@"
  for a in ${GU_SUBARGS[@]+"${GU_SUBARGS[@]}"}; do
    case "$a" in
      --dry-run) dry=(--dry-run) ;;
      -h|--help) help=1; args+=("$a") ;;
      *) args+=("$a") ;;
    esac
  done
  if [ -z "$GU_SUB" ] && [ "$help" = 0 ]; then
    [ ${#args[@]} -eq 0 ] || die "dev: unknown command '${args[0]}' (gu dev --help)"
    args=(--help)
    help=1
  fi
  # Help and pins need no pyyaml; every other command reads workspace.yaml with it.
  if [ "$help" = 1 ] || [ "$GU_SUB" = pins ]; then gu_py_need 0 || return 2
  else gu_py_need 1 || return 2
  fi
  "$GU_PY" "$GU_HOME/py/run-release-mgt.py" dev ${dry[@]+"${dry[@]}"} ${GU_SUB:+"$GU_SUB"} ${args[@]+"${args[@]}"}
}
