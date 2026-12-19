#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-gu-docs.sh
# DESCRIPTION: The documentation says what is true of the plugin. A skill that is
#   renamed or added must show up in the docs, and a doc must not name a skill
#   that is gone. Checks:
#     - every /gu:<name> in a markdown file or a SKILL.md is a skill that exists
#     - no doc uses the old /gu-<name> spelling (CHANGELOG.md, docs/imported-from-env.md
#       and docs/migrating-from-env.md record it on purpose, so they are skipped)
#     - every skill is listed in plugins/gu/libexec/README.md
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
for name in $(for f in $docs; do grep -hoE '/gu:[a-z][a-z-]*' "$f"; done | sort -u | sed 's#^/gu:##'); do
    # not "printf | grep -q": under pipefail that fails at random
    [ -d "$PLUGIN/skills/$name" ] || bad="$bad /gu:$name"
done
check "every /gu:<name> in the docs is a skill" "$([ -z "$bad" ]; echo $?)" "$bad"

# A slash after >, ) or } is inside a path such as <gitdir>/gu-lock, not a command.
old_spelling_hits() { # FILE... -> file:line:text for each line that uses /gu-<name>
  local f
  for f in "$@"; do
    grep -nE '(^|[^A-Za-z0-9/:.>)}-])/gu-[a-z]' "$f" | sed "s#^#$f:#"
  done
}
# shellcheck disable=SC2086  # $docs is a list of file names, split on purpose
hits=$(old_spelling_hits $docs | head -3 | tr '\n' ' ')
check "no doc uses the old /gu-<name> spelling" "$([ -z "$hits" ]; echo $?)" "$hits"

# The guard must still catch the old spelling.
guard_tmp=$(mktemp "${TMPDIR:-/tmp}/gu-docs-guard.XXXXXX") || exit 1
trap 'rm -f "$guard_tmp"' EXIT
printf 'Run /gu:start now.\nUse /gu-status here.\n' > "$guard_tmp"
got=$(old_spelling_hits "$guard_tmp")
# No case inside $( ): bash 3.2 cannot parse it.
rc=1; [ "${got#*"gu-status here"}" = "$got" ] || rc=0
check "the guard rejects /gu-status" "$rc" "$got"
rc=0; [ "${got#*"start now"}" = "$got" ] || rc=1
check "the guard passes /gu:start" "$rc" "$got"

# The session skills were a plugin of their own (gu-wtf) for one day, never released. Their
# commands are /gu:<name> now, so the old namespace must not come back in any tracked file.
# The pattern is built from two pieces so this file does not match itself.
old_ns="gu-wt""f"
old_namespace_hits() { # FILE... -> file:line:text for each use of the old plugin namespace
  grep -nE "(/${old_ns}:|${old_ns}:(start|plan|ask|spawn|close|statusline)([^A-Za-z-]|$))" "$@" 2>/dev/null
}
printf 'Run /%s:start now.\nRun %s:close now.\nRun /gu:start now.\n' "$old_ns" "$old_ns" > "$guard_tmp"
got=$(old_namespace_hits "$guard_tmp" | tr '\n' ' ')
rc=1; [ "${got#*"/${old_ns}:start"}" = "$got" ] || rc=0
check "the namespace guard rejects the old /<plugin>:start command" "$rc" "$got"
rc=1; [ "${got#*"${old_ns}:close"}" = "$got" ] || rc=0
check "the namespace guard rejects the old skill id" "$rc" "$got"
rc=0; [ "${got#*"/gu:start"}" = "$got" ] || rc=1
check "the namespace guard passes /gu:start" "$rc" "$got"
# shellcheck disable=SC2046  # tracked file names have no spaces
hits=$(old_namespace_hits $(git ls-files | grep -v '^CHANGELOG.md$') | head -3 | tr '\n' ' ')
check "no tracked file uses the old /<plugin>:<skill> namespace" "$([ -z "$hits" ]; echo $?)" "$hits"

bad=""
for s in $skills; do
    grep -qF "/gu:$s" "$PLUGIN/libexec/README.md" || bad="$bad $s"
done
check "every skill is listed in plugins/gu/libexec/README.md" "$([ -z "$bad" ]; echo $?)" "$bad"

# create_release.sh writes each release's section under the first line, so that
# line must be the title, and the one-off migration text lives elsewhere.
check "CHANGELOG.md starts with its title" "$([ "$(head -1 CHANGELOG.md)" = '# Changelog' ]; echo $?)"
check "the migration page exists and names the rename" "$(grep -qF '/gu:<name>' docs/migrating-from-env.md; echo $?)"

mp=$(sed -n 's/.*"name": *"\([^"]*\)".*/\1/p' .claude-plugin/marketplace.json | head -1)
pn=$(sed -n 's/.*"name": *"\([^"]*\)".*/\1/p' "$PLUGIN/.claude-plugin/plugin.json" | head -1)
check "README.md installs $pn@$mp" "$(grep -qF "/plugin install $pn@$mp" README.md; echo $?)" "marketplace=$mp plugin=$pn"
check "README.md adds this repository as the marketplace" "$(grep -qF '/plugin marketplace add amit-varde/good-utils' README.md; echo $?)"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
