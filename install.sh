#!/usr/bin/env bash
# =============================================================================
# File:        install.sh
# =============================================================================
#
# DESCRIPTION: Install the good-utils command-line package (gu and the tools in
#   bin/) on Linux, or on a Mac without Homebrew. It is published with each
#   release and is made to be piped into bash, so it needs nothing from this
#   repository. docs/install.md says how to use it.
#
#   It downloads gu-<version>.tar.gz and its .sha256, checks one against the
#   other, unpacks into <prefix>/share/gu/<version>, points
#   <prefix>/share/gu/current at that version and links gu and every tool into
#   <prefix>/bin. It never edits a shell startup file.
#
# USAGE:
#   install.sh [--version X] [--prefix DIR]     install, or change version
#   install.sh --uninstall [--prefix DIR]       remove what it installed
#   install.sh -h | --help
#
#   Piped:  curl -fsSL <url>/install.sh | bash -s -- --version 0.1.0
#
# ENVIRONMENT:
#   GU_RELEASE_BASE_URL  Where the releases are, https:// or file://. The layout
#                        under it is GitHub's: latest/download/VERSION and
#                        download/v<version>/<file>.
#
# NEEDS: bash 3.2 or newer, curl or wget, shasum or sha256sum, tar, gzip,
#   realpath, git, gh. All are checked before anything is written.
#
# EXIT CODES:
#   0 - Done
#   1 - Not done; the reason is printed
#   2 - Bad usage
#
# STATE: <prefix>/share/gu/ (one folder per installed version, the link
#   "current", and installed.txt, the list of what was created) and the links in
#   <prefix>/bin. installed.txt is written before the things it lists, so a
#   killed run never leaves something it does not know about.
#
# FAILURE AND RECOVERY: nothing is moved into place before the checksum passes.
#   A run that is killed can be run again: it removes its leftover
#   <prefix>/share/gu/.tmp.* folder, takes over its lock and finishes. The same
#   holds for --uninstall. Old versions stay until --uninstall, so
#   --version <old> goes back.
#
# =============================================================================
set -uo pipefail

# --- settings ----------------------------------------------------------------
# A piped script has no file to read settings from before it has downloaded
# something, so what it needs to know is here and not in a YAML file.
# tests/test-install.sh keeps REPO_SLUG, PACKAGE and TAG_PREFIX in step with the
# repository's own files. Which tools are linked is not a setting: it is every
# file in the package's bin/, plus gu.
REPO_SLUG="amit-varde/good-utils"
PACKAGE="gu"                     # packaging/manifest-cli.yaml, name
TAG_PREFIX="v"                   # release.yaml, release_schema.tag_prefix
NEEDS="tar gzip realpath git gh" # plus a downloader and a SHA-256 command
DEFAULT_PREFIX_UNDER_HOME=".local"

# --- state of this run -------------------------------------------------------
PREFIX=""
VERSION=""
UNINSTALL=0
SHARE=""
BINDIR=""
LIST=""     # <share>/installed.txt
LOCK=""
TMP=""
LOCKED=0
NEW_DIRS="" # folders this run made, deepest first, removed again if left empty

say()  { printf '%s\n' "$*"; }
die()  { printf 'install.sh: %s\n' "$*" >&2; exit 1; }
usage_err() { printf 'install.sh: %s\nTry: install.sh --help\n' "$*" >&2; exit 2; }

