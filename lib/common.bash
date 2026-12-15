#!/usr/bin/env bash
# =============================================================================
# File:        lib/common.bash
# =============================================================================
#
# DESCRIPTION:
#   Shared shell helpers for the tools in this repo. Sourced by bin/ scripts,
#   tools/gh_*.sh and the gu command. Sourcing defines functions only.
#
#   This is the generic subset of the helpers in the env repo's lib/common.bash,
#   which also holds that repo's machine-setup code. tests/check-helper-drift.sh
#   keeps the shared functions identical in both files.
#
# OUTPUT:
#   info, info_bold, warn, err, debug, success, ok, die, bu_print, print
#   warn prints at the default verbosity (BU_VERBOSE_LEVEL >= 0). debug needs 2.
#   ok is success. die prints with err and exits 1.
#
# OTHER:
#   have, norm_path, file_mode, ask, confirm, confirm_danger, show_help,
#   handle_help, bak_name, backup, move_aside, main_checkout, editor_open
#
# =============================================================================

# Colors, if the caller has not loaded them yet. Works from bash and zsh, and
# when $BU is not set (the first lines of a bin/ script).
if [[ -z "${RESET:-}" ]]; then
    if [[ -n "${BASH_SOURCE:-}" ]]; then
        _COMMON_PATH="${BASH_SOURCE[0]}"
    elif [[ -n "${ZSH_VERSION:-}" ]]; then
        # shellcheck disable=SC2296  # zsh prompt expansion, not bash
        _COMMON_PATH="${(%):-%N}"
    else
        _COMMON_PATH="$0"
    fi
    _COMMON_DIR="$(cd "$(dirname "${_COMMON_PATH}")" && pwd)"
    # shellcheck source=term-colors.bash
    source "$_COMMON_DIR/term-colors.bash"
    unset _COMMON_PATH _COMMON_DIR
fi
if ! type main_checkout_path >/dev/null 2>&1; then
    if [[ -n "${BASH_SOURCE:-}" ]]; then
        _MC_PATH="${BASH_SOURCE[0]}"
    elif [[ -n "${ZSH_VERSION:-}" ]]; then
        # shellcheck disable=SC2296
        _MC_PATH="${(%):-%N}"
    else
        _MC_PATH="$0"
    fi
    # shellcheck source=main-checkout.bash
    source "$(cd "$(dirname "$_MC_PATH")" && pwd)/main-checkout.bash"
    unset _MC_PATH
fi

# -1 = errors only, 0 = info/success/warn/error (default), 2 = + debug
export BU_VERBOSE_LEVEL=${BU_VERBOSE_LEVEL:-0}

