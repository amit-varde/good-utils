# shellcheck shell=bash
# =============================================================================
# File:        lib/release-backend.bash
# =============================================================================
#
# DESCRIPTION: Which tool performs a release, and what happens when it cannot
#   run. Sourced by create_release.sh after lib/release-conf.bash.
#
#   release.yaml's release_backend block names three backends and, for each,
#   the absolute paths to look for its program:
#
#     git_homebrew  Homebrew's git. Every check runs. Xcode does not own it.
#     git_local     The system's git. Every check runs.
#     gh            GitHub's API through gh, no local git. It SKIPS checks
#                   (see release_backend_skipped), so it is never used
#                   without asking.
#
#   `order:` is the order they are tried in. The first is the default; each
#   one after it is the fallback when the one above cannot run.
#
#   "Cannot run" is decided by running `PROGRAM --version </dev/null` for each
#   path in the list and taking the first that exits 0. A path that exists but
#   exits non-zero is a program that cannot run: on macOS /usr/bin/git is an
#   Xcode stub that exits 69 until the license is accepted.
#
#   Fallback rules (docs/release.md has the table):
#     * A backend that cannot run is passed over for the next one.
#     * gh is only used when you say yes. The default answer is No, and -y
#       never says yes for you: a skipped check is not something to accept on
#       someone's behalf. --backend gh is the explicit yes.
#     * A tool that RUNS and then refuses (a push rejected, a hook blocking)
#       never falls back. That is the repo saying no, and trying another tool
#       would be a way round it. This file only ever sees programs that did
#       not run.
#     * The choice is checked again before the merge and before the tag, so a
#       git that breaks while CI is being waited for is found before the step
#       that cannot be taken back.
#     * When nothing can run, every path tried is listed with its error.
#
#   How a chosen program is used: a directory of two tiny scripts, git and gh,
#   is put first on PATH. Every `git` and `gh` in create_release.sh and in the
#   scripts it starts (bin/env-scan, gu readme) is then the chosen one, with no
#   call site to change. For the gh backend the `git` script refuses to run, so
#   a gh release that touched git by mistake would stop instead of quietly
#   using a git that was never checked.
#
#   Without a release_backend block, the behaviour is what it was before this
#   file: one backend (git_local), with git and gh taken from PATH.
#
#   State: the shim directory under $TMPDIR, removed on exit. Nothing else
#   persists; the choice is made again on every run, and the release state in
#   .git/gu-release/ is the same for every backend, so a run started with one
#   can be resumed with another.
#
#   Needs die, warn, info, confirm and have from lib/common.bash, and
#   release_conf_list from lib/release-conf.bash.
#
# FUNCTIONS:
#   release_backend_load             read release_backend; set the order, the path lists
#   release_backend_resolve_gh       find a runnable gh, or die listing every path tried
#   release_backend_select [STATE]   choose the backend; offer gh when it has to.
#                                    STATE is a sentence for the message when nothing runs
#   backend_op NAME ARGS...          run release_git_NAME or release_gh_NAME, whichever backend is chosen
#   release_backend_recheck STATE    run the check again; when the tool broke, select again
#   release_backend_list             print the order and what each path says (--list-backends)
#   release_backend_skipped          print the checks the gh backend skips
#   release_backend_cleanup          remove the shim directory (an EXIT trap calls it)
#
# GLOBALS SET:
#   BACKEND        git_homebrew, git_local or gh
#   BACKEND_KIND   git for the two git backends, gh for gh
#   GIT_BIN        the git program, for the git backends
#   GH_BIN         the gh program, for every backend
#
# =============================================================================

RELEASE_BACKEND_NAMES="git_homebrew gh git_local"
RELEASE_BACKEND_ORDER=""        # names, in the order they are tried
RELEASE_BACKEND_LEGACY=0        # 1 when release.yaml has no release_backend
RELEASE_BACKEND_FLAG=""         # --backend NAME
RELEASE_BACKEND_FAILED=""       # names whose program stopped running this run
RELEASE_BACKEND_SHIM=""
RELEASE_BACKEND_TRIED=""        # one "  path: reason" line per path tried
RELEASE_BACKEND_FOUND=""
RELEASE_BACKEND_SEEN_GH=0
BACKEND=""
BACKEND_KIND=""
GIT_BIN=""
GH_BIN=""

# release_backend_paths NAME -> the candidate paths, one per line. Without a
# release_backend block, the one program PATH finds, as before.
release_backend_paths() {
    local name="$1" prog
    if [ "$RELEASE_BACKEND_LEGACY" -eq 1 ]; then
        case "$name" in gh) prog=gh ;; *) prog=git ;; esac
        command -v "$prog" 2>/dev/null || true
        return 0
    fi
    release_conf_list "release_backend.$name"
}

