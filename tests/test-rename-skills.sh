#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-rename-skills.sh
# DESCRIPTION: scripts/rename-skills.sh against throwaway repositories: the dry
#   run changes nothing, --apply moves the folders and rewrites every spelling,
#   paths and the lock folder name are left alone, history is not rewritten, a
#   second run does nothing, a killed run resumes, and the refusals refuse.
# USAGE:       tests/test-rename-skills.sh
# EXIT:        0 every check passed, 1 a check failed
# STATE:       writes only under a temporary folder, removed on exit
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="$REPO/scripts/rename-skills.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/test-rename-skills.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT

pass=0; fail=0
check() { # NAME EXIT_CODE [DETAIL]
    if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "  ok   $1"
    else fail=$((fail + 1)); echo "  FAIL $1 ${3:+($3)}"; fi
}
has() { grep -F -- "$2" "$1" >/dev/null 2>&1; echo $?; }
hasnt() { if grep -F -- "$2" "$1" >/dev/null 2>&1; then echo 1; else echo 0; fi; }

g() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }  # env-scan:ignore (a made-up address)
skill() { # DIR NAME
    mkdir -p "$1/plugins/gu/skills/$2"
    printf -- '---\nname: %s\ndescription: Use for /gu:%s.\n---\nbody\n' "$2" "$2" >"$1/plugins/gu/skills/$2/SKILL.md"
}
# make_plugin DIR: a small plugin repository with every kind of mention.
make_plugin() {
    local d="$1" s
    mkdir -p "$d" && g -C "$d" init -q
    for s in push push-all lock start plan; do skill "$d" "$s"; done
    mkdir -p "$d/plugins/gu/libexec/cmd" "$d/docs"
    cat >"$d/README.md" <<'EOF'
Run /gu:push or `/gu:push-all`, then /gu:start or /gu:plan.
The id is gu:push. See plugins/gu/skills/push/SKILL.md and skills/lock/SKILL.md.
The folder is <gitdir>/gu:lock and */gu:lock/hooks; the command is `/gu:lock`.
Placeholders stay: /gu:<name>, gu:pushed, /gu:push-everything.
EOF
    # shellcheck disable=SC2016  # literal text for the fixture
    printf 'dir() { echo "$c/gu:lock"; }  # a gu:lock lock\n' >"$d/plugins/gu/libexec/cmd/lock.sh"
    printf '# Changelog\n- /gu:push was added\n' >"$d/CHANGELOG.md"
    printf '/gu:push is now here\n' >"$d/docs/migrating-from-env.md"
    printf '\x00\x01/gu:push\n' >"$d/blob.bin"
    g -C "$d" add -A && g -C "$d" commit -qm init
}

echo "dry run"
P="$T/plugin"; make_plugin "$P"
out="$(bash "$TOOL" --repo "$P" 2>&1)"; rc=$?
check "exits 0" "$rc" "$out"
printf '%s\n' "$out" >"$T/out"
check "lists a move"              "$(has "$T/out" 'move    plugins/gu/skills/push -> plugins/gu/skills/gu-git-push')"
check "lists the dropped alias"   "$(has "$T/out" 'delete  plugins/gu/skills/plan')"
check "says it is a dry run"      "$(has "$T/out" 'dry run; pass --apply')"
check "changes nothing"           "$([ -z "$(git -C "$P" status --porcelain)" ]; echo $?)"