usage() {
    cat <<'EOF'
Install the good-utils command-line tools (gu and the tools in bin/).

usage: install.sh [--version X] [--prefix DIR]   install, or change version
       install.sh --uninstall [--prefix DIR]     remove what it installed

  --version X   the release to install (default: the latest)
  --prefix DIR  install under DIR/share/gu and link into DIR/bin
                (default: ~/.local)
  --uninstall   remove the links and folders an earlier run created
  -h, --help    this text

When piped:  curl -fsSL <url>/install.sh | bash -s -- --version 0.1.0

Environment: GU_RELEASE_BASE_URL (https:// or file://) replaces the GitHub
releases URL.
EOF
}

version_ok() {
    case "$1" in ""|[!0-9]*|*[!0-9A-Za-z.+-]*) return 1 ;; esac
    return 0
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --version)   [ $# -gt 1 ] || usage_err "--version needs a version"; VERSION="$2"; shift ;;
            --version=*) VERSION="${1#--version=}"; [ -n "$VERSION" ] || usage_err "--version needs a version" ;;
            --prefix)    [ $# -gt 1 ] && [ -n "$2" ] || usage_err "--prefix needs a directory"; PREFIX="$2"; shift ;;
            --prefix=*)  PREFIX="${1#--prefix=}"; [ -n "$PREFIX" ] || usage_err "--prefix needs a directory" ;;
            --uninstall) UNINSTALL=1 ;;
            -h|--help)   usage; exit 0 ;;
            *)           usage_err "unknown argument: $1" ;;
        esac
        shift
    done
    [ "$UNINSTALL" -eq 0 ] || [ -z "$VERSION" ] || usage_err "--uninstall removes every version; it takes no --version"
    if [ -n "$VERSION" ]; then
        VERSION="${VERSION#"$TAG_PREFIX"}"
        version_ok "$VERSION" || usage_err "not a version: $VERSION"
    fi
}

