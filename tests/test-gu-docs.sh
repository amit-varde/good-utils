#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-gu-docs.sh
# DESCRIPTION: The documentation says what is true of the plugin. A skill that is
#   renamed or added must show up in the docs, and a doc must not name a skill
#   that is gone. Checks:
#     - every skill folder is named gu-<category>-<function>, category one of
#       git, gh, wtf, claude
#     - every typed /gu-<name> (and full id gu:gu-<name>) in a markdown file or a
#       SKILL.md is a skill that exists; paths and placeholders are not skills
#     - no doc uses the old typed form /gu:<name> (the full id /gu:gu-... stays
#       valid). CHANGELOG.md, docs/imported-from-env.md and
#       docs/migrating-from-env.md record old names on purpose, so they are skipped
#     - every skill is listed in plugins/gu/libexec/README.md
#     - the old-to-new table of docs/migrating-from-env.md names every skill
#     - CHANGELOG.md is a changelog that create_release.sh can write into (it
#       starts "# Changelog"), and the migration page exists
#     - the install commands in README.md name this marketplace and plugin
# USAGE:       tests/test-gu-docs.sh
# EXIT:        0 every check passed, 1 a check failed
# STATE:       read-only
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN="$REPO/plugins/gu"
cd "$REPO" || exit 1

pass=0; fail=0
check() { # NAME EXIT_CODE [DETAIL]
    if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "  ok   $1"
    else fail=$((fail + 1)); echo "  FAIL $1 ${3:+($3)}"; fi
}

skills=$(ls "$PLUGIN/skills")
docs=$(git ls-files '*.md' | grep -v -e '^CHANGELOG.md$' -e '^docs/imported-from-env.md$' -e '^docs/migrating-from-env.md$')

bad=""
re='^gu-(git|gh|wtf|claude)(-[a-z0-9]+)+$'
for name in $skills; do
    [[ $name =~ $re ]] || bad="$bad $name"
done
check "every skill folder is named gu-<category>-<function>" "$([ -z "$bad" ]; echo $?)" "$bad"

# A person types /gu-<name>. A slash after one of these is inside a path such as
# <gitdir>/gu-lock or .git/gu-release, not a command.
typed='(^|[^A-Za-z0-9_/:.>)}~-])'
old_form_hits() { # FILE... -> file:line:text for each line that types /gu:<name> or /gu:<placeholder>
  local f
  for f in "$@"; do
    # /gu:gu-<name> is the full skill id and stays valid: take it out first
    sed 's#/gu:gu-#/#g' "$f" | grep -nE "$typed/gu:[a-z<{*]" | sed "s#^#$f:#"
  done
}
unknown_skill_hits() { # FILE... -> file:/name for each typed /gu-<name> or gu:gu-<name> that is no skill folder
  local f name
  for f in "$@"; do
    for name in $( { grep -ohE "$typed/gu-[a-z0-9-]*" "$f" | sed 's#.*/##'
                     grep -ohE 'gu:gu-[a-z0-9-]*' "$f" | sed 's#^gu:##'; } | sort -u); do
      # a trailing "-" is the fixed part of a placeholder: /gu-<category>-<function>, /gu-git-*
      case "$name" in *-) continue ;; esac
      [ -d "$PLUGIN/skills/$name" ] || printf '%s:/%s\n' "$f" "$name"
    done
  done
}
# shellcheck disable=SC2086  # $docs is a list of file names, split on purpose
hits=$(old_form_hits $docs | head -3 | tr '\n' ' ')
check "no doc uses the old /gu:<name> spelling" "$([ -z "$hits" ]; echo $?)" "$hits"
# shellcheck disable=SC2086
hits=$(unknown_skill_hits $docs | head -5 | tr '\n' ' ')
check "every typed /gu-<name> in the docs is a skill" "$([ -z "$hits" ]; echo $?)" "$hits"

# The guards must still catch what they are for, and nothing else.
guard_tmp=$(mktemp "${TMPDIR:-/tmp}/gu-docs-guard.XXXXXX") || exit 1
trap 'rm -f "$guard_tmp"' EXIT
printf '%s\n' 'Use /gu:status here.' 'Run `/gu:<name>`.' \
    'Run /gu-wtf-plan, or by its full id /gu:gu-git-push.' \
    'State sits in <gitdir>/gu-lock and .git/gu-release; a folder .git/gu:lock is broken.' \
    'Named /gu-<category>-<function>, for example /gu-git-*.' > "$guard_tmp"
