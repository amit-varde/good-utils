#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        scripts/rename-skills.sh
# DESCRIPTION: Rename the gu skills, and every mention of them, in a repository,
#   following packaging/skill-rename.yaml. Run it on this repository, and on any
#   other repository that names a skill.
#
#   Each way of writing a skill is rewritten on its own:
#     /gu:push        -> /gu-git-push       what a person types
#     gu:push         -> gu:gu-git-push     the skill id given to the Skill tool
#     skills/push     -> skills/gu-git-push paths (in other repositories, only
#                                           under plugins/gu/)
#     name: push      -> name: gu-git-push  the skill's own frontmatter
#   A /gu:<name> right after a path character (<gitdir>/gu:lock) is a path and is
#   left alone, as are the keep_bare entries of the mapping. In this repository
#   the skill folders are moved with git mv, and dropped folders are removed.
# USAGE:       scripts/rename-skills.sh [--repo DIR] [--map FILE] [--apply]
#                --repo DIR  the repository to change (default: the current one)
#                --map FILE  the mapping (default: packaging/skill-rename.yaml)
#                --apply     make the changes; without it, only report them
# EXIT:        0 done or nothing to do, 1 refused or failed, 2 bad usage
# FAILURE:     Everything that can refuse does so before the first change: tracked
#   files with uncommitted changes, or a target skill folder that already exists
#   next to its source. A run that is killed leaves uncommitted changes and the
#   marker file <git dir>/gu-rename-skills.state; run the same command again to
#   finish (moved folders are skipped, and the patterns match old spellings
#   only). To start over instead: git reset --hard, then delete the marker.
#   A killed run can also leave one <file>.rs-tmp.<pid>: delete it.
# STATE:       Changes the work tree and the index of --repo. Commits nothing.
# -----------------------------------------------------------------------------
set -euo pipefail

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
die() { printf 'rename-skills: %s\n' "$*" >&2; exit 1; }
# shellcheck source=../lib/yaml-subset.bash
. "$SELF_ROOT/lib/yaml-subset.bash"

usage() { echo "usage: rename-skills.sh [--repo DIR] [--map FILE] [--apply]" >&2; exit 2; }

repo="." map="$SELF_ROOT/packaging/skill-rename.yaml" apply=0
while [ $# -gt 0 ]; do
    case "$1" in
        --repo) [ $# -ge 2 ] || usage; repo="$2"; shift 2 ;;
        --map)  [ $# -ge 2 ] || usage; map="$2"; shift 2 ;;
        --apply) apply=1; shift ;;
        -h|--help) sed -n '2,32p' "$0"; exit 0 ;;
        *) usage ;;
    esac
done

command -v perl >/dev/null 2>&1 || die "perl is required"
[ -f "$map" ] || die "no mapping file at $map"
top="$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" || die "$repo is not a git repository"
gitdir="$(git -C "$top" rev-parse --absolute-git-dir)"
marker="$gitdir/gu-rename-skills.state"

work="$(mktemp -d "${TMPDIR:-/tmp}/rename-skills.XXXXXX")" || die "cannot create a temporary folder"
tmp_file=""
cleanup() { rm -rf "$work"; if [ -n "$tmp_file" ]; then rm -f "$tmp_file"; fi; }
trap cleanup EXIT

# The mapping, split into one plain file per part.
yaml_subset_parse "$map" 1 >"$work/parsed" || die "cannot read $map"
: >"$work/names"; : >"$work/drop"; : >"$work/exclude"; : >"$work/include"; : >"$work/keep"
while IFS="$(printf '\t')" read -r key value; do
    case "$key" in
        skills.*)    printf '%s\t%s\n' "${key#skills.}" "$value" >>"$work/names" ;;
        'drop[]')    printf '%s\n' "$value" >>"$work/drop" ;;
        'exclude[]') printf '%s\n' "$value" >>"$work/exclude" ;;
        'include[]') printf '%s\n' "$value" >>"$work/include" ;;
        'keep_bare[]') printf '%s\n' "$value" >>"$work/keep" ;;
        *) die "$map: unknown key $key" ;;
    esac
done <"$work/parsed"
[ -s "$work/names" ] || die "$map lists no skills"
bad="$(awk -F '\t' '$2 !~ /^gu-[a-z]+(-[a-z]+)+$/ { print $1 " -> " $2 }' "$work/names")"
[ -z "$bad" ] || die "new names must be gu-<category>-<function>: $bad"

is_dropped() { grep -Fx -- "$1" "$work/drop" >/dev/null; }

# matches PATH LISTFILE -> 0 when a shell pattern of the list matches the path.
matches() {
    local pattern
    while IFS= read -r pattern; do
        # shellcheck disable=SC2254  # the pattern is meant to be a pattern
        case "$1" in $pattern) return 0 ;; esac
    done <"$2"
    return 1
}

# The plugin repository holds the skill folders; any other only names them.
skills_dir="plugins/gu/skills"
plugin=0; [ -d "$top/$skills_dir" ] && plugin=1

# Plan the folder moves, and refuse before changing anything.
: >"$work/moves"; : >"$work/removals"
if [ "$plugin" = 1 ]; then
    while IFS="$(printf '\t')" read -r old new; do
        [ -d "$top/$skills_dir/$old" ] || continue
        if is_dropped "$old"; then
            printf '%s\n' "$old" >>"$work/removals"
        else
            [ ! -e "$top/$skills_dir/$new" ] || die "$skills_dir/$new already exists next to $skills_dir/$old"
            printf '%s\t%s\n' "$old" "$new" >>"$work/moves"
        fi
    done <"$work/names"
