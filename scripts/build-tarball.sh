#!/usr/bin/env bash
# =============================================================================
# File:        scripts/build-tarball.sh
# =============================================================================
#
# DESCRIPTION: Build the command-line package of one commit:
#     <out>/gu-<version>.tar.gz          the files of the package manifest,
#                                        under the top folder gu-<version>/
#     <out>/gu-<version>.tar.gz.sha256   "<hash>  gu-<version>.tar.gz"
#   The name and the file list come from the manifest (release.tarball_manifest
#   in release.yaml), the version from release.version_file. All three are read
#   from the commit being packaged, not from the working tree, so the same
#   commit always gives the same bytes. The build itself is
#   release_tarball_build in lib/release-tarball.bash, the one create_release.sh
#   runs after it pushes a tag.
#
# USAGE:
#   scripts/build-tarball.sh                      # HEAD, into dist/
#   scripts/build-tarball.sh --ref v0.1.0
#   scripts/build-tarball.sh --out /path/to/dir
#   scripts/build-tarball.sh -h | --help
#
# OPTIONS:
#   --ref REF   The tag or commit to package (default HEAD). Uncommitted
#               changes are never in the tarball.
#   --out DIR   Where to write the two files (default dist/ in the repo root)
#
# EXIT CODES:
#   0 - Built
#   1 - Not built; the reason is printed, and nothing is left under either name
#   2 - Bad usage
#
# OTHER:
#   State: the two files in the output directory, nothing else. They are derived
#   data: delete them, or run again. A killed run leaves hidden .tmp files there,
#   which the next run for the same name removes.
#
# =============================================================================
set -uo pipefail

_SELF="${BASH_SOURCE[0]}"
REPO="$(cd "$(dirname "$_SELF")/.." && pwd)" || exit 1
# shellcheck source=../lib/common.bash
source "$REPO/lib/common.bash"
# shellcheck source=../lib/release-conf.bash
source "$REPO/lib/release-conf.bash"
# shellcheck source=../lib/release-tarball.bash
source "$REPO/lib/release-tarball.bash"
handle_help "$@"

usage_err() { err "$*"; printf 'Try: scripts/build-tarball.sh --help\n' >&2; exit 2; }

REF=HEAD
OUT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --ref)   [ $# -gt 1 ] || usage_err "--ref needs a tag or a commit"; REF="$2"; shift ;;
        --ref=*) REF="${1#--ref=}" ;;
        --out)   [ $# -gt 1 ] || usage_err "--out needs a directory"; OUT="$2"; shift ;;
        --out=*) OUT="${1#--out=}" ;;
        -h|--help) show_help; exit 0 ;;
        *) usage_err "unknown argument: $1" ;;
    esac
    shift
done
case "$REF" in ""|-*) usage_err "--ref needs a tag or a commit" ;; esac
[ -n "$OUT" ] || OUT="$REPO/dist"
# The build runs at the top of the repo, so a relative --out is resolved first.
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac

# git archive reads its paths relative to the current directory.
cd "$REPO" || die "cannot enter $REPO"
git rev-parse --verify -q "$REF^{commit}" >/dev/null 2>&1 || die "$REF is not a tag or commit of $REPO"

CONF_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gu-build.XXXXXX")" || die "cannot create a scratch directory"
trap 'rm -rf "$CONF_DIR"' EXIT
git show "$REF:release.yaml" > "$CONF_DIR/release.yaml" 2>/dev/null || die "no release.yaml in $REF"
MANIFEST="$(release_conf_get release.tarball_manifest "$CONF_DIR/release.yaml")" || exit 1
[ -n "$MANIFEST" ] || die "release.yaml in $REF has no release.tarball_manifest"
release_tarball_path_ok "$MANIFEST" || die "release.tarball_manifest: \"$MANIFEST\" is not a file path inside the repo"
VERSION_FILE="$(release_conf_get release.version_file "$CONF_DIR/release.yaml")" || exit 1
[ -n "$VERSION_FILE" ] || die "release.yaml in $REF has no release.version_file"
VERSION="$(git show "$REF:$VERSION_FILE" 2>/dev/null | tr -d '[:space:]')" || die "no $VERSION_FILE in $REF"
case "$VERSION" in
    ""|[!0-9]*|*[!0-9A-Za-z.+-]*) die "$VERSION_FILE in $REF does not hold a version" ;;
esac

release_tarball_manifest_load "$REF" "$MANIFEST" || exit 1
if [ "$REF" = HEAD ] \
    && [ -n "$(git status --porcelain -- "$MANIFEST" "${TARBALL_MANIFEST_FILES[@]}" 2>/dev/null)" ]; then
    warn "uncommitted changes to packaged files are not in the tarball (it is built from HEAD)"
fi
release_tarball_build "$REF" "$TARBALL_MANIFEST_NAME-$VERSION" "$OUT" "${TARBALL_MANIFEST_FILES[@]}"