got=$(old_form_hits "$guard_tmp" | cut -d: -f2 | tr '\n' ' ')
check "the guard rejects /gu:status and /gu:<name>, and nothing else" "$([ "$got" = "1 2 " ]; echo $?)" "lines: $got"
got=$(unknown_skill_hits "$guard_tmp")
check "the guard passes skills, paths and placeholders" "$([ -z "$got" ]; echo $?)" "$got"
printf '%s\n' 'The gone `/gu-status` skill.' 'And gu:gu-git-nothing.' > "$guard_tmp"
got=$(unknown_skill_hits "$guard_tmp" | sed 's#.*:/##' | tr '\n' ' ')
check "the guard rejects /gu-<name> and gu:gu-<name> that are no skill" "$([ "$got" = "gu-git-nothing gu-status " ]; echo $?)" "$got"

# The session skills were a plugin of their own (gu-wtf) for one day, never released. Their
# commands are /gu-<category>-<function> now, so the old namespace must not come back in any
# tracked file.
# The pattern is built from two pieces so this file does not match itself.
old_ns="gu-wt""f"
old_namespace_hits() { # FILE... -> file:line:text for each use of the old plugin namespace
  grep -nE "(/${old_ns}:|${old_ns}:(start|plan|ask|spawn|close|statusline)([^A-Za-z-]|$))" "$@" 2>/dev/null
}
printf 'Run /%s:start now.\nRun %s:close now.\nRun /gu-wtf-plan now.\n' "$old_ns" "$old_ns" > "$guard_tmp"
got=$(old_namespace_hits "$guard_tmp" | tr '\n' ' ')
rc=1; [ "${got#*"/${old_ns}:start"}" = "$got" ] || rc=0
check "the namespace guard rejects the old /<plugin>:start command" "$rc" "$got"
rc=1; [ "${got#*"${old_ns}:close"}" = "$got" ] || rc=0
check "the namespace guard rejects the old skill id" "$rc" "$got"
rc=0; [ "${got#*"/gu-wtf-plan"}" = "$got" ] || rc=1
check "the namespace guard passes /gu-wtf-plan" "$rc" "$got"
# shellcheck disable=SC2046  # tracked file names have no spaces
hits=$(old_namespace_hits $(git ls-files | grep -v '^CHANGELOG.md$') | head -3 | tr '\n' ' ')
check "no tracked file uses the old /<plugin>:<skill> namespace" "$([ -z "$hits" ]; echo $?)" "$hits"

bad=""
for s in $skills; do
    grep -qE "$typed/$s([^a-z0-9-]|\$)" "$PLUGIN/libexec/README.md" || bad="$bad $s"
done
check "every skill is listed in plugins/gu/libexec/README.md" "$([ -z "$bad" ]; echo $?)" "$bad"

# create_release.sh writes each release's section under the first line, so that
# line must be the title, and the one-off migration text lives elsewhere.
check "CHANGELOG.md starts with its title" "$([ "$(head -1 CHANGELOG.md)" = '# Changelog' ]; echo $?)"
check "the migration page exists and names the rename" "$(grep -qF '/gu:<name>' docs/migrating-from-env.md; echo $?)"

# Table rows only: the old-to-new table. Not "grep -q" on a pipe (pipefail).
rows=$(grep '^|' docs/migrating-from-env.md)
bad=""
for s in $skills; do
    printf '%s\n' "$rows" | grep -E "(^|[^a-z0-9-])$s([^a-z0-9-]|\$)" >/dev/null || bad="$bad $s"
done
check "the migration table names every skill" "$([ -z "$bad" ]; echo $?)" "$bad"
# /gu-wtf-plan takes over two old skills: its row (or rows) names both, start and plan.
old_names=$(printf '%s\n' "$rows" | grep -F 'gu-wtf-plan' | sed 's/gu-wtf-plan//g')
rc=0
for s in start plan; do printf '%s\n' "$old_names" | grep -w "$s" >/dev/null || rc=1; done
check "the migration table maps old start and plan to /gu-wtf-plan" "$rc" "$old_names"

mp=$(sed -n 's/.*"name": *"\([^"]*\)".*/\1/p' .claude-plugin/marketplace.json | head -1)
pn=$(sed -n 's/.*"name": *"\([^"]*\)".*/\1/p' "$PLUGIN/.claude-plugin/plugin.json" | head -1)
check "README.md installs $pn@$mp" "$(grep -qF "/plugin install $pn@$mp" README.md; echo $?)" "marketplace=$mp plugin=$pn"
check "README.md adds this repository as the marketplace" "$(grep -qF '/plugin marketplace add amit-varde/good-utils' README.md; echo $?)"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