fi

if [ "$apply" = 1 ]; then
    if [ ! -f "$marker" ]; then
        dirty="$(git -C "$top" status --porcelain --untracked-files=no)"
        [ -z "$dirty" ] || die "$top has uncommitted changes; commit them or set them aside first"
    fi
    printf 'started %s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" >"$marker" || die "cannot write $marker"
fi

moved=0 removed=0
while IFS= read -r old; do
    echo "delete  $skills_dir/$old"
    removed=$((removed + 1))
    if [ "$apply" = 1 ]; then
        git -C "$top" rm -r -q -- "$skills_dir/$old"
        rm -rf "${top:?}/$skills_dir/$old"
    fi
done <"$work/removals"
while IFS="$(printf '\t')" read -r old new; do
    echo "move    $skills_dir/$old -> $skills_dir/$new"
    moved=$((moved + 1))
    if [ "$apply" = 1 ]; then git -C "$top" mv -- "$skills_dir/$old" "$skills_dir/$new"; fi
done <"$work/moves"

cat >"$work/rewrite.pl" <<'PERL'
use strict;
use warnings;
my %new;
open my $names, '<', $ENV{RS_NAMES} or die "cannot read the names: $!\n";
while (<$names>) { chomp; my ($old, $to) = split /\t/; $new{$old} = $to; }
close $names;
my $alt = join '|', map { quotemeta } sort { length($b) <=> length($a) || $a cmp $b } keys %new;
my %keep = map { $_ => 1 } grep { length } split /\n/, $ENV{RS_KEEP};
local $/;
my $text = <STDIN>;
$text = '' unless defined $text;
my $count = 0;
# /gu:<name>, unless a path character comes first.
$text =~ s{(?<![A-Za-z0-9_.>)\}*/-])/gu:($alt)(?![A-Za-z0-9_-])}{$count++; "/$new{$1}"}ge;
# gu:<name> without a slash.
$text =~ s{(?<![A-Za-z0-9_/-])gu:($alt)(?![A-Za-z0-9_-])}{$keep{"gu:$1"} ? "gu:$1" : do { $count++; "gu:$new{$1}" }}ge;
# skills/<name>.
my $before = $ENV{RS_PLUGIN} ? qr{(?<![A-Za-z0-9_.-])} : qr{(?<=plugins/gu/)};
$text =~ s{${before}skills/($alt)(?![A-Za-z0-9_-])}{$count++; "skills/$new{$1}"}ge;
# The name in the frontmatter of the skill's own SKILL.md.
my $own = $ENV{RS_FRONT};
if (length $own) {
    $count++ if $text =~ s/\A(---\n(?:(?!---\n)[^\n]*\n)*?)name: \Q$own\E\n/$1name: $new{$own}\n/;
}
open my $out, '>', $ENV{RS_COUNT} or die "cannot write the count: $!\n";
print {$out} "$count\n";
close $out;
print $text;
PERL

# front_name PATH -> the old skill name when PATH is a skill's own SKILL.md.
front_name() {
    local folder
    [ "$plugin" = 1 ] || return 0
    case "$1" in "$skills_dir"/*/SKILL.md) ;; *) return 0 ;; esac
    folder="${1#"$skills_dir"/}"; folder="${folder%/SKILL.md}"
    awk -F '\t' -v f="$folder" -v drop="$work/drop" '
        BEGIN { while ((getline d < drop) > 0) dropped[d] = 1 }
        ($1 == f || $2 == f) && !($1 in dropped) { print $1; exit }' "$work/names"
}

files=0 replacements=0
git -C "$top" ls-files -z >"$work/files"
while IFS= read -r -d '' f; do
    path="$top/$f"
    [ -f "$path" ] && [ ! -L "$path" ] || continue
    if matches "$f" "$work/exclude" && ! matches "$f" "$work/include"; then continue; fi
    case "$f" in
        "$skills_dir"/*)
            folder="${f#"$skills_dir"/}"; folder="${folder%%/*}"
            if [ "$plugin" = 1 ] && is_dropped "$folder"; then continue; fi ;;
    esac
    LC_ALL=C grep -I -e 'gu:' -e 'skills/' -e '^name: ' -- "$path" >/dev/null 2>&1 || continue
    keep="$(awk -v f="$f" '$1 == f { print $2 }' "$work/keep")"
    front="$(front_name "$f")"
    tmp_file="$path.rs-tmp.$$"
    if [ "$apply" = 1 ]; then
        cp -p "$path" "$tmp_file"
    else
        tmp_file="$work/preview"
    fi
    RS_NAMES="$work/names" RS_KEEP="$keep" RS_PLUGIN="$([ "$plugin" = 1 ] && echo 1 || echo '')" \
        RS_FRONT="$front" RS_COUNT="$work/count" perl "$work/rewrite.pl" <"$path" >"$tmp_file" \
        || die "rewriting $f failed"
    n="$(cat "$work/count")"
    if [ "$n" -gt 0 ]; then
        files=$((files + 1)); replacements=$((replacements + n))
        echo "rewrite $f ($n)"
        if [ "$apply" = 1 ]; then mv "$tmp_file" "$path"; fi
    fi
    rm -f "$tmp_file"; tmp_file=""
done <"$work/files"

if [ "$apply" = 1 ]; then
    rm -f "$marker"
    mode="applied"
else
    mode="dry run; pass --apply"
fi
echo "summary: $moved moved, $removed deleted, $files files rewritten, $replacements replacements ($mode)"
