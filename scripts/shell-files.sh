#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: env/scripts/shell-files.sh
# Description: the one definition of which tracked files are shell files
# -----------------------------------------------------------------------------
# CI's lint job has two gates -- `bash -n` and `shellcheck` -- and they have to
# agree on what they are gating. They did not. The `bash -n` step worked out
# for itself what a shell file is; the shellcheck step walked a hand-maintained
# list of directories. Three tracked files fell down the gap between them and
# were parsed but never linted: `alias`, `.ssh/perms.sh` and
# `claude/skills/gu-common/hooks/guard-hook.sh`. Both steps now ask this
# script, so a shell file added anywhere is linted with no list to update.
#
# A tracked file is a shell file when it says so itself, in one of three ways:
#
#   1. a shebang naming bash or sh                      (bin/*, tools/*.sh)
#   2. a .sh or .bash name                              (lib/*.bash, tests/*.sh)
#   3. a `# shellcheck shell=<dialect>` directive in its first 10 lines --
#      which is already how this repo declares the dialect of a file that is
#      sourced and so carries no shebang (lib/*.bash, scripts/lib.sh), and
#      which shellcheck reads directly
#
# minus the exclusions in is_excluded() below, which is the only place either
# lint step carves anything out. There is deliberately no include list: a new
# shell file registers itself by carrying one of the three markers above.
#
# Usage: scripts/shell-files.sh [-z | --lint]
#   (no flags)  one "<dialect> <path>" record per line, for reading
#   -z          the same records NUL-separated, for `read -r -d ''` in CI
#   --lint      run the lint gate over that list: bash -n, then the
#               error-severity external-sources check in the file's dialect,
#               then the early-exit pipe check below. CI and create_release.sh
#               both call this, so those flags live here and nowhere else.
#               Exit 1 when the checker is missing, when fewer than 50 files
#               are found, or when a file fails.
#
# The early-exit pipe check: under pipefail, "writer | grep -q" (also -l, -m)
# fails at random. grep leaves at the first match, the writer gets a broken
# pipe, and the pipeline fails although the match was found. It names each such
# line of a file that sets pipefail, or is sourced by one (lib/, tests/fixtures/).
# Write "grep ... >/dev/null", which reads all of its input. A pipe and its grep
# on two different lines are not seen.
#
# A record is the dialect, one space, then the path. Paths come from
# `git ls-files` and may contain anything at all, spaces and newlines included,
# so split on the FIRST space only:
#
#   dialect="${rec%% *}"; path="${rec#* }"
#
# Environment:
#   SHELL_FILES_NO_GIT=1   list the files of the directory with find instead of
#                          git ls-files, for a tree with no .git (see list_files)
#
# Failure modes:
#   - git not a repo / git fails  -> non-zero exit from git, no output
#   - a file listed but deleted   -> skipped silently (git ls-files can name a
#                                    path the work tree no longer has)
#   - unreadable file             -> no marker found, so not a shell file
# It mutates nothing and holds no state, so an interrupted run leaves nothing
# behind and re-running is free.
#
# Exit: 0 on success (even with no matches), 2 on a bad argument.
# -----------------------------------------------------------------------------
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

ZERO=0
LINT=0
case "${1:-}" in
    '')        ;;
    -z|--zero) ZERO=1 ;;
    --lint)    LINT=1 ;;
    -h|--help) sed -n '2,62p' "$0"; exit 0 ;;
    *)         echo "usage: scripts/shell-files.sh [-z | --lint]" >&2; exit 2 ;;
esac

# Files the lint steps must not touch, and why. Everything here is either not
# shell at all or not a dialect shellcheck can be told about, so linting it
# would report errors that are the checker's fault and not the file's.
is_excluded() { # path -> 0 when it must not be linted
    case "$1" in
        # tcsh. It has no functions and env.sh refuses any shell but bash and
        # zsh, so nothing in this repo ever parses it as POSIX shell.
        dotfiles/cshrc) return 0 ;;
        # vim script.
        dotfiles/vimrc) return 0 ;;
        # zsh. shellcheck has no zsh dialect, so the only way to lint this is
        # to check it as bash -- a wrong-dialect check that passes today only
        # because the file happens to avoid zsh-only syntax, and that would
        # reject the next `${(j:,:)...}` or `zstyle` someone adds. The right
        # gate for it is `zsh -n`, which tests/test-env-load.sh already runs
        # over every file a login sources, this one included.
        dotfiles/zshrc) return 0 ;;
        # Parsed, never sourced: lib/common.bash reads it with sed as KEY=value
        # lines (env_conf_get) precisely so a config file cannot run commands.
        # Linting it as shell would assert the opposite of its contract.
        env.conf) return 0 ;;
        # awk.
        *.awk) return 0 ;;
    esac
    return 1
}