echo "apply"
out="$(bash "$TOOL" --repo "$P" --apply 2>&1)"; rc=$?
check "exits 0" "$rc" "$out"
S="$P/plugins/gu/skills"
check "folders are moved"         "$([ -d "$S/gu-git-push" ] && [ -d "$S/gu-git-push-all" ] && [ -d "$S/gu-git-lock" ] && [ ! -e "$S/push" ]; echo $?)"
check "start becomes the plan skill" "$([ -d "$S/gu-wtf-plan" ] && [ ! -e "$S/start" ] && [ ! -e "$S/plan" ]; echo $?)"
check "frontmatter name follows"  "$(has "$S/gu-git-push/SKILL.md" 'name: gu-git-push')"
check "the plan skill's name"     "$(has "$S/gu-wtf-plan/SKILL.md" 'name: gu-wtf-plan')"
check "typed form"                "$(has "$P/README.md" "Run /gu-git-push or \`/gu-git-push-all\`, then /gu-wtf-plan or /gu-wtf-plan.")"
check "skill id"                  "$(has "$P/README.md" 'The id is gu:gu-git-push.')"
check "paths"                     "$(has "$P/README.md" 'plugins/gu/skills/gu-git-push/SKILL.md and skills/gu-git-lock/SKILL.md')"
check "a lock folder path stays"  "$(has "$P/README.md" '<gitdir>/gu:lock and */gu:lock/hooks')"
check "the lock command changes"  "$(has "$P/README.md" "the command is \`/gu-git-lock\`")"
check "other words stay"          "$(has "$P/README.md" '/gu:<name>, gu:pushed, /gu:push-everything')"
# shellcheck disable=SC2016  # literal text of the fixture
check "keep_bare in lock.sh"      "$(has "$P/plugins/gu/libexec/cmd/lock.sh" 'echo "$c/gu:lock"; }  # a gu:lock lock')"
check "CHANGELOG is history"      "$(has "$P/CHANGELOG.md" '/gu:push was added')"
check "the migration page stays"  "$(has "$P/docs/migrating-from-env.md" '/gu:push is now here')"
check "binary files stay"         "$(git -C "$P" diff --quiet HEAD -- blob.bin; echo $?)"
check "no marker is left"         "$([ ! -e "$(git -C "$P" rev-parse --absolute-git-dir)/gu-rename-skills.state" ]; echo $?)"
check "no temporary file is left" "$([ -z "$(find "$P" -name '*.rs-tmp.*')" ]; echo $?)"

echo "second run"
g -C "$P" add -A && g -C "$P" commit -qm renamed
out="$(bash "$TOOL" --repo "$P" --apply 2>&1)"; rc=$?
printf '%s\n' "$out" >"$T/out"
check "exits 0" "$rc" "$out"
check "does nothing"              "$(has "$T/out" 'summary: 0 moved, 0 deleted, 0 files rewritten, 0 replacements')"
check "leaves the tree clean"     "$([ -z "$(git -C "$P" status --porcelain)" ]; echo $?)"

echo "resume after a killed run"
R="$T/resume"; make_plugin "$R"
printf 'started\n' >"$(git -C "$R" rev-parse --absolute-git-dir)/gu-rename-skills.state"
g -C "$R" mv plugins/gu/skills/push plugins/gu/skills/gu-git-push
out="$(bash "$TOOL" --repo "$R" --apply 2>&1)"; rc=$?
check "finishes a half-done run"  "$rc" "$out"
check "the moved skill is complete" "$(has "$R/plugins/gu/skills/gu-git-push/SKILL.md" 'name: gu-git-push')"
check "the rest is moved"         "$([ -d "$R/plugins/gu/skills/gu-git-lock" ]; echo $?)"

echo "refusals"
D="$T/dirty"; make_plugin "$D"; echo change >>"$D/README.md"
out="$(bash "$TOOL" --repo "$D" --apply 2>&1)"; rc=$?
check "refuses uncommitted changes" "$([ "$rc" = 1 ]; echo $?)" "rc=$rc $out"
check "and changed nothing"       "$([ -d "$D/plugins/gu/skills/push" ]; echo $?)"
E="$T/exists"; make_plugin "$E"; skill "$E" gu-git-push; g -C "$E" add -A && g -C "$E" commit -qm clash
out="$(bash "$TOOL" --repo "$E" --apply 2>&1)"; rc=$?
check "refuses an existing target" "$([ "$rc" = 1 ]; echo $?)" "rc=$rc $out"
check "and moved nothing"         "$([ -d "$E/plugins/gu/skills/push" ] && [ -d "$E/plugins/gu/skills/lock" ]; echo $?)"
out="$(bash "$TOOL" --bogus 2>&1)"; rc=$?
check "bad usage exits 2"         "$([ "$rc" = 2 ]; echo $?)" "rc=$rc $out"

echo "a repository without the plugin"
O="$T/other"; mkdir -p "$O/plans" && g -C "$O" init -q
printf 'Use /gu:merge; see plugins/gu/skills/pr-review/SKILL.md and skills/update here.\n' >"$O/AGENTS.md"
printf 'old plan: /gu:merge\n' >"$O/plans/old.md"
printf 'ask with /gu:surface-for-decisions\n' >"$O/plans/README.md"
g -C "$O" add -A && g -C "$O" commit -qm init
out="$(bash "$TOOL" --repo "$O" --apply 2>&1)"; rc=$?
check "exits 0" "$rc" "$out"
check "rewrites mentions"         "$(has "$O/AGENTS.md" 'Use /gu-gh-merge; see plugins/gu/skills/gu-gh-pr-review/SKILL.md')"
check "leaves its own skills/ paths" "$(has "$O/AGENTS.md" 'and skills/update here')"
check "old plans are history"     "$(has "$O/plans/old.md" '/gu:merge')"
check "plans/README.md is current" "$(has "$O/plans/README.md" '/gu-claude-surface-for-decisions')"
check "and nothing else moved"    "$(hasnt "$T/other/AGENTS.md" '/gu:')"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