# release_backend_load: reads and validates the block. A typo in it is an
# error, never a default: a misspelt backend that silently dropped out of the
# order would change which tool runs a release.
release_backend_load() {
    local name p order keys k
    order="$(release_conf_list release_backend.order)" || exit 1
    keys="$(release_conf_keys release_backend)" || exit 1
    if [ -z "$order" ] && [ -z "$keys" ]; then
        RELEASE_BACKEND_LEGACY=1
        RELEASE_BACKEND_ORDER="git_local"
    else
        [ -n "$order" ] || die "release.yaml has a release_backend block but no release_backend.order list"
        RELEASE_BACKEND_ORDER=""
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            case " $RELEASE_BACKEND_NAMES " in
                *" $name "*) ;;
                *) die "release_backend.order names \"$name\", which is not a backend (one of: $RELEASE_BACKEND_NAMES)" ;;
            esac
            case " $RELEASE_BACKEND_ORDER " in
                *" $name "*) die "release_backend.order lists \"$name\" twice" ;;
            esac
            RELEASE_BACKEND_ORDER="${RELEASE_BACKEND_ORDER:+$RELEASE_BACKEND_ORDER }$name"
        done <<EOF_ORDER
$order
EOF_ORDER
        for k in $keys; do
            case "$k" in
                order) ;;
                git_homebrew|gh|git_local) ;;
                *) die "release_backend.$k is not a backend or \"order\" (one of: order $RELEASE_BACKEND_NAMES)" ;;
            esac
        done
        # gh is needed by every backend, so its paths are required whether or
        # not gh is in the order; the git backends are required when ordered.
        for name in gh $RELEASE_BACKEND_ORDER; do
            [ -n "$(release_conf_list "release_backend.$name")" ] \
                || die "release_backend.$name has no paths. List the absolute paths to look for its program."
        done
        for name in $RELEASE_BACKEND_NAMES; do
            while IFS= read -r p; do
                [ -n "$p" ] || continue
                case "$p" in
                    /*) ;;
                    *) die "release_backend.$name: \"$p\" is not an absolute path. A relative path would find a different program depending on where this is run." ;;
                esac
                case "$p" in
                    *\'*|*[[:cntrl:]]*) die "release_backend.$name: \"$p\" holds a quote or a control character" ;;
                esac
            done <<EOF_PATHS
$(release_conf_list "release_backend.$name")
EOF_PATHS
        done
    fi
    if [ -n "$RELEASE_BACKEND_FLAG" ]; then
        case " $RELEASE_BACKEND_NAMES " in
            *" $RELEASE_BACKEND_FLAG "*) ;;
            *) die "--backend $RELEASE_BACKEND_FLAG: not a backend (one of: ${RELEASE_BACKEND_NAMES// /, })" ;;
        esac
        if [ "$RELEASE_BACKEND_LEGACY" -eq 1 ]; then
            case "$RELEASE_BACKEND_FLAG" in
                git_local) ;;
                *) die "--backend $RELEASE_BACKEND_FLAG needs a release_backend block in release.yaml, which lists the paths to look for its program" ;;
            esac
        else
            [ -n "$(release_conf_list "release_backend.$RELEASE_BACKEND_FLAG")" ] \
                || die "--backend $RELEASE_BACKEND_FLAG: release.yaml has no release_backend.$RELEASE_BACKEND_FLAG paths"
        fi
        RELEASE_BACKEND_ORDER="$RELEASE_BACKEND_FLAG"
    fi
}

# _release_backend_probe_one PATH -> 0 when `PATH --version` runs. On failure
# RELEASE_BACKEND_ERR is the reason, in git's own words when it said any.
_release_backend_probe_one() {
    local p="$1" out rc=0
    RELEASE_BACKEND_ERR=""
    if [ ! -e "$p" ]; then RELEASE_BACKEND_ERR="not found"; return 1; fi
    if [ ! -x "$p" ] || [ -d "$p" ]; then RELEASE_BACKEND_ERR="not an executable file"; return 1; fi
    out="$("$p" --version </dev/null 2>&1)" || rc=$?
    if [ "$rc" -ne 0 ]; then
        out="$(printf '%s\n' "$out" | head -3 | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
        RELEASE_BACKEND_ERR="exit $rc${out:+: $out}"
        return 1
    fi
    return 0
}

# _release_backend_probe NAME PROGRAM -> 0, and RELEASE_BACKEND_FOUND is the
# first path that runs. RELEASE_BACKEND_TRIED gets one line per path.
_release_backend_probe() {
    local name="$1" p n=0
    RELEASE_BACKEND_FOUND=""
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        n=$((n + 1))
        if _release_backend_probe_one "$p"; then
            RELEASE_BACKEND_FOUND="$p"
            return 0
        fi
        RELEASE_BACKEND_TRIED="${RELEASE_BACKEND_TRIED}
  $p: $RELEASE_BACKEND_ERR"
    done <<EOF_CAND
$(release_backend_paths "$name")
EOF_CAND
    if [ "$n" -eq 0 ]; then
        RELEASE_BACKEND_TRIED="${RELEASE_BACKEND_TRIED}
  (no $( [ "$RELEASE_BACKEND_LEGACY" -eq 1 ] && printf 'program on PATH' || printf 'path listed'))"
    fi
    return 1
}

# release_backend_resolve_gh: every backend needs gh (pull requests, CI, the
# GitHub release), so this runs first and stops the run when there is none.
release_backend_resolve_gh() {
    RELEASE_BACKEND_TRIED=""
    if _release_backend_probe gh gh; then
        GH_BIN="$RELEASE_BACKEND_FOUND"
        return 0
    fi
    die "no gh program runs, and a release needs it for pull requests, CI and the GitHub release. Tried:$RELEASE_BACKEND_TRIED
       Install it from https://cli.github.com    (or use --tag-only --skip-ci)"
}

# release_backend_skipped: what the gh backend does not check, and why. Printed
# when gh is offered and again when it runs, so nobody finds out afterwards.
release_backend_skipped() {
    cat <<'EOF_SKIP'
  - worktree gate: your checkout is not looked at. The release is cut from
    origin's default branch as GitHub reports it, not from a clean local tree
  - gate guards (tests/check-helper-drift.sh, tests/test-shell-files.sh): not
    run here; CI ran the suite on this commit and the ci gate still requires it
  - README check (gu readme): skipped
  - commit identity: the changelog commit is made by GitHub, so it is checked
    against identities.yaml after it is made, and reported if it cannot be
    (the secret scan and lint run on a downloaded copy of the commit)
EOF_SKIP
}

_release_backend_install_shims() {
    local d="$RELEASE_BACKEND_SHIM"
    if [ -z "$d" ]; then
        d="$(mktemp -d "${TMPDIR:-/tmp}/gu-release-bin.XXXXXX")" || die "cannot create a directory for the backend programs"
        RELEASE_BACKEND_SHIM="$d"
    fi
    if [ "$BACKEND_KIND" = gh ]; then
        printf '#!/bin/sh\nprintf "git: refused. The gh release backend does not use git (git %%s)\\n" "$*" >&2\nexit 97\n' > "$d/git"
    else
        printf '#!/bin/sh\nexec '"'"'%s'"'"' "$@"\n' "$GIT_BIN" > "$d/git"
    fi
    if [ -n "$GH_BIN" ]; then
        printf '#!/bin/sh\nexec '"'"'%s'"'"' "$@"\n' "$GH_BIN" > "$d/gh"
    fi
    chmod +x "$d/git"
    [ ! -f "$d/gh" ] || chmod +x "$d/gh"
    case ":$PATH:" in
        ":$d:"*) ;;
        *) PATH="$d:$PATH"; export PATH ;;
    esac
}

# release_backend_select: sets BACKEND, BACKEND_KIND, GIT_BIN and the shims, or
# dies listing everything it tried. Backends in RELEASE_BACKEND_FAILED are
# passed over: they ran earlier in this run and then stopped.
release_backend_select() {
    local state="${1:-}" name picked=0 passed=""
    RELEASE_BACKEND_TRIED=""
    for name in $RELEASE_BACKEND_ORDER; do
        case " $RELEASE_BACKEND_FAILED " in *" $name "*) continue ;; esac
        case "$name" in
            git_homebrew|git_local)
                if _release_backend_probe "$name" git; then
                    BACKEND="$name"; BACKEND_KIND=git; GIT_BIN="$RELEASE_BACKEND_FOUND"
                    picked=1; break
                fi
                passed="${passed:+$passed, }$name"
                ;;
            gh)
                [ -n "$GH_BIN" ] || continue
                if [ -n "$RELEASE_BACKEND_FLAG" ]; then
                    warn "gh backend, because --backend gh was given. It skips these checks:"
                    release_backend_skipped >&2
                    BACKEND=gh; BACKEND_KIND=gh; GIT_BIN=""
                    picked=1; break
                fi
                warn "The git backends cannot run here. The gh backend needs no git, but it SKIPS:"
                release_backend_skipped >&2
                [ "$ASSUME_YES" -eq 0 ] || info "-y does not accept skipped checks, so this is answered No."
                if confirm "Release with the gh backend and skip those checks?" N; then
                    BACKEND=gh; BACKEND_KIND=gh; GIT_BIN=""
                    picked=1; break
                fi
                RELEASE_BACKEND_TRIED="${RELEASE_BACKEND_TRIED}
  gh backend: offered and not accepted"
                ;;
        esac
    done
    if [ "$picked" -eq 0 ]; then
        die "no release backend can run (order: ${RELEASE_BACKEND_ORDER// /, }). Tried:${RELEASE_BACKEND_TRIED:-
  (nothing: every backend in the order had already failed this run)}
       ${state:+$state
       }The known cause on a Mac: an Xcode update whose license was not accepted.
       Either accept it:  sudo xcodebuild -license accept
       or install a git that Xcode does not own:  tools/install_git.sh
       Or release through the API without git:  ./create_release.sh --backend gh
       (it skips checks; see docs/release.md). Then run ./create_release.sh again."
    fi
    # A backend passed over must be said, not silent: it is why a different
    # program is doing the release. (A path that is merely absent from the list
    # before one that runs is not reported: that is every Mac's /usr/local.)
    [ -z "$passed" ] || warn "the $passed backend cannot run, so it was passed over. Tried:$RELEASE_BACKEND_TRIED"
    _release_backend_install_shims
    if [ "$BACKEND_KIND" = gh ]; then
        info "backend: gh ($GH_BIN), no local git"
    else
        info "backend: $BACKEND (git: $GIT_BIN, gh: $GH_BIN)"
    fi
}

# backend_op NAME ARGS...: the operation NAME in the chosen backend. Both
# release_git_NAME and release_gh_NAME must exist; tests/test-release-backends.sh
# checks that every NAME used with backend_op does.
backend_op() {
    local op="$1"; shift
    if [ "$BACKEND_KIND" = gh ]; then "release_gh_$op" "$@"; else "release_git_$op" "$@"; fi
}

# release_backend_current_ok -> 0 while the chosen program still runs.
release_backend_current_ok() {
    local prog="$GIT_BIN"
    [ "$BACKEND_KIND" = gh ] && prog="$GH_BIN"
    _release_backend_probe_one "$prog"
}

# release_backend_recheck STATE
# Ask again, just before a step that cannot be taken back. STATE says what is
# and is not done, for the message when nothing can run.
release_backend_recheck() {
    local state="$1" was="$BACKEND" err
    if release_backend_current_ok; then return 0; fi
    err="$RELEASE_BACKEND_ERR"
    warn "the $was backend stopped running: $err"
    if [ "$BACKEND_KIND" = gh ]; then
        die "gh does not run, and every backend needs it.
       gh: $err
       $state"
    fi
    RELEASE_BACKEND_FAILED="$RELEASE_BACKEND_FAILED $was"
    release_backend_select "$state"
    warn "continuing with the $BACKEND backend instead of $was"
}

# release_backend_list: --list-backends. What would be chosen, and why not the
# others, without choosing anything.
release_backend_list() {
    local name p n
    if [ "$RELEASE_BACKEND_LEGACY" -eq 1 ]; then
        printf 'no release_backend block in release.yaml: git_local, with git and gh taken from PATH\n'
    fi
    printf 'order: %s\n' "${RELEASE_BACKEND_ORDER// /, }"
    for name in gh $RELEASE_BACKEND_ORDER; do
        # gh is listed first as the program every backend needs; a gh entry in
        # the order is the same list and is not printed twice.
        if [ "$name" = gh ]; then
            case "$RELEASE_BACKEND_SEEN_GH" in 1) continue ;; esac
            RELEASE_BACKEND_SEEN_GH=1
            printf '\ngh program (every backend needs it):\n'
        else
            printf '\n%s:\n' "$name"
        fi
        n=0
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            n=$((n + 1))
            if _release_backend_probe_one "$p"; then printf '  %s: runs\n' "$p"
            else printf '  %s: %s\n' "$p" "$RELEASE_BACKEND_ERR"; fi
        done <<EOF_LIST
$(release_backend_paths "$name")
EOF_LIST
        [ "$n" -gt 0 ] || printf '  (none)\n'
    done
}

release_backend_cleanup() {
    [ -z "$RELEASE_BACKEND_SHIM" ] || rm -rf "$RELEASE_BACKEND_SHIM"
    RELEASE_BACKEND_SHIM=""
}