_get_caller_info() {
    # The frame to report is the caller of the logging helper, not the helper:
    # die() calls err(), so with die in the stack the caller is one frame
    # further out (before this, die reported its own line in common.bash).
    if [[ -n "${ZSH_VERSION:-}" ]]; then
        # funcfiletrace = call sites ([1] called us, [2] called err/debug);
        # funcsourcetrace would give where functions were defined.
        # shellcheck disable=SC2154  # funcfiletrace and funcstack are zsh variables
        local trace=("${funcfiletrace[@]}") zdepth=2
        while [[ "${funcstack[$((zdepth + 1))]:-}" == "die" ]]; do zdepth=$((zdepth + 1)); done
        if [[ ${#trace[@]} -ge $zdepth ]]; then
            echo "${trace[$zdepth]##*:}:$(basename "${trace[$zdepth]%:*}" 2>/dev/null)"
            return
        fi
    fi

    local depth=1
    while [[ "${FUNCNAME[$((depth + 1))]:-}" == "die" ]]; do depth=$((depth + 1)); done
    local lineno="${BASH_LINENO[$depth]:-}"
    local file="${BASH_SOURCE[$((depth + 1))]:-}"
    echo "${lineno}:$(basename "${file}" 2>/dev/null)"
}

_get_timestamp() {
    [[ "${BU_LOG_SHOWDATES:-0}" = "1" ]] && echo "[$(date '+%Y-%m-%d %H:%M:%S')] "
}

err() {
    local caller_info; caller_info="$(_get_caller_info)"
    if [[ "${BU_VERBOSE_LEVEL:-0}" -gt -1 ]]; then
        echo -e "${ERR_COLOR:-\033[0;31m}Error: $(_get_timestamp)[${caller_info}] $*${RESET:-\033[0m}" >&2
    fi
}

warn() {
    if [[ "${BU_VERBOSE_LEVEL:-0}" -ge 0 ]]; then
        echo -e "${WARN_COLOR:-\033[0;33m}$(_get_timestamp)Warning: $*${RESET:-\033[0m}" >&2
    fi
}

info() {
    if [[ "${BU_VERBOSE_LEVEL:-0}" -ge 0 ]]; then
        echo -e "${INFO_COLOR:-\033[0;36m}$(_get_timestamp)Info: $*${RESET:-\033[0m}"
    fi
}

info_bold() {
    if [[ "${BU_VERBOSE_LEVEL:-0}" -ge 0 ]]; then
        echo -e "${BOLD:-\033[1m}${INFO_COLOR:-\033[0;36m}$(_get_timestamp)Info: $*${RESET:-\033[0m}"
    fi
}

debug() {
    if [[ "${BU_VERBOSE_LEVEL:-0}" -ge 2 ]]; then
        local caller_info; caller_info="$(_get_caller_info)"
        echo -e "${DEBUG_COLOR:-\033[0;35m}$(_get_timestamp)Debug [${caller_info}]: $*${RESET:-\033[0m}"
    fi
}

success() {
    if [[ "${BU_VERBOSE_LEVEL:-0}" -ge 0 ]]; then
        echo -e "${SUCCESS_COLOR:-\033[0;32m}$(_get_timestamp)$*${RESET:-\033[0m}"
    fi
}

ok() { success "$@"; }

die() { err "$@"; exit 1; }

bu_print() {
    if [[ "${BU_VERBOSE_LEVEL:-0}" -ge 0 ]]; then
        if [[ $# -eq 0 ]]; then
            printf "\n"
        else
            printf "$@"
            printf "\n"
        fi
    fi
}

if [[ -z "${ZSH_VERSION:-}" ]] || [[ "${BU_ENABLE_PRINT_SHIM:-0}" == "1" ]]; then
    print() { bu_print "$@"; }
fi

have() { command -v "$1" >/dev/null 2>&1; }

# Absolute path: ~ expanded, relative made absolute, no trailing slash.
norm_path() {
    local p="$1"
    p="${p/#\~/$HOME}"
    case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
    while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
    printf '%s' "$p"
}

# ask "Question" default  -> echoes the answer (default when -y or no terminal)
ask() {
    local q="$1" def="${2:-}" ans
    if [ "$ASSUME_YES" -eq 1 ] || [ "$HAVE_TTY" -eq 0 ]; then echo "$def"; return; fi
    read -r -p "  $q [$def]: " ans </dev/tty
    echo "${ans:-$def}"
}

# confirm "Question" [Y|N]  -> exit status 0 for yes
confirm() {
    local q="$1" def="${2:-Y}" ans hint="[Y/n]"
    [ "$def" = "N" ] && hint="[y/N]"
    if [ "$ASSUME_YES" -eq 1 ]; then [ "$def" = "Y" ]; return; fi
    if [ "$HAVE_TTY" -eq 0 ]; then [ "$def" = "Y" ]; return; fi
    read -r -p "  $q $hint " ans </dev/tty
    ans="${ans:-$def}"
    case "$ans" in [Yy]*) return 0 ;; *) return 1 ;; esac
}

# confirm_danger "line"...  -> one last confirmation, in bold red, for work that
# cannot be undone (a reinstall that moves ~/.pyenv aside and rebuilds it).
# Unlike confirm, it wants the whole word "yes": a stray "y" should not cost you
# every Python you have built. It NEVER answers itself - -y and a missing
# terminal both mean no - so a scripted run has to say so with its own flag
# (tools/install.sh --allow-destructive) instead of being assumed into it.
# A new helper on purpose: confirm() is byte-compared against bootstrap.sh by
# tests/check-helper-drift.sh and must not grow a second behaviour.
confirm_danger() {
    local l ans
    for l in "$@"; do echo -e "${BRED:-\033[1;31m}$l${RESET:-\033[0m}" >&2; done
    if [ "${ASSUME_YES:-0}" -eq 1 ] || [ "${HAVE_TTY:-0}" -eq 0 ]; then
        warn "This needs a terminal to confirm, so it is treated as no."
        return 1
    fi
    echo -e "${BRED:-\033[1;31m}  Type yes to go ahead; anything else skips it.${RESET:-\033[0m}" >&2
    read -r -p "  yes/no [no]: " ans </dev/tty
    [ "$ans" = yes ]
}

# Octal permission bits (GNU and macOS stat). GNU stat goes first: its -f means
# "file system" and prints a dump to stdout before failing, while BSD stat rejects
# -c without printing anything.
file_mode() {
    stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

# Print a script's header comment (between its 2nd and 3rd "# ====" lines).
show_help() {
    awk 'NR > 1 && /^# =+$/ { if (++n == 3) exit; next } n == 2 { sub(/^# ?/, ""); if (!body && $0 == "") next; body = 1; print }' "${1:-$0}"
}

handle_help() {
    case "${1:-}" in -h|--help) show_help; exit 0 ;; esac
}

# editor_open FILE... -> open FILE in $EDITOR_APP, else the OS opener.
# Unlike env, there is no default app: EDITOR_APP unset means open / xdg-open.
editor_open() {
    local app="${EDITOR_APP:-}"
    if [[ "${OSTYPE:-}" == darwin* ]]; then
        if [ -n "$app" ]; then open -a "$app" "$@"; else open "$@"; fi
    elif have xdg-open; then
        xdg-open "$@"
    else
        return 1
    fi
}

# bak_name PATH -> PATH.bak-STAMP, or PATH.bak-STAMP-N (N = 1, 2, ...) when that
# name is taken. Two backups of one file in the same second (an overlay repo
# running setup-env.sh and then backing up the same ~/.zshrc) must not overwrite
# each other: the first one holds the only copy of the original.
bak_name() {
    local b="$1.bak-$STAMP" n=1
    [ -e "$b" ] || [ -L "$b" ] || { printf '%s\n' "$b"; return; }
    while [ -e "$b-$n" ] || [ -L "$b-$n" ]; do n=$((n + 1)); done
    printf '%s\n' "$b-$n"
}

backup() {
    [ -e "$1" ] || [ -L "$1" ] || return 0
    local dest; dest="$(bak_name "$1")"
    cp -P "$1" "$dest" && { ok "Backed up $1 -> $dest"; setup_log "BACKUP $1 -> $dest"; }
}

# move_aside PATH: the backup a reinstall needs. backup() above copies with
# cp -P, which cannot copy a folder, and copying a ~/.pyenv with several built
# Pythons in it would be slow and may not even fit. So MOVE it: instant, no
# extra disk on one filesystem, and the old tree survives untouched as the only
# copy of the original. Nothing ever deletes it - reclaiming the space is the
# user's call - so the path is printed as well as logged.
# A missing PATH is a silent no-op, which is what makes a re-run after a failed
# reinstall safe: the first backup is never overwritten (see bak_name).
# Sets MOVED_ASIDE to where the tree went, so the caller can restore from it
# without guessing the name. Empty when there was nothing to move.
# shellcheck disable=SC2034  # MOVED_ASIDE is read by the callers of this function
move_aside() {
    MOVED_ASIDE=""
    [ -e "$1" ] || [ -L "$1" ] || return 0
    : "${STAMP:=$(date +%Y%m%d-%H%M%S)}"
    local dest; dest="$(bak_name "$1")"
    if [ "${DRY:-0}" -eq 1 ]; then echo "[dry-run] mv $1 $dest"; MOVED_ASIDE="$dest"; return 0; fi
    mv "$1" "$dest" || { err "Could not move $1 aside; nothing was changed."; return 1; }
    MOVED_ASIDE="$dest"
    ok "Moved $1 aside -> $dest"
    ok "  To undo:  rm -rf $1 && mv $dest $1"
    setup_log "BACKUP-MOVED $1 -> $dest"
}

# main_checkout DIR -> the main worktree of DIR's repo, or DIR itself when git
# cannot say (not a checkout, or no git). What this script leaves in $HOME has to
# outlive the checkout that made it: this repo's own flow works in
# <repo>/.claude/worktrees/<name> (docs/worktree-flow.md) and `gu worktree
# --cleanup` deletes those once their PR merges, which would leave every link into
# one dangling. lib/main-checkout.bash is the one reader of that fact;
# claude/skills/gu-common/lib.sh's wt_main() uses it too.
main_checkout() {
    local dir="$1" main
    main="$(main_checkout_path "$dir")"
    { [ -n "$main" ] && [ -d "$main" ]; } || { printf '%s' "$dir"; return 0; }
    # git resolves every symlink in the path it prints; DIR may not be spelled
    # that way (/tmp on macOS, a symlinked $HOME). The same place keeps DIR's
    # spelling, so an ordinary checkout is never taken for a linked worktree.
    if [ "$(cd "$main" 2>/dev/null && pwd -P)" = "$(cd "$dir" 2>/dev/null && pwd -P)" ]; then
        printf '%s' "$dir"
    else
        printf '%s' "$main"
    fi
}