set_paths() {
    if [ -z "$PREFIX" ]; then
        [ -n "${HOME:-}" ] || die "HOME is not set; pass --prefix DIR"
        PREFIX="$HOME/$DEFAULT_PREFIX_UNDER_HOME"
    fi
    # Links and installed.txt hold absolute paths, one to a line.
    case "$PREFIX" in *$'\n'*) die "the prefix must not hold a line break" ;; esac
    case "$PREFIX" in /*) ;; *) PREFIX="$PWD/$PREFIX" ;; esac
    while [ "$PREFIX" != / ] && [ "${PREFIX%/}" != "$PREFIX" ]; do PREFIX="${PREFIX%/}"; done
    PREFIX="${PREFIX%/}"
    SHARE="$PREFIX/share/$PACKAGE"
    BINDIR="$PREFIX/bin"
    LIST="$SHARE/installed.txt"
    LOCK="$SHARE/.lock"
}

check_needs() {
    local c missing=""
    command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 || missing="$missing curl-or-wget"
    command -v shasum >/dev/null 2>&1 || command -v sha256sum >/dev/null 2>&1 || missing="$missing shasum-or-sha256sum"
    for c in $NEEDS; do
        command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
    done
    [ -z "$missing" ] || die "missing:$missing. Nothing was installed."
    # A Mac without the command line tools has a git that only asks to install them.
    git --version >/dev/null 2>&1 || die "git is on PATH but does not run. Nothing was installed."
    gh --version >/dev/null 2>&1 || die "gh is on PATH but does not run. Nothing was installed."
}

cleanup() {
    local d
    [ -z "$TMP" ] || rm -rf "$TMP"
    [ "$LOCKED" -eq 0 ] || rm -f "$LOCK"
    if [ -n "$NEW_DIRS" ]; then
        while IFS= read -r d; do
            [ -z "$d" ] || rmdir "$d" 2>/dev/null || true
        done <<<"$NEW_DIRS"
    fi
}

# make_dirs DIR: mkdir -p, remembering what was not there.
make_dirs() {
    local d="$1" new=""
    while [ -n "$d" ] && [ ! -e "$d" ]; do
        new="$new$d"$'\n'
        d="${d%/*}"
    done
    mkdir -p "$1" || die "cannot create $1"
    NEW_DIRS="$new$NEW_DIRS"
}

# One run at a time in a share folder. The lock is a link whose target is the
# process id, so it is made with its content in one step, and one left by a
# killed run is recognised and taken over.
take_lock() {
    local pid
    if ! ln -s "$$" "$LOCK" 2>/dev/null; then
        pid="$(readlink "$LOCK" 2>/dev/null)" || pid=""
        if [ -n "$pid" ] && [ "$pid" != "$$" ] && kill -0 "$pid" 2>/dev/null; then
            die "another install.sh (process $pid) is working in $SHARE. If it is not, remove $LOCK"
        fi
        rm -f "$LOCK"
        ln -s "$$" "$LOCK" || die "cannot lock $SHARE"
    fi
    LOCKED=1
}

# Under the lock, any .tmp.* folder belongs to a run that was killed.
new_scratch() {
    rm -rf "$SHARE"/.tmp.*
    TMP="$(mktemp -d "$SHARE/.tmp.XXXXXX")" || die "cannot create a folder in $SHARE"
}

# fetch URL FILE
fetch() {
    case "$1" in
        file://*)
            if command -v curl >/dev/null 2>&1; then
                curl -fsS --proto '=file' -o "$2" "$1"
            else
                cp "${1#file://}" "$2"
            fi ;;
        *)
            if command -v curl >/dev/null 2>&1; then
                curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 -o "$2" "$1"
            else
                wget -q -O "$2" "$1"
            fi ;;
    esac || die "cannot download $1"
}

sha256_of() {
    local line
    if command -v shasum >/dev/null 2>&1; then
        line="$(shasum -a 256 "$1")" || return 1
    else
        line="$(sha256sum "$1")" || return 1
    fi
    printf '%s\n' "${line%% *}"
}

# Is PATH a link this script made: one that points into the share folder?
is_ours() {
    local target
    [ -L "$1" ] || return 1
    target="$(readlink "$1")" || return 1
    case "$target" in "$SHARE"/*) return 0 ;; esac
    return 1
}

# put_link TARGET LINK: replace LINK in one step.
put_link() {
    if [ -L "$2" ] && [ "$(readlink "$2")" = "$1" ]; then return 0; fi
    rm -f "$TMP/link"
    { ln -s "$1" "$TMP/link" && mv -f "$TMP/link" "$2"; } || die "cannot create the link $2"
}

# Point <share>/current at a version in one rename. Plain mv would move the new
# link INTO the folder the old one points at: GNU mv needs -T, BSD mv needs -h.
point_current() {
    rm -f "$TMP/current"
    ln -s "$1" "$TMP/current" || die "cannot create a link in $TMP"
    mv -fT "$TMP/current" "$SHARE/current" 2>/dev/null \
        || mv -fh "$TMP/current" "$SHARE/current" \
        || die "cannot point $SHARE/current at $1"
}

# write_list LINES: replace installed.txt in one step.
write_list() {
    {
        printf '# Written by install.sh; read by install.sh --uninstall.\n'
        printf '%s' "$1" | LC_ALL=C sort -u
    } >"$TMP/installed.txt" || die "cannot write in $TMP"
    mv -f "$TMP/installed.txt" "$LIST" || die "cannot write $LIST"
}

list_entries() { # installed.txt without its comment
    local line
    [ -f "$LIST" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ""|\#*) ;; *) printf '%s\n' "$line" ;; esac
    done <"$LIST"
}

# Refuse a tarball with anything outside its own top folder.
check_tarball() { # FILE TOP
    local entries e
    entries="$(tar -tzf "$1")" || die "cannot read the downloaded tarball"
    while IFS= read -r e; do
        case "$e" in "$2"/*|"$2") ;; *) die "the tarball has an entry outside $2/: $e" ;; esac
        case "/$e/" in */../*) die "the tarball has an entry with ..: $e" ;; esac
    done <<<"$entries"
}

do_install() {
    local base asset url want got top pkg f name target line
    local links="" names="" taken="" entries="" prev same="" keep="" dest

    check_needs

    base="${GU_RELEASE_BASE_URL:-https://github.com/$REPO_SLUG/releases}"
    base="${base%/}"
    case "$base" in
        https://*|file://*) ;;
        *) die "GU_RELEASE_BASE_URL must start with https:// or file://" ;;
    esac

    [ ! -L "$SHARE/current" ] && [ -e "$SHARE/current" ] && die "$SHARE/current is not a link; move it away first"
    make_dirs "$SHARE"
    take_lock
    new_scratch

    if [ -z "$VERSION" ]; then
        fetch "$base/latest/download/VERSION" "$TMP/VERSION"
        VERSION="$(cat "$TMP/VERSION")"
        VERSION="${VERSION%%[[:space:]]*}"
        version_ok "$VERSION" || die "$base/latest/download/VERSION does not hold a version"
    fi

    top="$PACKAGE-$VERSION"
    asset="$top.tar.gz"
    url="$base/download/$TAG_PREFIX$VERSION/$asset"
    say "Downloading $url"
    fetch "$url" "$TMP/$asset"
    fetch "$url.sha256" "$TMP/$asset.sha256"

    want=""
    read -r want _ <"$TMP/$asset.sha256" || true
    case "$want" in *[!0-9a-f]*) want="" ;; esac
    [ "${#want}" -eq 64 ] || die "$url.sha256 does not hold a SHA-256. Nothing was installed."
    got="$(sha256_of "$TMP/$asset")" || die "cannot hash the download"
    [ "$got" = "$want" ] || die "checksum mismatch for $asset (expected $want, got $got). Nothing was installed."

    check_tarball "$TMP/$asset" "$top"
    mkdir "$TMP/stage" || die "cannot create a folder in $TMP"
    tar -xzf "$TMP/$asset" -C "$TMP/stage" || die "cannot unpack $asset"
    pkg="$TMP/stage/$top"
    [ -x "$pkg/plugins/gu/bin/gu" ] || die "$asset has no plugins/gu/bin/gu"
    got="$(cat "$pkg/plugins/gu/VERSION" 2>/dev/null)"
    [ "${got%%[[:space:]]*}" = "$VERSION" ] || die "$asset holds version ${got:-unknown}, not $VERSION"
    printf '%s\n' "$want" >"$pkg/.tarball.sha256" || die "cannot write in $pkg"

    # What goes on PATH: one "name<space>path in the package" line each.
    links="gu plugins/gu/bin/gu"$'\n'
    for f in "$pkg"/bin/*; do
        [ -f "$f" ] && [ -x "$f" ] || continue
        links="$links${f##*/} bin/${f##*/}"$'\n'
    done

    # Everything that could be in the way is looked at before anything changes.
    while read -r name target; do
        [ -n "$name" ] || continue
        names="$names $name"
        f="$BINDIR/$name"
        if { [ -e "$f" ] || [ -L "$f" ]; } && ! is_ours "$f"; then taken="$taken $f"; fi
    done <<<"$links"
    [ -z "$taken" ] || die "these exist and are not from this installer:$taken. Move them away, or pass another --prefix. Nothing was installed."
    dest="$SHARE/$VERSION"
    if [ -L "$dest" ] || { [ -e "$dest" ] && [ ! -d "$dest" ]; }; then
        die "$dest is not a folder; move it away first"
    fi
    make_dirs "$BINDIR"

    # The list first: what it names may not exist yet, never the other way round.
    entries="dir $dest"$'\n'"link $SHARE/current"$'\n'
    for name in $names; do entries="${entries}link $BINDIR/$name"$'\n'; done
    prev="$(list_entries)"
    [ -z "$prev" ] || entries="$prev"$'\n'"$entries"
    write_list "$entries"

    # The same tarball already unpacked is left alone; anything else is replaced.
    if [ -d "$dest" ]; then
        got="$(cat "$dest/.tarball.sha256" 2>/dev/null)" || got=""
        if [ "$got" = "$want" ]; then same=1; else mv "$dest" "$TMP/old" || die "cannot replace $dest"; fi
    fi
    [ -n "$same" ] || mv "$pkg" "$dest" || die "cannot move the package to $dest"

    point_current "$VERSION"
    while read -r name target; do
        [ -n "$name" ] || continue
        put_link "$SHARE/current/$target" "$BINDIR/$name"
    done <<<"$links"

    # Links of an earlier version's tools that this one does not have.
    while IFS= read -r line; do
        case "$line" in
            "link $BINDIR/"*)
                f="${line#link }"
                case " $names " in
                    *" ${f##*/} "*) ;;
                    *) if is_ours "$f"; then rm -f "$f" || die "cannot remove $f"; fi
                       continue ;;
                esac ;;
            "dir "*) [ -d "${line#dir }" ] || continue ;;
        esac
        keep="$keep$line"$'\n'
    done <<<"$(list_entries)"
    write_list "$keep"

    say "Installed $PACKAGE $VERSION in $dest"
    say "Linked into $BINDIR:$names"
    case ":${PATH:-}:" in
        *":$BINDIR:"*) ;;
        *) say ""
           say "$BINDIR is not on your PATH. Add this line to your shell's startup file:"
           say "  export PATH=\"$BINDIR:\$PATH\"" ;;
    esac
}

