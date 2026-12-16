# shellcheck shell=bash
# =============================================================================
# File:        lib/release-tarball.bash
# =============================================================================
#
# DESCRIPTION: The release tarball create_release.sh builds after it pushes the
#   tag. For tag v0.3.0 of repo "env" it writes, under the output directory
#   (dist/ in the repo root):
#
#     env-0.3.0.tar.gz          every file of the tag, under the top folder
#                               env-0.3.0/
#     env-0.3.0.tar.gz.sha256   "<hash>  env-0.3.0.tar.gz", the format that
#                               `shasum -a 256 -c` and `sha256sum -c` read
#                               when run inside the output directory
#
#   The same tag always gives the same bytes: `git archive` stamps every entry
#   with the tag's commit time, and `gzip -n` leaves the file name and the
#   clock out of the gzip header. A re-run therefore overwrites the pair with
#   identical files, which is what makes the step idempotent.
#
#   What goes in is the whole tag, or the file list of a package manifest
#   (packaging/manifest-cli.yaml, release.tarball_manifest in release.yaml).
#   create_release.sh and scripts/build-tarball.sh read a manifest with the
#   same function, from the commit being packaged, so both ship the same files.
#
#   The build command is one function, release_tarball_archive, which asks the
#   chosen backend (backend_op tarball_archive): the git backends run
#   `git archive`; the gh backend downloads gh api repos/<slug>/tarball/<tag>
#   (whole repo only) and repacks it under the same top folder. The
#   temporary-name, checksum and move logic below is shared.
#
#   Sourced after lib/common.bash (info, ok, err, die) by create_release.sh and
#   scripts/build-tarball.sh. It reads DRY (1 = print the commands, run nothing;
#   unset counts as 0). The manifest is read with lib/yaml-subset.bash.
#
# STATE:
#   Lives in the output directory only. It is derived data: delete it and a
#   re-run rebuilds it from the tag. Nothing is written to the repo, to .git,
#   or to origin. The tarball a release carries is built the same way by
#   scripts/publish-release.sh, from the same tag.
#   dist/ is in .gitignore; tests/test-create-release.sh guards that, because
#   an unignored dist/ would make the clean-tree gate refuse the next release.
#
# FAILURE MODES:
#   Every file is first written as a hidden ".<name>.tmp.<pid>" in the output
#   directory, then moved into place, so a failure leaves no partial tarball
#   or checksum under the final name. The tarball is moved before its checksum:
#   a final checksum file therefore always has its tarball. A run killed with
#   no chance to clean up leaves hidden .tmp files in the output directory;
#   the next run for the same name removes them first. A tarball moved without
#   its checksum (killed between the two moves) is rebuilt whole on re-run.
#
# FUNCTIONS:
#   release_tarball_sha_cmd                   print the SHA-256 command words
#                                             ("shasum -a 256" or "sha256sum");
#                                             return 1 when neither exists
#   release_tarball_archive TAG PREFIX [PATH...]
#                                             write the tar stream of TAG to
#                                             stdout; PATH... defaults to "."
#   release_tarball_build TAG NAME OUT_DIR [PATH...]
#                                             build OUT_DIR/NAME.tar.gz and its
#                                             .sha256; return 1 after saying why
#   release_tarball_path_ok PATH              return 0 when PATH is a plain
#                                             repo-relative file name
#   release_tarball_manifest_load REF FILE    read the manifest FILE as committed
#                                             at REF into TARBALL_MANIFEST_NAME
#                                             and the TARBALL_MANIFEST_FILES
#                                             array; return 1 after saying why.
#                                             Run it at the top of the repo
#
# =============================================================================

# release_tarball_sha_cmd -> the SHA-256 command, or return 1. shasum ships
# with macOS (Perl) and Linux git packages; sha256sum with GNU coreutils.
release_tarball_sha_cmd() {
    if command -v shasum >/dev/null 2>&1; then
        printf '%s\n' "shasum -a 256"
    elif command -v sha256sum >/dev/null 2>&1; then
        printf '%s\n' "sha256sum"
    else
        return 1
    fi
}

if ! declare -F yaml_subset_parse >/dev/null 2>&1; then
    # shellcheck source=yaml-subset.bash
    source "$(dirname "${BASH_SOURCE[0]}")/yaml-subset.bash"
fi