# The dialect to check a file as, from the file's own marker. Prints nothing
# and returns 1 when the file carries no marker, which is what "not a shell
# file" means here.
dialect_of() { # path -> prints bash|sh|<directive dialect>
    local f="$1" head10 first directive
    # The tree carries binary files (cursor/icons/*.jpg), and every tracked file
    # reaches this function. NULs are therefore stripped BEFORE the command
    # substitution captures anything: bash 4.4 and later print "command
    # substitution: ignored null byte in input" on stderr once per NUL, while
    # the bash 3.2 macOS ships drops them silently -- so a version of this that
    # read the file directly was quiet on a Mac and noisy on CI's Ubuntu runner.
    # LC_ALL=C keeps GNU tools from choking on invalid multibyte sequences in
    # binary input. What survives cannot match a shebang or a directive, so a
    # binary file falls out as "not a shell file" on its own.
    # One read, ten lines: enough for any marker, and bounded on a binary file.
    head10="$(LC_ALL=C head -n 10 "$f" 2>/dev/null | LC_ALL=C tr -d '\000' || true)"
    # Parameter expansion, not `head`: head closes the pipe after one line, and
    # bash then writes "printf: write error: Broken pipe" to stderr. That only
    # shows up under LC_ALL=C, which is the locale the test pins.
    first="${head10%%$'\n'*}"
    case "$first" in
        '#!'*bash*)             printf 'bash'; return 0 ;;
        '#!'*/sh|'#!'*env' 'sh) printf 'sh';   return 0 ;;
    esac
    # `# shellcheck shell=X`, anywhere in those first 10 lines. First one wins.
    # LC_ALL=C on the seds too, for the same reason it is on the head and tr
    # above: a tracked binary file (cursor/icons/*.jpg) reaches here, and BSD sed
    # under a UTF-8 locale fails an invalid multibyte sequence with
    # "sed: RE error: illegal byte sequence" on stderr. GNU sed does not, and a
    # developer whose shell is LC_CTYPE=C does not see it either, which is how
    # it reached main: CI's macOS runner is the only place all three line up.
    directive="$(printf '%s\n' "$head10" \
        | LC_ALL=C sed -n '/^[[:space:]]*#[[:space:]]*shellcheck[[:space:]].*shell=/p' \
        | LC_ALL=C sed -n '1s/.*shell=\([A-Za-z0-9]*\).*/\1/p')"
    if [ -n "$directive" ]; then printf '%s' "$directive"; return 0; fi
    # A safety net only: every .sh and .bash file in the tree today carries a
    # shebang or a directive. bash, because this repo is bash throughout -- a
    # file that really is POSIX sh says so with a shebang or a directive.
    case "$f" in
        *.sh|*.bash) printf 'bash'; return 0 ;;
    esac
    return 1
}

# A single "|" (not "||"), then grep with -q, -l or -m among its options.
EARLY_EXIT_PIPE_RE='(^|[^|])\|[[:space:]]*([A-Za-z_]+=[^[:space:]]*[[:space:]]+)*[ef]?grep([[:space:]]+-[A-Za-z]+)*[[:space:]]+(-[A-Za-z]*[qlm]|--quiet|--silent|--max-count|--files-with)'

# early_exit_pipes PATH -> "PATH:LINE:text" for each pipe into a grep that stops
# at its first match, in a file that runs under pipefail. Comments are skipped.
early_exit_pipes() {
    local f="$1" hit
    case "$f" in
        lib/*.bash|tests/fixtures/*) ;;   # sourced or run by a pipefail script
        *) LC_ALL=C grep -E '^[[:space:]]*set[[:space:]].*pipefail' "$f" >/dev/null || return 0 ;;
    esac
    LC_ALL=C grep -nE "$EARLY_EXIT_PIPE_RE" "$f" \
        | LC_ALL=C grep -vE '^[0-9]+:[[:space:]]*#' \
        | while IFS= read -r hit; do printf '%s:%s\n' "$f" "$hit"; done
}

cd "$ROOT" || exit 1

# list_files -> every file of the repo, NUL-separated. The tracked files, from
# git. SHELL_FILES_NO_GIT=1 lists the whole directory instead, for a tree that
# has no .git: the downloaded copy of a commit that create_release.sh's gh
# backend lints. Nothing else sets it, so a repo is still read from git.
list_files() {
    if [ "${SHELL_FILES_NO_GIT:-0}" = 1 ]; then
        find . -type f -not -path './.git/*' -print0 | while IFS= read -r -d '' f; do printf '%s\0' "${f#./}"; done
    else
        git ls-files -z
    fi
}

if [ "$LINT" -eq 1 ] && ! command -v shellcheck >/dev/null 2>&1; then
    echo "shellcheck is not installed, so the lint gate cannot run." >&2
    exit 1
fi

# Process substitution, not a pipe: a pipe would run the loop in a subshell
# and a failing shellcheck could not fail the script. -z on both sides because
# a path may contain a newline.
rc=0
n=0
while IFS= read -r -d '' f; do
    [ -f "$f" ] || continue
    is_excluded "$f" && continue
    dialect="$(dialect_of "$f")" || continue
    if [ "$LINT" -eq 1 ]; then
        n=$((n + 1))
        bash -n "$f" || { echo "bash -n failed: $f" >&2; rc=1; }
        shellcheck --severity=error --external-sources --shell="$dialect" "$f" || rc=1
        pipes="$(early_exit_pipes "$f")"
        if [ -n "$pipes" ]; then
            printf 'pipe into an early-exit grep (use "grep ... >/dev/null"):\n%s\n' "$pipes" >&2
            rc=1
        fi
    elif [ "$ZERO" -eq 1 ]; then
        printf '%s %s\0' "$dialect" "$f"
    else
        printf '%s %s\n' "$dialect" "$f"
    fi
done < <(list_files)

if [ "$LINT" -eq 1 ]; then
    if [ "$n" -lt 50 ]; then
        echo "scripts/shell-files.sh found only $n shell file(s); it is broken" >&2
        exit 1
    fi
    [ "$rc" -eq 0 ] && echo "bash -n, shellcheck and the pipe check clean over $n shell files"
    exit "$rc"
fi