do_uninstall() {
    local entries line f name

    if [ ! -d "$SHARE" ]; then say "Nothing to uninstall under $PREFIX."; return 0; fi
    take_lock
    if [ ! -f "$LIST" ]; then
        # A run that was killed before it listed anything, or after it removed
        # the list: only its scratch folder can be left.
        rm -rf "$SHARE"/.tmp.*
        rm -f "$LOCK"; LOCKED=0
        rmdir "$SHARE" 2>/dev/null || true
        say "Nothing to uninstall under $PREFIX."
        return 0
    fi
    new_scratch
    entries="$(list_entries)"

    # Links first, so no command is left pointing at a half-removed version.
    while IFS= read -r line; do
        case "$line" in "link "*) f="${line#link }" ;; *) continue ;; esac
        if [ ! -e "$f" ] && [ ! -L "$f" ]; then
            say "Already gone: $f"
        elif [ "$f" = "$SHARE/current" ] && [ -L "$f" ]; then
            rm -f "$f" || die "cannot remove $f"
        elif [ "${f%/*}" = "$BINDIR" ] && is_ours "$f"; then
            rm -f "$f" || die "cannot remove $f"
        else
            say "Kept, it is no longer this installer's link: $f"
        fi
    done <<<"$entries"

    while IFS= read -r line; do
        case "$line" in "dir "*) f="${line#dir }" ;; *) continue ;; esac
        name="${f##*/}"
        if [ "$f" != "$SHARE/$name" ] || ! version_ok "$name"; then
            say "Kept, not a version folder of $SHARE: $f"
        elif [ ! -d "$f" ] || [ -L "$f" ]; then
            say "Already gone: $f"
        else
            # Out of its place in one step, so a kill never leaves half a version
            # that a later install would take for a whole one.
            mv "$f" "$TMP/$name" || die "cannot remove $f"
        fi
    done <<<"$entries"

    rm -rf "$TMP" || die "cannot remove $TMP"
    TMP=""
    rm -f "$LIST" || die "cannot remove $LIST"
    rm -f "$LOCK"; LOCKED=0
    if rmdir "$SHARE" 2>/dev/null; then
        say "Uninstalled from $PREFIX."
    else
        say "Uninstalled from $PREFIX. Kept $SHARE: it holds files this installer did not create."
    fi
}

main() {
    parse_args "$@"
    set_paths
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    if [ "$UNINSTALL" -eq 1 ]; then do_uninstall; else do_install; fi
}

# The braces make a download cut off anywhere a syntax error, not a half run.
{ main "$@"; exit; }