# release_tarball_path_ok PATH -> 0 when PATH names one file inside the repo.
# git reads a pathspec, not a name: a leading ":" is magic and * ? [ are
# patterns, either of which would ship files nobody listed.
release_tarball_path_ok() {
    case "${1:-}" in
        ""|/*|*/|-*|:*) return 1 ;;
        *'*'*|*'?'*|*'['*|*\\*) return 1 ;;
    esac
    case "/$1/" in
        */../*|*/./*|*//*) return 1 ;;
    esac
    return 0
}

# release_tarball_manifest_load REF FILE
# Every listed path must be a file at REF: git archive would fail on a missing
# one, and would take everything under a directory. Sets nothing on failure.
TARBALL_MANIFEST_NAME=""
TARBALL_MANIFEST_FILES=()
release_tarball_manifest_load() {
    local ref="$1" file="$2"
    local d flat key val name="" seen="" n=0
    local -a files
    TARBALL_MANIFEST_NAME=""
    TARBALL_MANIFEST_FILES=()
    d="$(mktemp -d "${TMPDIR:-/tmp}/gu-manifest.XXXXXX")" || { err "cannot create a scratch directory"; return 1; }
    if ! git show "$ref:$file" > "$d/manifest.yaml" 2>/dev/null; then
        rm -rf "$d"
        err "no $file in $ref"
        return 1
    fi
    if ! flat="$(yaml_subset_parse "$d/manifest.yaml" 1)"; then
        rm -rf "$d"
        err "$file in $ref is not a readable manifest (the line is named above)"
        return 1
    fi
    rm -rf "$d"
    while IFS=$'\t' read -r key val; do
        case "$key" in
            name) name="$val" ;;
            'files[]')
                release_tarball_path_ok "$val" \
                    || { err "$file: \"$val\" is not a file path inside the repo"; return 1; }
                case "$seen" in
                    *$'\n'"$val"$'\n'*) err "$file: \"$val\" is listed twice"; return 1 ;;
                esac
                seen="$seen"$'\n'"$val"$'\n'
                [ "$(git cat-file -t "$ref:$val" 2>/dev/null)" = blob ] \
                    || { err "$file: \"$val\" is not a file in $ref"; return 1; }
                files[n]="$val"
                n=$((n + 1))
                ;;
            "") ;;
            *) err "$file: \"$key\" is not a known key; the keys are name and files"; return 1 ;;
        esac
    done <<EOF_FLAT
$flat
EOF_FLAT
    case "$name" in
        ""|[.-]*|*[!A-Za-z0-9._-]*) err "$file needs a name: letters, digits, dot, dash or underscore"; return 1 ;;
    esac
    [ "$n" -gt 0 ] || { err "$file lists no files"; return 1; }
    TARBALL_MANIFEST_NAME="$name"
    TARBALL_MANIFEST_FILES=("${files[@]}")
    return 0
}

# release_tarball_archive TAG PREFIX [PATH...]
# The one command a backend replaces. Uncompressed tar on stdout, every entry
# below PREFIX/. PATH... are repo-relative; "." is the whole tree.
release_tarball_archive() {
    local tag="$1" prefix="$2"
    shift 2
    [ $# -gt 0 ] || set -- .
    # create_release.sh has chosen a backend (lib/release-backend.bash): the
    # backend writes the tar stream, because the gh backend has no git to ask.
    # Used on its own, as the tests of this module do, it is git archive.
    if declare -F backend_op >/dev/null 2>&1 && [ -n "${BACKEND_KIND:-}" ]; then
        backend_op tarball_archive "$tag" "$prefix" "$@"
    else
        git archive --format=tar --prefix="$prefix/" "$tag" -- "$@"
    fi
}

# release_tarball_build TAG NAME OUT_DIR [PATH...]
release_tarball_build() {
    local tag="$1" name="$2" out="$3"
    shift 3
    local paths=("$@")
    [ ${#paths[@]} -gt 0 ] || paths=(.)
    local final="$out/$name.tar.gz" sumfile="$out/$name.tar.gz.sha256"
    local sha_cmd
    sha_cmd="$(release_tarball_sha_cmd)" || {
        err "no SHA-256 tool: install shasum or sha256sum (both ship with the OS)"
        return 1
    }

    if [ "${DRY:-0}" -eq 1 ]; then
        printf '  [dry-run] git archive --format=tar --prefix=%s/ %s -- %s | gzip -n > %s\n' \
               "$name" "$tag" "${paths[*]}" "$final"
        printf '  [dry-run] %s %s > %s\n' "$sha_cmd" "$final" "$sumfile"
        return 0
    fi

    mkdir -p "$out" || { err "cannot create $out"; return 1; }
    # A previous run killed without cleanup leaves these; they are never read.
    rm -f "$out/.$name.tar.gz.tmp."* "$out/.$name.tar.gz.sha256.tmp."*
    local tmp_tar="$out/.$name.tar.gz.tmp.$$" tmp_sum="$out/.$name.tar.gz.sha256.tmp.$$"

    local -a st
    release_tarball_archive "$tag" "$name" "${paths[@]}" | gzip -n > "$tmp_tar"
    st=("${PIPESTATUS[@]}")
    if [ "${st[0]}" -ne 0 ] || [ "${st[1]}" -ne 0 ]; then
        rm -f "$tmp_tar"
        err "could not archive $tag (archive exit ${st[0]}, gzip exit ${st[1]})"
        return 1
    fi
    # A tar that cannot be listed is not worth a checksum.
    tar -tzf "$tmp_tar" >/dev/null 2>&1 || {
        rm -f "$tmp_tar"
        err "the archive of $tag is not a readable .tar.gz; nothing was kept"
        return 1
    }

    # Hash the bytes through stdin so the file name written is the final one,
    # not the temporary one.
    local hash
    # shellcheck disable=SC2086  # sha_cmd is deliberately two words for shasum
    hash="$($sha_cmd < "$tmp_tar" | awk '{ print $1; exit }')"
    case "$hash" in
        *[!0-9a-f]*|"") rm -f "$tmp_tar"; err "could not compute the SHA-256 of the archive"; return 1 ;;
    esac
    printf '%s  %s\n' "$hash" "$name.tar.gz" > "$tmp_sum" \
        || { rm -f "$tmp_tar" "$tmp_sum"; err "cannot write $tmp_sum"; return 1; }

    mv -f "$tmp_tar" "$final" || { rm -f "$tmp_tar" "$tmp_sum"; err "cannot move the tarball to $final"; return 1; }
    mv -f "$tmp_sum" "$sumfile" || { rm -f "$tmp_sum"; err "cannot move the checksum to $sumfile"; return 1; }
    ok "built $final"
    info "sha256 $hash"
    return 0
}
