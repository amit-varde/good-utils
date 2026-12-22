#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-gu-wtf.sh
# DESCRIPTION: The session skills of the gu plugin (plugins/gu): the naming rule, the hooks,
#   the state script, the manifests, the skills and spawn. One section per part,
#   each added with the part it covers. No network: every repository it makes is
#   a throwaway under one temp directory.
# USAGE:       tests/test-gu-wtf.sh
# EXIT:        0 every check passed, 1 at least one failed
# STATE:       creates one temp directory and removes it on exit
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN="$REPO/plugins/gu"
NAMING="$PLUGIN/scripts/naming.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/gu-wtf-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0

pass=0; fail=0
# ck NAME DETAIL CMD...: the check passes when CMD succeeds. DETAIL is shown on failure.
ck() {
  local name="$1" detail="$2"; shift 2
  if "$@"; then pass=$((pass + 1)); echo "  ok   $name"
  else fail=$((fail + 1)); echo "  FAIL $name ${detail:+($detail)}"; fi
}
eq()  { [ "$1" = "$2" ]; }
has() { [ "${1#*"$2"}" != "$1" ]; }
# A name without a trailing "-" and of the given length.
len_is() { [ "${#1}" = "$2" ]; }
no_trailing_dash() { [ "${1%-}" = "$1" ]; }

# Every naming case runs under the shell macOS ships (bash 3.2) when it is there,
# and under the bash on PATH, so a bash 4 feature cannot slip in.
BASHES="bash"; [ -x /bin/bash ] && BASHES="/bin/bash bash"

echo "naming: slug"
slug_case() { # TITLE EXPECTED_SLUG
  local sh out rc
  for sh in $BASHES; do
    out=$("$sh" "$NAMING" slug "$1" 2>/dev/null); rc=$?
    ck "slug $(printf '%q' "$1") is $2 ($sh)" "got '$out'" eq "$rc:$out" "0:$2"
  done
}
slug_none() { # TITLE: nothing is left, exit 1, nothing on stdout
  local out rc
  out=$(bash "$NAMING" slug "$1" 2>/dev/null); rc=$?
  ck "slug $(printf '%q' "$1") leaves nothing, exit 1" "rc=$rc out='$out'" eq "$rc:$out" "1:"
}
slug_case "Hello World" "hello-world"
slug_case "  --Foo__Bar!! " "foo-bar"
slug_case "Fix #12: add spaces" "fix-12-add-spaces"
slug_case "A--B" "a-b"
slug_case "x_y.z" "x-y-z"
slug_case "already-valid-1" "already-valid-1"
slug_case $'two\nlines' "two-lines"
slug_case "Caf$(printf '\303\251')" "caf"
long51=$(printf 'a%.0s' $(seq 1 51))
long50=$(printf 'a%.0s' $(seq 1 50))
slug_case "$long51" "$long50"
# Ten-character words: the 50th character is a "-", which the cut must not leave behind.
out=$(bash "$NAMING" slug "abcdefghi abcdefghi abcdefghi abcdefghi abcdefghi abcdefghi")
ck "a cut that lands on - keeps 49 characters" "'$out'" len_is "$out" 49
ck "a cut that lands on - leaves no trailing -" "'$out'" no_trailing_dash "$out"
slug_none ""
slug_none "!!!"
slug_none "---"
slug_none "$(printf '\303\251')"

echo "naming: check"
valid_name() {
  local out rc
  out=$(bash "$NAMING" check "$1" 2>&1); rc=$?
  ck "check accepts $(printf '%q' "$1")" "rc=$rc $out" eq "$rc:$out" "0:"
}
bad_name() { # NAME WORD_IN_REASON
  local out rc
  out=$(bash "$NAMING" check "$1" 2>&1 >/dev/null); rc=$?
  ck "check rejects $(printf '%q' "$1"), exit 1" "rc=$rc" eq "$rc" 1
  ck "  and says why ($2)" "$out" has "$out" "$2"
  ck "  and suggests a slug" "$out" has "$out" "suggested:"
}
valid_name a
valid_name a-b
valid_name abc-123
valid_name "$long50"
bad_name "A" "uppercase"
bad_name "-a" "starts with -"
bad_name "a-" "ends with -"
bad_name "a--b" "two - in a row"
bad_name "a_b" "characters other than"
bad_name "a b" "characters other than"
bad_name $'a\nb' "characters other than"
bad_name "$(printf '\303\251')" "characters other than"
bad_name "$long51" "limit is 50"
bad_name "" "empty"
out=$(bash "$NAMING" check "Foo Bar" 2>&1 >/dev/null)
ck "check suggests the slug of the name" "$out" has "$out" "suggested: foo-bar"
out=$(bash "$NAMING" check "!!!" 2>&1 >/dev/null)
ck "check says so when no slug is possible" "$out" has "$out" "suggested: (none"
out=$(bash "$NAMING" check "Foo Bar" 2>/dev/null)
ck "check writes nothing to stdout" "$out" eq "$out" ""

echo "naming: the command line and sourcing"
bash "$NAMING" >/dev/null 2>&1;           ck "no arguments is a usage error (2)" "" eq "$?" 2
bash "$NAMING" nope >/dev/null 2>&1;      ck "an unknown command is a usage error (2)" "" eq "$?" 2
bash "$NAMING" slug >/dev/null 2>&1;      ck "slug without a title is a usage error (2)" "" eq "$?" 2
bash "$NAMING" check a b >/dev/null 2>&1; ck "check with two names is a usage error (2)" "" eq "$?" 2
out=$(bash "$NAMING" --help 2>&1);        rc=$?
ck "--help exits 0" "rc=$rc" eq "$rc" 0
ck "--help prints usage" "$out" has "$out" "usage:"
ln -s "$NAMING" "$T/naming-link"
out=$(bash "$T/naming-link" slug "Via Link" 2>&1)
ck "it runs through a symlink" "$out" eq "$out" "via-link"
out=$(bash "$T/naming-link" 2>&1)
ck "usage names the name it was called by" "$out" has "$out" "naming-link"
out=$(bash -c '. "$1"; wtf_slug "A B"; wtf_check_name "a-b" && echo valid' _ "$NAMING" 2>&1)
ck "sourcing defines wtf_slug" "$out" has "$out" "a-b"
ck "sourcing defines wtf_check_name" "$out" has "$out" "valid"
out=$(bash -c 'set -euo pipefail; before=$-; . "$1"; [ "$before" = "$-" ] && echo same' _ "$NAMING" 2>&1)
ck "sourcing changes no shell option" "$out" eq "$out" "same"

echo "manifests"
PJ="$PLUGIN/.claude-plugin/plugin.json"
MJ="$REPO/.claude-plugin/marketplace.json"
json_value() { sed -n "s/.*\"$2\": *\"\([^\"]*\)\".*/\1/p" "$1" | head -1; }
ck "plugin.json is named gu" "$(json_value "$PJ" name)" eq "$(json_value "$PJ" name)" "gu"
for field in version description license; do
  ck "plugin.json has a $field" "" test -n "$(json_value "$PJ" "$field")"
done
ck "plugin.json says the session skills are in the plugin" "" has "$(json_value "$PJ" description)" "session skills"
mj_flat=$(tr -d '\n ' < "$MJ")
ck "the marketplace lists gu from ./plugins/gu" "" has "$mj_flat" '"name":"gu","source":"./plugins/gu"'
ck "the marketplace lists exactly one plugin" "$(grep -c '"source"' "$MJ")" eq "$(grep -c '"source"' "$MJ")" 1
ck "plugins/ holds only the gu plugin" "$(ls "$REPO/plugins" | tr '\n' ' ')" eq "$(ls "$REPO/plugins" | tr '\n' ' ')" "gu "
ck "release.yaml lists no extra version file (one plugin, one version)" "" sh -c '! grep -Eq "^[[:space:]]*version_json_extra:" "$1"' _ "$REPO/release.yaml"
if command -v claude >/dev/null 2>&1; then
  # --strict would also fail on the one warning bin/ always raises (claude.ai refuses a
  # plugin with files in bin/; Claude Code loads it, and the gu plugin has the same bin/).
  # So: validate without --strict, and allow exactly that one warning and no other.
  out=$(cd "$REPO" && claude plugin validate plugins/gu 2>&1); rc=$?
  ck "claude plugin validate passes for plugins/gu" "$(printf '%s' "$out" | tail -3)" eq "$rc" 0
  want=0; case $out in *"refuses a plugin with files in its bin/"*) want=1 ;; esac
  got=$(printf '%s\n' "$out" | sed -n 's/.*Found \([0-9][0-9]*\) warning.*/\1/p' | head -1)
  ck "the only validation warning is the bin/ one" "warnings: ${got:-0}, bin warning: $want" eq "${got:-0}" "$want"
  out=$(cd "$REPO" && claude plugin validate --strict . 2>&1); rc=$?
  ck "claude plugin validate --strict passes for the marketplace" "$(printf '%s' "$out" | tail -3)" eq "$rc" 0
elif [ -n "${CI:-}" ]; then
  ck "the claude CLI is installed (CI is set)" "claude is not on PATH" false
else
  echo "  skip claude plugin validate: the claude CLI is not on PATH"
fi

echo "spawn and wt-new"
SPAWN="$PLUGIN/scripts/spawn"

# run_sh SHELL ARGV...: run a script with a shell, print "rc:stdout" ; stderr goes to $T/err
sp() { # SHELL SCRIPT ARGS...: "rc:stdout"
  local sh="$1" script="$2" out rc; shift 2
  out=$("$sh" "$script" "$@" 2>"$T/err"); rc=$?
  printf '%s:%s' "$rc" "$out"
}

not_has() { [ "${1#*"$2"}" = "$1" ]; }
not_starts_with() { [ "${1#"$2"}" = "$1" ]; }
ck "scripts/spawn exists and is executable" "" test -x "$SPAWN"
ck "scripts/spawn is a regular file, not a link" "" test -f "$SPAWN" -a ! -L "$SPAWN"
ck "scripts/spawn starts with a bash shebang" "" eq "$(head -1 "$SPAWN")" "#!/usr/bin/env bash"

# --- dry run, under both shells ---
for sh in $BASHES; do
  r=$(sp "$sh" "$SPAWN" -n "Hello World")
  ck "-n prints the command ($sh)" "$r" eq "$r" "0:claude --worktree hello-world --name hello-world"
  r=$(sp "$sh" "$SPAWN" --dry-run "Hello World")
  ck "--dry-run prints the same command ($sh)" "$r" eq "$r" "0:claude --worktree hello-world --name hello-world"
  r=$(sp "$sh" "$SPAWN" Fix the login page -n)
  ck "a multi-word title is joined and slugged, -n after the title ($sh)" "$r" eq "$r" "0:claude --worktree fix-the-login-page --name fix-the-login-page"
  r=$(sp "$sh" "$SPAWN" -n "  Fix   #12: x " "and  y")
  ck "words are joined with single spaces then slugged ($sh)" "$r" eq "$r" "0:claude --worktree fix-12-x-and-y --name fix-12-x-and-y"
  r=$(sp "$sh" "$SPAWN" -n already-valid-1)
  ck "a title that is already a valid name is unchanged ($sh)" "$r" eq "$r" "0:claude --worktree already-valid-1 --name already-valid-1"
  r=$(sp "$sh" "$SPAWN" -n "a" -- --model opus --permission-mode plan)
  ck "options after -- pass through ($sh)" "$r" eq "$r" "0:claude --worktree a --name a --model opus --permission-mode plan"
  r=$(sp "$sh" "$SPAWN" -n "a" -- --append-system-prompt "two words" -n)
  ck "an option with a space is quoted, and -n after -- is not ours ($sh)" "$r" eq "$r" "0:claude --worktree a --name a --append-system-prompt two\\ words -n"
  r=$(sp "$sh" "$SPAWN" -n -- )
  ck "no title with -- is a usage error (2) ($sh)" "$r" eq "${r%%:*}" "2"
done
long60=$(printf 'abcdefghi %.0s' 1 2 3 4 5 6)
r=$(sp bash "$SPAWN" -n "$long60")
ck "a 60-character title is cut by naming (<= 50 characters, no trailing -)" "$r" eq "$r" "0:claude --worktree abcdefghi-abcdefghi-abcdefghi-abcdefghi-abcdefghi --name abcdefghi-abcdefghi-abcdefghi-abcdefghi-abcdefghi"
out=$(bash "$SPAWN" -n "x" -- "it's" 2>&1)
ck "an option with a quote is quoted so a shell reads it back" "$out" eq "$out" "claude --worktree x --name x it\\'s"
out=$(bash "$SPAWN" -n "x" -- "")
ck "an empty option is shown as ''" "$out" eq "$out" "claude --worktree x --name x ''"
out=$(bash "$SPAWN" -n "x")
ck "a dry run prints exactly one line" "$out" eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 1

# --- usage and help ---
out=$(bash "$SPAWN" --help 2>&1); rc=$?
ck "--help exits 0" "rc=$rc" eq "$rc" 0
ck "--help says usage: spawn" "$out" has "$out" "usage: spawn "
ck "--help names the options" "$out" has "$out" "--dry-run"
out=$(bash "$SPAWN" -h 2>/dev/null); rc=$?
ck "-h is --help: exit 0, usage on stdout" "rc=$rc" eq "$rc:${out%%:*}" "0:usage"
out=$(bash "$PLUGIN/scripts/wt-new" --help 2>&1)
ck "scripts/wt-new --help says wt-new" "$out" has "$out" "usage: wt-new "
ck "scripts/wt-new --help does not say spawn" "$out" not_has "$out" spawn
out=$(bash "$PLUGIN/bin/wt-new" --help 2>&1)
ck "bin/wt-new --help says wt-new" "$out" has "$out" "usage: wt-new "
out=$(bash "$PLUGIN/bin/spawn" --help 2>&1)
ck "bin/spawn --help says spawn" "$out" has "$out" "usage: spawn "

r=$(sp bash "$SPAWN"); err=$(cat "$T/err")
ck "no arguments is a usage error (2)" "$r" eq "$r" "2:"
ck "  and the usage is on stderr" "$err" has "$err" "usage: spawn"
r=$(sp bash "$SPAWN" -n); ck "only -n, no title: usage error (2)" "$r" eq "$r" "2:"
r=$(sp bash "$SPAWN" '---'); ck "a title word starting with - is an unknown option (2)" "$r" eq "$r" "2:"
r=$(sp bash "$SPAWN" -- --model x); ck "only -- and options, no title: usage error (2)" "$r" eq "$r" "2:"
r=$(sp bash "$SPAWN" --bogus "x"); err=$(cat "$T/err")
ck "an unknown option before -- is a usage error (2)" "$r" eq "$r" "2:"
ck "  and the message names it" "$err" has "$err" "unknown option: --bogus"
r=$(sp bash "$SPAWN" "x" -z -- --bogus); ck "an unknown short option before -- is a usage error (2)" "$r" eq "$r" "2:"
r=$(sp bash "$SPAWN" -n "x" -- --bogus); ck "an unknown option after -- is the claude options, not an error" "$r" eq "$r" "0:claude --worktree x --name x --bogus"

# --- a title with nothing usable ---
for t in '!!!' '' '___'; do
  r=$(sp bash "$SPAWN" -n "$t"); err=$(cat "$T/err")
  ck "title '$t' slugs to nothing: exit 1, nothing on stdout" "$r" eq "$r" "1:"
  ck "  and naming's message is shown" "$err" has "$err" "nothing is left of the title"
done
r=$(PATH="$T/nonexistent:/usr/bin:/bin" sp bash "$SPAWN" '!!!'); ck "an empty slug is exit 1 also on a real run" "$r" eq "$r" "1:"

# --- the symlinks ---
for l in scripts/wt-new bin/spawn bin/wt-new; do
  ck "$l is a symlink" "" test -L "$PLUGIN/$l"
  target=$(readlink "$PLUGIN/$l")
  ck "$l target is relative ($target)" "" not_starts_with "$target" /
  real=$(cd "$(dirname "$PLUGIN/$l")" && cd "$(dirname "$target")" && pwd -P)/$(basename "$target")
  ck "$l resolves to scripts/spawn" "$real" eq "$real" "$(cd "$PLUGIN" && pwd -P)/scripts/spawn"
  ck "$l resolves inside plugins/gu" "$real" has "$real" "/plugins/gu/"
  ck "$l points at an executable file" "" test -x "$PLUGIN/$l" -a -f "$PLUGIN/$l"
done
ck "scripts/wt-new links to spawn (same directory)" "" eq "$(readlink "$PLUGIN/scripts/wt-new")" spawn
ck "bin/spawn links to ../scripts/spawn" "" eq "$(readlink "$PLUGIN/bin/spawn")" ../scripts/spawn
ck "bin/wt-new links to ../scripts/spawn" "" eq "$(readlink "$PLUGIN/bin/wt-new")" ../scripts/spawn

# --- following a chain: relative links, an extra link in $T, another cwd, bash 3.2 ---
for sh in $BASHES; do
  r=$(sp "$sh" "$PLUGIN/bin/wt-new" -n "Via Bin")
  ck "bin/wt-new (-> ../scripts/spawn) finds naming.sh ($sh)" "$r" eq "$r" "0:claude --worktree via-bin --name via-bin"
  r=$(sp "$sh" "$PLUGIN/scripts/wt-new" -n "Via Scripts")
  ck "scripts/wt-new (-> spawn) finds naming.sh ($sh)" "$r" eq "$r" "0:claude --worktree via-scripts --name via-scripts"
done
ln -s "$PLUGIN/bin/wt-new" "$T/extra-link"
r=$(sp bash "$T/extra-link" -n "Extra Hop")
ck "a three-link chain (absolute link in \$T -> bin/wt-new -> scripts/spawn) works" "$r" eq "$r" "0:claude --worktree extra-hop --name extra-hop"
out=$(bash "$T/extra-link" --help 2>&1)
ck "  and the usage names the outermost link" "$out" has "$out" "usage: extra-link "
mkdir -p "$T/lk/sub"
ln -s ../../../../../../../../../../../.."$PLUGIN"/scripts/spawn "$T/lk/sub/rel-chain" 2>/dev/null
r=$(sp bash "$T/lk/sub/rel-chain" -n "Rel Chain")
ck "a relative link with ../ out of another directory works" "$r" eq "$r" "0:claude --worktree rel-chain --name rel-chain"
ln -s sub/rel-chain "$T/lk/hop2"
r=$(sp bash "$T/lk/hop2" -n "Hop Two")
ck "a relative link to a link in a subdirectory works" "$r" eq "$r" "0:claude --worktree hop-two --name hop-two"
r=$(cd "$T/lk/sub" && sp bash ./rel-chain -n "Other Cwd")
ck "called by a relative path from a different cwd" "$r" eq "$r" "0:claude --worktree other-cwd --name other-cwd"
r=$(cd "$PLUGIN/bin" && sp bash wt-new -n "Bare Name")
ck "called by bare name from inside bin/" "$r" eq "$r" "0:claude --worktree bare-name --name bare-name"
r=$(cd / && sp bash "$PLUGIN/bin/spawn" -n "Root Cwd")
ck "called from /" "$r" eq "$r" "0:claude --worktree root-cwd --name root-cwd"
r=$(cd "$T" && PATH="$PLUGIN/bin:$PATH" bash -c 'wt-new -n "On Path"' 2>&1)
ck "found on PATH through bin/ (the plugin way)" "$r" eq "$r" "claude --worktree on-path --name on-path"
ln -s loop-b "$T/loop-a"; ln -s loop-a "$T/loop-b"
# The kernel will not exec a looping link, so feed the script text to bash with $0 set to the loop.
r=$(bash -c "$(cat "$SPAWN")" "$T/loop-a" -n "x" 2>"$T/err"; echo "rc=$?"); err=$(cat "$T/err")
ck "a link loop does not hang: exit 1" "$r" eq "$r" "rc=1"
ck "  and says so" "$err" has "$err" "too many symbolic links"
mkdir -p "$T/lone"; ln -s "$SPAWN" "$T/lone/spawn-alone"
cp "$SPAWN" "$T/lone/spawn-copy"
r=$(sp bash "$T/lone/spawn-copy" -n "x"); err=$(cat "$T/err")
ck "a copy with no naming.sh beside it fails (exit 1) with a message" "$r" eq "$r" "1:"
ck "  naming the missing file" "$err" has "$err" "cannot find naming.sh"

# --- the real call, against a fake claude first on PATH ---
mkdir -p "$T/fakebin" "$T/fakecwd"
cat > "$T/fakebin/claude" <<'FAKE'
#!/bin/sh
{ printf 'argc=%s\n' "$#"; for a in "$@"; do printf 'arg=%s\n' "$a"; done; pwd; } > "$FAKE_CLAUDE_LOG"
exit "${FAKE_CLAUDE_RC:-0}"
FAKE
chmod +x "$T/fakebin/claude"
run_real() { # RC SHELL SCRIPT ARGS...
  local rc="$1" sh="$2" script="$3"; shift 3
  rm -f "$T/claude.log"
  (cd "$T/fakecwd" && PATH="$T/fakebin:$PATH" FAKE_CLAUDE_LOG="$T/claude.log" FAKE_CLAUDE_RC="$rc" "$sh" "$script" "$@" >"$T/real.out" 2>"$T/real.err")
}
for sh in $BASHES; do
  run_real 0 "$sh" "$PLUGIN/bin/spawn" "Add Dark Mode"; rc=$?
  ck "the real call exits 0 when claude does ($sh)" "rc=$rc" eq "$rc" 0
  ck "claude gets exactly --worktree/--name and the slug ($sh)" "$(cat "$T/claude.log")" eq "$(sed -n '1,5p' "$T/claude.log")" "$(printf 'argc=4\narg=--worktree\narg=add-dark-mode\narg=--name\narg=add-dark-mode')"
  ck "the real call prints nothing of its own ($sh)" "$(cat "$T/real.out")" eq "$(cat "$T/real.out")" ""
  run_real 0 "$sh" "$PLUGIN/bin/wt-new" two words -- --model opus --append-system-prompt "has a space" -n; rc=$?
  ck "options pass through to the real call, a spaced one as one argument ($sh)" "$(cat "$T/claude.log")" eq "$(sed -n '1,10p' "$T/claude.log")" "$(printf 'argc=9\narg=--worktree\narg=two-words\narg=--name\narg=two-words\narg=--model\narg=opus\narg=--append-system-prompt\narg=has a space\narg=-n')"
  ck "  and -n after -- did not turn it into a dry run ($sh)" "rc=$rc" test -s "$T/claude.log"
done
run_real 0 bash "$SPAWN" "x"
ck "claude runs in the caller's directory" "$(tail -1 "$T/claude.log")" eq "$(tail -1 "$T/claude.log")" "$(cd "$T/fakecwd" && pwd)"
run_real 7 bash "$PLUGIN/bin/spawn" "x"; rc=$?
ck "the exit status of claude is the exit status of spawn (7)" "rc=$rc" eq "$rc" 7
run_real 130 bash "$PLUGIN/bin/spawn" "x"; rc=$?
ck "  also 130" "rc=$rc" eq "$rc" 130
run_real 0 bash "$SPAWN" -n "x"
ck "-n does not run claude" "" test ! -e "$T/claude.log"
run_real 0 bash "$SPAWN" --help
ck "--help does not run claude" "" test ! -e "$T/claude.log"
run_real 0 bash "$SPAWN" '!!!'
ck "an empty slug does not run claude" "" test ! -e "$T/claude.log"
run_real 0 bash "$SPAWN" --bogus x
ck "a usage error does not run claude" "" test ! -e "$T/claude.log"

# --- claude missing: 127 on a real run, still fine on a dry run ---
mkdir -p "$T/nobin"; ln -s "$(command -v bash)" "$T/nobin/bash"
for tool in tr readlink dirname; do ln -sf "$(command -v $tool)" "$T/nobin/$tool"; done
out=$(PATH="$T/nobin" "$T/nobin/bash" "$SPAWN" "x" 2>&1 >/dev/null); rc=$?
ck "claude not on PATH: exit 127" "rc=$rc $out" eq "$rc" 127
ck "  one line, naming claude" "$out" eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 1
ck "  and it names claude" "$out" has "$out" "claude"
out=$(PATH="$T/nobin" "$T/nobin/bash" "$SPAWN" -n "x" 2>&1); rc=$?
ck "claude not on PATH: a dry run still works (exit 0)" "rc=$rc $out" eq "$rc:$out" "0:claude --worktree x --name x"
out=$(PATH="$T/nobin" "$T/nobin/bash" "$SPAWN" '!!!' 2>&1 >/dev/null); rc=$?
ck "claude not on PATH and an empty slug: exit 1 (the title is checked first)" "rc=$rc" eq "$rc" 1

echo "hook-json"
HJ="$PLUGIN/scripts/hook-json.sh"
HJT="$T/hj"; mkdir -p "$HJT"
HJ_PY=$(bash "$HJ" python 2>/dev/null)

# hj_get_case JSON KEY EXPECTED_RC EXPECTED_STDOUT: the CLI, under each bash.
hj_get_case() {
  local sh out rc
  for sh in $BASHES; do
    out=$(printf '%s' "$1" | "$sh" "$HJ" get "$2" 2>/dev/null); rc=$?
    ck "get $2 of $(printf '%q' "$1") -> $3 ($sh)" "rc=$rc out='$out'" eq "$rc:$out" "$3:$4"
  done
}
hj_get_case '{"s":"hello","n":42}' s 0 "hello"
hj_get_case '{"s":"hello","n":42}' n 0 "42"
hj_get_case '{"f":1.5}' f 0 "1.5"
hj_get_case '{"t":true,"f":false}' t 0 "true"
hj_get_case '{"t":true,"f":false}' f 0 "false"
hj_get_case '{"e":""}' e 0 ""
hj_get_case '{"a":1}' missing 1 ""
hj_get_case '{"a":null}' a 1 ""
hj_get_case '{"o":{"k":"v"}}' o 1 ""
hj_get_case '{"o":{"k":"v"}}' k 1 ""
hj_get_case '{"l":[1,2]}' l 1 ""
hj_get_case '[{"a":"x"}]' a 1 ""
hj_get_case '"a"' a 1 ""
hj_get_case '42' a 1 ""
hj_get_case '{"a":NaN}' a 1 ""
hj_get_case 'not json at all' a 1 ""
hj_get_case '{"a":"x"' a 1 ""
hj_get_case '' a 1 ""
hj_get_case '   ' a 1 ""
hj_get_case '{"hook_event_name":"WorktreeCreate","name":"x","cwd":"/p","session_id":"s"}' name 0 "x"
hj_get_case '{"hook_event_name":"WorktreeCreate","name":"x","cwd":"/p","session_id":"s"}' cwd 0 "/p"

echo "hook-json: awkward values survive"
hj_get_case '{"a":"line1\nline2"}' a 0 $'line1\nline2'
hj_get_case '{"a":"say \"hi\""}' a 0 'say "hi"'
hj_get_case '{"a":"back\\slash"}' a 0 'back\slash'
hj_get_case '{"a":"tab\there"}' a 0 $'tab\there'
hj_get_case '{"a":"caf\u00e9 \u65e5\u672c"}' a 0 $'caf\xc3\xa9 \xe6\x97\xa5\xe6\x9c\xac'
hj_get_case "$(printf '{"a":"caf\303\251"}')" a 0 $'caf\xc3\xa9'
hj_get_case '{"a":"\ud83d\ude00"}' a 0 $'\xf0\x9f\x98\x80'
hj_get_case '{"a":"$(touch pwned)"}' a 0 '$(touch pwned)'
hj_get_case '{"a":"`touch pwned`; touch pwned"}' a 0 '`touch pwned`; touch pwned'
hj_get_case '{"$(touch pwned)":"v"}' '$(touch pwned)' 0 "v"
hj_get_case '{"a b":"v"}' 'a b' 0 "v"
hj_get_case '{"":"empty key"}' '' 0 "empty key"
printf '%s' '{"a":"x\ny"}' | bash "$HJ" get a > "$HJT/raw"
printf 'x\ny\n' > "$HJT/raw.want"
ck "get ends the value with exactly one newline" "$(od -c "$HJT/raw" | head -2)" cmp -s "$HJT/raw" "$HJT/raw.want"
out=$(printf '%s' '{"a":"caf\u00e9"}' | LC_ALL=C bash "$HJ" get a)
ck "get is independent of the locale (LC_ALL=C)" "'$out'" eq "$out" $'caf\xc3\xa9'
long=$(printf 'x%.0s' $(seq 1 200000))
out=$(printf '{"a":"%s"}' "$long" | bash "$HJ" get a)
ck "get takes a 200000-character value" "${#out} characters" eq "${#out}" 200000

# Nothing from the input is evaluated: run inside a clean directory and look for the file.
mkdir -p "$HJT/inject"
(
  cd "$HJT/inject" || exit 1
  for sh in $BASHES; do
    printf '%s' '{"a":"$(touch pwned)","b":"`touch pwned`"}' | "$sh" "$HJ" get a >/dev/null
    printf '%s' '{"a":"$(touch pwned)"}' | "$sh" "$HJ" get '$(touch pwned)' >/dev/null
    "$sh" "$HJ" quote '$(touch pwned)' >/dev/null
    "$sh" "$HJ" context '$(touch pwned)' '`touch pwned`' >/dev/null
    HJ_INPUT='{"a":"$(touch pwned)"}' "$sh" -c '. "$1"; hj_get a; hj_valid' _ "$HJ" >/dev/null
  done
)
ck "shell-looking input creates no file" "$(ls "$HJT/inject")" eq "$(ls "$HJT/inject")" ""

echo "hook-json: valid"
hj_valid_case() { # JSON EXPECTED_RC
  local sh rc
  for sh in $BASHES; do
    printf '%s' "$1" | "$sh" "$HJ" valid 2>/dev/null; rc=$?
    ck "valid $(printf '%q' "$1") -> $2 ($sh)" "rc=$rc" eq "$rc" "$2"
  done
}
hj_valid_case '{}' 0
hj_valid_case '{"a":[1,{"b":null}]}' 0
hj_valid_case '[]' 1
hj_valid_case '"s"' 1
hj_valid_case 'null' 1
hj_valid_case '{"a":' 1
hj_valid_case '' 1
hj_valid_case 'garbage' 1

echo "hook-json: quote and context round-trip through json.loads"
hj_text_case() { # LABEL TEXT
  local sh out
  for sh in $BASHES; do
    out=$("$sh" "$HJ" quote "$2")
    ck "quote $1 round-trips ($sh)" "$out" bash -c 'printf "%s" "$1" | HJ_WANT="$2" HJ_KIND=quote "$4" -I -c "$3"' _ "$out" "$2" \
      'import json,os,sys; sys.exit(0 if json.loads(sys.stdin.buffer.read().decode()) == os.environb[b"HJ_WANT"].decode() else 1)' "$HJ_PY"
    ck "quote $1 is one line ($sh)" "$out" eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 1
    out=$("$sh" "$HJ" context SessionStart "$2")
    ck "context $1 round-trips ($sh)" "$out" bash -c 'printf "%s" "$1" | HJ_WANT="$2" HJ_KIND=context "$4" -I -c "$3"' _ "$out" "$2" \
      'import json,os,sys
doc = json.loads(sys.stdin.buffer.read().decode())
g = doc["hookSpecificOutput"]
sys.exit(0 if list(doc) == ["hookSpecificOutput"] and g["hookEventName"] == "SessionStart" and g["additionalContext"] == os.environb[b"HJ_WANT"].decode() else 1)' "$HJ_PY"
    ck "context $1 is one line ($sh)" "$out" eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 1
  done
}
hj_text_case plain "hello world"
hj_text_case empty ""
hj_text_case quote 'say "hi"'
hj_text_case backslash 'C:\dir\new'
hj_text_case newline $'line1\nline2\n'
hj_text_case tab-and-CR $'a\tb\rc'
hj_text_case control-chars $'a\001b\037c\177d'
hj_text_case unicode $'caf\xc3\xa9 \xe6\x97\xa5\xe6\x9c\xac \xf0\x9f\x98\x80'
hj_text_case shell-looking '$(touch pwned) `id` ${HOME}'
hj_text_case html '</script><b>&amp;'
hj_text_case json-looking '{"a":[1,2],"b":"\u0041"}'
hj_text_case leading-dash '-n -e'
hj_text_case percent '%s %d %q'

out=$(bash "$HJ" quote 'a"b')
ck "quote escapes a quote" "$out" eq "$out" '"a\"b"'
out=$(bash "$HJ" quote $'caf\xc3\xa9')
ck "quote keeps non-ASCII as UTF-8, not \\u escapes" "$out" eq "$out" $'"caf\xc3\xa9"'
out=$(bash "$HJ" quote $'\001')
ck "quote escapes a control character" "$out" eq "$out" '"\u0001"'
out=$(bash "$HJ" context SessionStart "hi")
ck "context prints the exact compact object" "$out" eq "$out" '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"hi"}}'
out=$(bash "$HJ" context 'Weird"Event' "x")
ck "context escapes the event name too" "$out" eq "$out" '{"hookSpecificOutput":{"hookEventName":"Weird\"Event","additionalContext":"x"}}'

echo "hook-json: finding python3"
mkdir -p "$HJT/bad" "$HJT/good1" "$HJT/good2" "$HJT/noexec" "$HJT/rec"
printf '#!/bin/sh\nexit 1\n' > "$HJT/bad/python3"; chmod +x "$HJT/bad/python3"
for d in good1 good2; do
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$HJ_PY" > "$HJT/$d/python3"; chmod +x "$HJT/$d/python3"
done
printf '#!/bin/sh\nexec "%s" "$@"\n' "$HJ_PY" > "$HJT/noexec/python3"; chmod -x "$HJT/noexec/python3"
# A recorder logs every argument list (one line each for a probe) before running the real python3.
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/calls"\nexec "%s" "$@"\n' "$HJT/rec" "$HJ_PY" > "$HJT/rec/python3"; chmod +x "$HJT/rec/python3"

ck "a python3 is found on this machine" "'$HJ_PY'" test -x "$HJ_PY"
out=$(GU_WTF_PYTHON_CANDIDATES="$HJT/bad/python3:$HJT/good1/python3" bash "$HJ" python)
ck "a candidate that exits 1 is skipped" "$out" eq "$out" "$HJT/good1/python3"
out=$(GU_WTF_PYTHON_CANDIDATES="$HJT/good2/python3:$HJT/good1/python3" bash "$HJ" python)
ck "the first usable candidate wins" "$out" eq "$out" "$HJT/good2/python3"
out=$(GU_WTF_PYTHON_CANDIDATES="$HJT/noexec/python3:$HJT/missing/python3::$HJT/good1/python3" bash "$HJ" python)
ck "a non-executable, a missing path and an empty entry are skipped" "$out" eq "$out" "$HJT/good1/python3"
out=$(GU_WTF_PYTHON_CANDIDATES="$HJT/good1/python3:$HJT/good1/python3" bash "$HJ" python)
ck "a repeated candidate is fine" "$out" eq "$out" "$HJT/good1/python3"
out=$(printf '%s' '{"a":"x"}' | GU_WTF_PYTHON_CANDIDATES="$HJT/bad/python3:$HJT/good1/python3" bash "$HJ" get a)
ck "get works after skipping a bad candidate" "$out" eq "$out" "x"

: > "$HJT/rec/calls"
GU_WTF_PYTHON_CANDIDATES="$HJT/rec/python3" bash "$HJ" python >/dev/null
out=$(head -1 "$HJT/rec/calls")
ck "the probe runs python3 -I -c 'import json'" "$out" eq "$out" "-I -c import json"
: > "$HJT/rec/calls"
printf '%s' '{"a":"x"}' | GU_WTF_PYTHON_CANDIDATES="$HJT/rec/python3" bash "$HJ" get a >/dev/null
out=$(sed -n 2p "$HJT/rec/calls" | cut -c1-6)
ck "get runs python3 in isolated mode (-I -c)" "$out" eq "$out" "-I -c "
: > "$HJT/rec/calls"
GU_WTF_PYTHON_CANDIDATES="$HJT/rec/python3" bash -c '
  . "$1"; HJ_INPUT="{\"a\":\"x\"}"; hj_get a >/dev/null; hj_get a >/dev/null; hj_quote q >/dev/null; hj_python >/dev/null' _ "$HJ"
probes=$(grep -c '^-I -c import json$' "$HJT/rec/calls")
ck "the chosen python3 is probed once per process, not per call" "$probes probes" eq "$probes" 1

# Default list: /usr/bin/python3 comes first when it works, else the PATH is walked in order.
if [ -x /usr/bin/python3 ] && /usr/bin/python3 -I -c "import json" >/dev/null 2>&1; then
  out=$(PATH="$HJT/good1:$HJT/good2:$PATH" bash "$HJ" python)
  ck "/usr/bin/python3 is tried before any python3 on PATH" "$out" eq "$out" "/usr/bin/python3"
else
  out=$(PATH="$HJT/bad:$HJT/good2:$HJT/good1:$PATH" bash "$HJ" python)
  ck "without /usr/bin/python3 the PATH is walked in order, bad entries skipped" "$out" eq "$out" "$HJT/good2/python3"
fi
out=$(PATH="$HJT/bad:$PATH" bash "$HJ" python)
ck "a failing python3 first on PATH does not break the default search" "$out" has "$out" "/python3"
out=$(printf '%s' '{"a":"x"}' | PATH="$HJT/bad:$PATH" bash "$HJ" get a)
ck "get works with a failing python3 first on PATH" "$out" eq "$out" "x"

echo "hook-json: no usable python3 exits 3"
no_py() { # LABEL CANDIDATES
  local out err rc sh
  for sh in $BASHES; do
    out=$(printf '%s' '{"a":"x"}' | GU_WTF_PYTHON_CANDIDATES="$2" "$sh" "$HJ" get a 2>"$HJT/err"); rc=$?
    ck "get with $1: exit 3, stdout empty ($sh)" "rc=$rc out='$out'" eq "$rc:$out" "3:"
    err=$(cat "$HJT/err")
    ck "  stderr says wtf: no usable python3 ($sh)" "$err" has "$err" "wtf: no usable python3 (looked at: "
  done
  GU_WTF_PYTHON_CANDIDATES="$2" bash "$HJ" python >/dev/null 2>&1; rc=$?
  ck "python with $1: exit 3" "rc=$rc" eq "$rc" 3
  printf '%s' '{}' | GU_WTF_PYTHON_CANDIDATES="$2" bash "$HJ" valid >/dev/null 2>&1; rc=$?
  ck "valid with $1: exit 3" "rc=$rc" eq "$rc" 3
  GU_WTF_PYTHON_CANDIDATES="$2" bash "$HJ" quote x >"$HJT/out" 2>/dev/null; rc=$?
  ck "quote with $1: exit 3, stdout empty" "rc=$rc" eq "$rc:$(cat "$HJT/out")" "3:"
  GU_WTF_PYTHON_CANDIDATES="$2" bash "$HJ" context E x >"$HJT/out" 2>/dev/null; rc=$?
  ck "context with $1: exit 3, stdout empty" "rc=$rc" eq "$rc:$(cat "$HJT/out")" "3:"
}
no_py "an empty candidate list" ""
no_py "only a failing candidate" "$HJT/bad/python3"
no_py "only unusable candidates" "$HJT/bad/python3:$HJT/noexec/python3:$HJT/missing/python3"
out=$(GU_WTF_PYTHON_CANDIDATES="" bash "$HJ" python 2>&1)
ck "the message for an empty list" "$out" eq "$out" "wtf: no usable python3 (looked at: nothing)"
out=$(GU_WTF_PYTHON_CANDIDATES="$HJT/bad/python3:$HJT/bad/python3:$HJT/noexec/python3" bash "$HJ" python 2>&1)
ck "the message lists each candidate once, in order" "$out" eq "$out" "wtf: no usable python3 (looked at: $HJT/bad/python3, $HJT/noexec/python3)"
out=$(GU_WTF_PYTHON_CANDIDATES="$HJT/bad/python3" bash -c '. "$1"; hj_python; echo "rc=$?"; hj_get a; echo "rc=$?"' _ "$HJ" 2>/dev/null)
ck "sourced: hj_python returns 1, hj_get returns 3" "$out" eq "$out" $'rc=1\nrc=3'
out=$(GU_WTF_PYTHON_CANDIDATES="$HJT/bad/python3" bash -c '. "$1"; if hj_valid; then echo yes; else echo no; fi' _ "$HJ" 2>/dev/null)
ck "sourced: hj_valid without python3 reads as false" "$out" eq "$out" "no"

echo "hook-json: sourcing"
for sh in $BASHES; do
  out=$("$sh" -c '. "$1"; echo done' _ "$HJ" 2>&1)
  ck "sourcing prints nothing ($sh)" "$out" eq "$out" "done"
  out=$("$sh" -c 'a=$( { set +o; shopt -p; } 2>&1 ); . "$1"; b=$( { set +o; shopt -p; } 2>&1 ); [ "$a" = "$b" ] && echo same' _ "$HJ")
  ck "sourcing changes no shell option ($sh)" "$out" eq "$out" "same"
  out=$("$sh" -c 'set -eu; . "$1"; hj_quote x >/dev/null; hj_get k >/dev/null 2>&1 || true; echo "flags=$-"' _ "$HJ" 2>&1)
  ck "sourcing under set -eu leaves it set, and unset HJ_INPUT does not trip -u ($sh)" "$out" has "$out" "flags="
  ck "  and both e and u are still on ($sh)" "$out" bash -c 'case "$1" in *e*u*|*u*e*) exit 0;; *) exit 1;; esac' _ "$out"
  out=$(printf '%s' '{"k":"v","n":3}' | "$sh" -c '. "$1"; hj_read; hj_valid && echo "$(hj_get k)-$(hj_get n)"' _ "$HJ" 2>&1)
  ck "hj_read, hj_valid and hj_get work when sourced ($sh)" "$out" eq "$out" "v-3"
  out=$("$sh" -c '. "$1"; hj_context Ev "a b"' _ "$HJ")
  ck "hj_context works when sourced ($sh)" "$out" eq "$out" '{"hookSpecificOutput":{"hookEventName":"Ev","additionalContext":"a b"}}'
  out=$("$sh" -c '. "$1"; HJ_INPUT=garbage; hj_get k; echo "rc=$?"' _ "$HJ" 2>&1)
  ck "hj_get on garbage prints nothing and returns 1 ($sh)" "$out" eq "$out" "rc=1"
done

echo "hook-json: command line"
usage_case() { # LABEL ARGS...
  local label="$1" sh rc out; shift
  for sh in $BASHES; do
    out=$("$sh" "$HJ" "$@" 2>&1 >/dev/null </dev/null); rc=$?
    ck "$label: exit 2 ($sh)" "rc=$rc" eq "$rc" 2
    ck "  and prints usage on stderr ($sh)" "$out" has "$out" "usage: hook-json.sh"
  done
}
usage_case "no arguments"
usage_case "an unknown command" bogus
usage_case "get without a key" get
usage_case "get with two keys" get a b
usage_case "quote without text" quote
usage_case "context with one argument" context Event
usage_case "context with three arguments" context Event a b
usage_case "python with an argument" python x
usage_case "valid with an argument" valid x
out=$(bash "$HJ" --help); rc=$?
ck "--help exits 0 and prints usage on stdout" "rc=$rc" eq "$rc:${out%%$'\n'*}" "0:usage: hook-json.sh python"
ck "--help names the exit codes" "$out" has "$out" "3 no usable python3"
ln -sf "$HJ" "$HJT/link-one"; ln -sf "$HJT/link-one" "$HJT/link-two"
out=$("$HJT/link-two" --help)
ck "usage names the name it was invoked as (symlink chain)" "${out%%$'\n'*}" eq "${out%%$'\n'*}" "usage: link-two python"
out=$(printf '%s' '{"a":"via link"}' | "$HJT/link-two" get a)
ck "get works through a symlink chain" "$out" eq "$out" "via link"
out=$("$HJT/link-two" quote 'q"')
ck "quote works through a symlink chain" "$out" eq "$out" '"q\""'
out=$(bash "$HJ" python); rc=$?
ck "python prints one absolute path" "rc=$rc out='$out'" eq "$rc:${out#/}" "0:${out#/}"
ck "  that is executable" "$out" test -x "$out"

echo "wtf-conf: reader, lookup chain"
CONF="$PLUGIN/scripts/wtf-conf.sh"
cf="$T/conf"; mkdir -p "$cf/hm" "$cf/data"
# cenv: a clean environment, so the user's own settings never leak into a check.
cenv() { env -u GU_WTF_CONFIG -u CLAUDE_PLUGIN_DATA -u WORK "$@"; }
conf_out() { # ENV... -- ARGS...: stdout of wtf-conf.sh; sets conf_rc
  local envs=()
  while [ "$1" != "--" ]; do envs+=("$1"); shift; done
  shift
  conf_rc=0
  conf_o=$(cenv HOME="$cf/hm" ${envs[@]+"${envs[@]}"} bash "$CONF" "$@" 2>"$cf/stderr") || conf_rc=$?
  conf_e=$(cat "$cf/stderr")
}

# Shipped defaults, under each shell.
for sh in $BASHES; do
  for kv in work_root=$cf/hm/work worktrees_dir=.claude/worktrees default_remote=origin \
            fetch_timeout_seconds=10 'app_branch_suffix_regex=[0-9a-f]{6}' max_fan_out=4 session_start_hint=on statusline_bar_width=10 "implement_title_prefix=implementation - "; do
    k=${kv%%=*}; want=${kv#*=}
    out=$(cenv HOME="$cf/hm" "$sh" "$CONF" get "$k" 2>&1); rc=$?
    ck "shipped default $k is $want ($sh)" "rc=$rc '$out'" eq "$rc:$out" "0:$want"
  done
  out=$(cenv "$sh" "$CONF" list home_markers 2>&1); rc=$?
  ck "shipped home_markers is repos.yaml ($sh)" "rc=$rc '$out'" eq "$rc:$out" "0:repos.yaml"
done
shipped_cfg="$PLUGIN/config/wtf.yaml"
conf_out -- files
ck "files with nothing set lists only the shipped config" "rc=$conf_rc '$conf_o'" eq "$conf_rc:$(cd -P "$PLUGIN/scripts/../config" && pwd)/wtf.yaml" "0:$conf_o"
conf_out -- check
ck "check passes on the shipped config" "rc=$conf_rc $conf_e" eq "$conf_rc" 0
ck "the shipped config has exactly the ten keys" "" eq "$(grep -c '^[a-z_]*:' "$shipped_cfg")" 10

# GU_WTF_CONFIG overrides one key and leaves the rest.
printf 'max_fan_out: 2\n' > "$cf/over.yaml"
conf_out GU_WTF_CONFIG="$cf/over.yaml" -- get max_fan_out
ck "GU_WTF_CONFIG overrides max_fan_out" "rc=$conf_rc '$conf_o'" eq "$conf_rc:$conf_o" "0:2"
conf_out GU_WTF_CONFIG="$cf/over.yaml" -- get fetch_timeout_seconds
ck "a key the override lacks falls through to the shipped value" "rc=$conf_rc '$conf_o'" eq "$conf_rc:$conf_o" "0:10"
conf_out GU_WTF_CONFIG="$cf/over.yaml" -- files
ck "files lists the override first, then the shipped config" "$conf_o" eq "$(printf '%s\n' "$conf_o" | sed -n 1p)" "$cf/over.yaml"
ck "  and it lists exactly two files" "$conf_o" eq "$(printf '%s\n' "$conf_o" | wc -l | tr -d ' ')" 2
printf 'home_markers:\n  - a.txt\n  - "b c.txt"  # note\n  - '"'"'it'"''"'s'"'"'\n' > "$cf/list.yaml"
conf_out GU_WTF_CONFIG="$cf/list.yaml" -- list home_markers
ck "a list override replaces the whole list (quotes, comment, escaped quote)" "'$conf_o'" eq "$conf_o" "$(printf 'a.txt\nb c.txt\nit'"'"'s')"
printf 'work_root: "a\\"b # not a comment" # real comment\n' > "$cf/q.yaml"
conf_out GU_WTF_CONFIG="$cf/q.yaml" -- get work_root
ck "double quotes keep # and an escaped quote, a trailing comment is dropped" "'$conf_o'" eq "$conf_o" 'a"b # not a comment'
printf "work_root: 'x # y'\n" > "$cf/q2.yaml"
conf_out GU_WTF_CONFIG="$cf/q2.yaml" -- get work_root
ck "single quotes keep #" "'$conf_o'" eq "$conf_o" 'x # y'
printf 'work_root: plain value   # comment\n' > "$cf/q3.yaml"
conf_out GU_WTF_CONFIG="$cf/q3.yaml" -- get work_root
ck "a bare value ends at whitespace + #, trailing blanks trimmed" "'$conf_o'" eq "$conf_o" 'plain value'
printf 'work_root: a#b\n' > "$cf/q4.yaml"
conf_out GU_WTF_CONFIG="$cf/q4.yaml" -- get work_root
ck "a # with no whitespace before it is part of a bare value" "'$conf_o'" eq "$conf_o" 'a#b'
printf '# only a comment\n\n   # indented comment\nmax_fan_out: 5\n' > "$cf/c.yaml"
conf_out GU_WTF_CONFIG="$cf/c.yaml" -- get max_fan_out
ck "comments and blank lines are skipped" "rc=$conf_rc $conf_e" eq "$conf_rc:$conf_o" "0:5"
printf 'max_fan_out: 3' > "$cf/nonl.yaml"
conf_out GU_WTF_CONFIG="$cf/nonl.yaml" -- get max_fan_out
ck "the last line needs no newline" "rc=$conf_rc $conf_e" eq "$conf_rc:$conf_o" "0:3"

# CLAUDE_PLUGIN_DATA layer.
printf 'default_remote: upstream\nmax_fan_out: 7\n' > "$cf/data/wtf.yaml"
conf_out CLAUDE_PLUGIN_DATA="$cf/data" -- get default_remote
ck "CLAUDE_PLUGIN_DATA/wtf.yaml overrides the shipped value" "rc=$conf_rc '$conf_o'" eq "$conf_rc:$conf_o" "0:upstream"
conf_out CLAUDE_PLUGIN_DATA="$cf/data" -- get worktrees_dir
ck "a key the data file lacks falls through to the shipped value" "rc=$conf_rc '$conf_o'" eq "$conf_rc:$conf_o" "0:.claude/worktrees"
conf_out CLAUDE_PLUGIN_DATA="$cf/data" GU_WTF_CONFIG="$cf/over.yaml" -- get max_fan_out
ck "GU_WTF_CONFIG beats CLAUDE_PLUGIN_DATA for the same key" "rc=$conf_rc '$conf_o'" eq "$conf_rc:$conf_o" "0:2"
conf_out CLAUDE_PLUGIN_DATA="$cf/data" GU_WTF_CONFIG="$cf/over.yaml" -- get default_remote
ck "a key only the data file has still comes from it, below the override" "rc=$conf_rc '$conf_o'" eq "$conf_rc:$conf_o" "0:upstream"
conf_out CLAUDE_PLUGIN_DATA="$cf/data" GU_WTF_CONFIG="$cf/over.yaml" -- files
ck "files lists override, data file, shipped, in that order" "$conf_o" eq "$(printf '%s\n' "$conf_o" | sed -n '1p;2p' | tr '\n' ' ')" "$cf/over.yaml $cf/data/wtf.yaml "
conf_out CLAUDE_PLUGIN_DATA="$cf/nonexistent" -- files
ck "CLAUDE_PLUGIN_DATA without a wtf.yaml in it is ignored" "$conf_o" eq "$(printf '%s\n' "$conf_o" | wc -l | tr -d ' ')" 1
conf_out CLAUDE_PLUGIN_DATA= -- get max_fan_out
ck "an empty CLAUDE_PLUGIN_DATA is ignored" "rc=$conf_rc '$conf_o'" eq "$conf_rc:$conf_o" "0:4"
conf_out GU_WTF_CONFIG= -- get max_fan_out
ck "an empty GU_WTF_CONFIG is ignored" "rc=$conf_rc '$conf_o'" eq "$conf_rc:$conf_o" "0:4"

# GU_WTF_CONFIG must name a readable file.
conf_out GU_WTF_CONFIG="$cf/missing.yaml" -- get max_fan_out
ck "a missing GU_WTF_CONFIG fails, exit 1" "rc=$conf_rc" eq "$conf_rc" 1
ck "  and says so in one wtf: line" "$conf_e" eq "$conf_e" "wtf: GU_WTF_CONFIG is not a readable file: $cf/missing.yaml"
conf_out GU_WTF_CONFIG="$cf" -- get max_fan_out
ck "a directory as GU_WTF_CONFIG fails, exit 1" "rc=$conf_rc" eq "$conf_rc" 1

# Every file in the chain is validated, not only the one a key comes from.
printf 'work_root: ok\nnope: 1\n' > "$cf/data/wtf.yaml"
conf_out CLAUDE_PLUGIN_DATA="$cf/data" GU_WTF_CONFIG="$cf/over.yaml" -- get max_fan_out
ck "a bad lower file stops a read whose answer is in a higher file" "rc=$conf_rc" eq "$conf_rc" 1
ck "  naming the bad file and line" "$conf_e" has "$conf_e" "$cf/data/wtf.yaml:2: unknown key 'nope'"
rm -f "$cf/data/wtf.yaml"

# Every error class: file:line and the reason. LABEL CONTENT LINE REASON.
bad_conf() {
  printf '%b' "$2" > "$cf/bad.yaml"
  conf_out GU_WTF_CONFIG="$cf/bad.yaml" -- check
  ck "error: $1, exit 1" "rc=$conf_rc" eq "$conf_rc" 1
  ck "  reports bad.yaml:$3" "$conf_e" has "$conf_e" "wtf: $cf/bad.yaml:$3: "
  ck "  says '$4'" "$conf_e" has "$conf_e" "$4"
  ck "  is a single line on stderr, nothing on stdout" "$conf_e" eq "$(printf '%s\n' "$conf_e" | wc -l | tr -d ' '):$conf_o" "1:"
}
bad_conf "unknown key" 'work_root: a\nbogus: 1\n' 2 "unknown key 'bogus'"
bad_conf "duplicate key" 'max_fan_out: 1\nwork_root: a\nmax_fan_out: 2\n' 3 "duplicate key 'max_fan_out'"
bad_conf "duplicate list key" 'home_markers:\n  - a\nhome_markers:\n  - b\n' 3 "duplicate key 'home_markers'"
bad_conf "empty scalar" 'work_root:\n' 1 "empty value"
bad_conf "empty scalar with only a comment" 'work_root:   # nothing\n' 1 "empty value"
bad_conf "empty quoted scalar" "work_root: ''\n" 1 "empty value"
bad_conf "empty list" 'work_root: a\nhome_markers:\nmax_fan_out: 2\n' 2 "empty value for key 'home_markers'"
bad_conf "empty list at end of file" 'home_markers:\n' 1 "empty value for key 'home_markers'"
bad_conf "empty list item" 'home_markers:\n  -\n' 2 "empty list item"
bad_conf "list key given a scalar" 'home_markers: a\n' 1 "is a list"
bad_conf "list item under a scalar" 'work_root: a\n  - x\n' 2 "list item under a scalar"
bad_conf "list item before any key" '  - x\n' 1 "before any"
bad_conf "list item at column 0" 'home_markers:\n- x\n' 2 "two spaces"
bad_conf "list item indented four" 'home_markers:\n    - x\n' 2 "unexpected indentation"
bad_conf "tab in a line" 'work_root:\tx\n' 1 "tab"
bad_conf "tab in an indent" 'home_markers:\n\t- x\n' 2 "tab"
bad_conf "carriage return" 'work_root: a\r\n' 1 "carriage return"
bad_conf "nested map" 'work_root:\n  sub: x\n' 1 "empty value"
bad_conf "nested map on one line" 'work_root: a: b\n' 1 "nested maps"
bad_conf "indented key" '  work_root: a\n' 1 "unexpected indentation"
bad_conf "flow list" 'home_markers: [a, b]\n' 1 "flow"
bad_conf "flow map" 'work_root: {a: b}\n' 1 "flow"
bad_conf "flow list item" 'home_markers:\n  - [a]\n' 2 "flow"
bad_conf "block scalar" 'work_root: |\n' 1 "block scalar"
bad_conf "anchor" 'work_root: &x a\n' 1 "unsupported"
bad_conf "unterminated double quote" 'work_root: "a\n' 1 "unterminated"
bad_conf "unterminated single quote" "work_root: 'a\n" 1 "unterminated"
bad_conf "text after a closing quote" 'work_root: "a" b\n' 1 "after the closing quote"
bad_conf "unsupported escape" 'work_root: "a\\nb"\n' 1 "escape"
bad_conf "no colon" 'work_root a\n' 1 "not 'key: value'"
bad_conf "no space after the colon" 'work_root:a\n' 1 "not 'key: value'"
bad_conf "non-integer fetch_timeout_seconds" 'fetch_timeout_seconds: ten\n' 1 "positive integer"
bad_conf "zero max_fan_out" 'max_fan_out: 0\n' 1 "positive integer"
bad_conf "negative max_fan_out" 'max_fan_out: -3\n' 1 "positive integer"
bad_conf "quoted non-integer" 'max_fan_out: "2x"\n' 1 "positive integer"
bad_conf "too many digits" 'max_fan_out: 12345678901\n' 1 "positive integer"
bad_conf "invalid suffix regex" "app_branch_suffix_regex: '[a-'\n" 1 "regular expression"
# Reading a key through a bad file fails the same way (not only check).
printf 'work_root: a\nbogus: 1\n' > "$cf/bad.yaml"
conf_out GU_WTF_CONFIG="$cf/bad.yaml" -- get work_root
ck "get through a bad file fails with file:line" "rc=$conf_rc $conf_e" eq "$conf_rc:$conf_e" "1:wtf: $cf/bad.yaml:2: unknown key 'bogus'"
conf_out GU_WTF_CONFIG="$cf/bad.yaml" -- work-root
ck "work-root through a bad file fails, exit 1" "rc=$conf_rc $conf_e" eq "$conf_rc" 1
printf 'max_fan_out: 007\n' > "$cf/zeros.yaml"
conf_out GU_WTF_CONFIG="$cf/zeros.yaml" -- get max_fan_out
ck "leading zeros are not read as octal (007 is accepted, printed as written)" "rc=$conf_rc $conf_e" eq "$conf_rc:$conf_o" "0:007"

# Unknown key, wrong accessor, usage errors.
conf_out -- get bogus
ck "get of an unknown key fails, exit 1" "rc=$conf_rc $conf_e" eq "$conf_rc:$conf_e" "1:wtf: unknown config key: bogus"
conf_out -- get home_markers
ck "get of a list key fails and points at list" "rc=$conf_rc $conf_e" eq "$conf_rc" 1
ck "  with a wtf: line" "$conf_e" has "$conf_e" "wtf: config key home_markers is a list"
conf_out -- list work_root
ck "list of a scalar key fails, exit 1" "rc=$conf_rc $conf_e" eq "$conf_rc" 1
for args in "" "get" "get a b" "list" "files x" "work-root x" "check x" "bogus"; do
  # shellcheck disable=SC2086
  conf_out -- $args
  ck "usage error for '$args' exits 2" "rc=$conf_rc" eq "$conf_rc" 2
done
conf_out -- help
ck "help exits 0 and prints the usage" "rc=$conf_rc" eq "$conf_rc" 0
ck "  naming the script" "$conf_o" has "$conf_o" "usage: wtf-conf.sh get KEY"

# ~ expansion, WORK override.
printf 'work_root: ~/projects\n' > "$cf/tilde.yaml"
conf_out GU_WTF_CONFIG="$cf/tilde.yaml" -- get work_root
ck "a leading ~/ becomes \$HOME/" "'$conf_o'" eq "$conf_o" "$cf/hm/projects"
printf 'work_root: "~/quoted"\n' > "$cf/tilde2.yaml"
conf_out GU_WTF_CONFIG="$cf/tilde2.yaml" -- get work_root
ck "a quoted leading ~/ is expanded too" "'$conf_o'" eq "$conf_o" "$cf/hm/quoted"
printf 'work_root: ~\n' > "$cf/tilde3.yaml"
conf_out GU_WTF_CONFIG="$cf/tilde3.yaml" -- get work_root
ck "a lone ~ becomes \$HOME" "'$conf_o'" eq "$conf_o" "$cf/hm"
printf 'work_root: a~/b\n' > "$cf/tilde4.yaml"
conf_out GU_WTF_CONFIG="$cf/tilde4.yaml" -- get work_root
ck "a ~ that is not leading is left alone" "'$conf_o'" eq "$conf_o" "a~/b"
conf_out WORK="$cf/elsewhere" -- work-root
ck "work-root prints \$WORK when it is set" "'$conf_o'" eq "$conf_o" "$cf/elsewhere"
conf_out WORK= -- work-root
ck "an empty WORK falls back to the config" "'$conf_o'" eq "$conf_o" "$cf/hm/work"
conf_out -- work-root
ck "work-root without WORK prints work_root with ~ expanded" "'$conf_o'" eq "$conf_o" "$cf/hm/work"
conf_out GU_WTF_CONFIG="$cf/tilde.yaml" -- work-root
ck "work-root follows the override file" "'$conf_o'" eq "$conf_o" "$cf/hm/projects"
out=$(cenv HOME= bash "$CONF" get work_root 2>&1); rc=$?
ck "~ with HOME unset fails with a wtf: line (exit 1)" "rc=$rc '$out'" eq "$rc:${out%%:*}" "1:wtf"

# A bad file is reported by check, a good chain passes.
conf_out GU_WTF_CONFIG="$cf/over.yaml" CLAUDE_PLUGIN_DATA="$cf/data" -- check
ck "check passes on a good chain (override only, no data file)" "rc=$conf_rc $conf_e" eq "$conf_rc" 0

# No temp file is needed: bash 3.2 writes here-documents to $TMPDIR, so the reader
# must not use any (a sandboxed hook may have no writable temp directory).
for sh in $BASHES; do
  out=$(cenv HOME="$cf/hm" TMPDIR=/nonexistent/none "$sh" "$CONF" get max_fan_out 2>&1); rc=$?
  ck "works with an unusable TMPDIR ($sh)" "rc=$rc '$out'" eq "$rc:$out" "0:4"
  out=$(cenv HOME="$cf/hm" TMPDIR=/nonexistent/none GU_WTF_CONFIG="$cf/list.yaml" "$sh" "$CONF" list home_markers 2>&1); rc=$?
  ck "list works with an unusable TMPDIR ($sh)" "rc=$rc" eq "$rc" 0
done

# Symlink invocation: the shipped config is found next to the real script.
cp -R "$PLUGIN" "$cf/plug"
sed -e 's#^work_root:.*#work_root: /copied#' "$PLUGIN/config/wtf.yaml" > "$cf/plug/config/wtf.yaml"
mkdir -p "$cf/links/deep"
ln -s "$cf/plug/scripts/wtf-conf.sh" "$cf/links/abs-link"
ln -s ../../plug/scripts/wtf-conf.sh "$cf/links/deep/rel-link"
ln -s "$cf/links/deep/rel-link" "$cf/links/chain-link"
for sh in $BASHES; do
  for l in abs-link deep/rel-link chain-link; do
    out=$(cenv HOME="$cf/hm" "$sh" "$cf/links/$l" get work_root 2>&1); rc=$?
    ck "symlink $l finds the config beside the real script ($sh)" "rc=$rc '$out'" eq "$rc:$out" "0:/copied"
  done
done
out=$(cd "$cf/links" && cenv HOME="$cf/hm" bash abs-link files 2>&1)
ck "symlink invocation from its own folder: files lists the copied config" "$out" eq "$out" "$(cd -P "$cf/plug/config" && pwd)/wtf.yaml"
out=$(cd "$cf/links" && cenv HOME="$cf/hm" bash abs-link --help 2>&1)
ck "usage names the invoked link" "$out" has "$out" "usage: abs-link get KEY"

# Sourcing: no output, no shell option changed, functions defined, nothing leaked as an option.
for sh in $BASHES; do
  out=$(cenv HOME="$cf/hm" "$sh" -c '
    before=$(set +o; shopt -p 2>/dev/null; printf "%s" "$-")
    . "'"$CONF"'"; src_rc=$?
    after=$(set +o; shopt -p 2>/dev/null; printf "%s" "$-")
    [ "$before" = "$after" ] && echo opts-same || echo opts-changed
    echo "src_rc=$src_rc"
    for f in wtf_conf_files wtf_conf_get wtf_conf_list wtf_work_root; do type "$f" >/dev/null 2>&1 && echo "has-$f"; done
    wtf_conf_get fetch_timeout_seconds
    wtf_conf_list home_markers
    wtf_work_root
    wtf_conf_get nope; echo "nope_rc=$?"
    wtf_conf_files | wc -l | tr -d " "
  ' 2>&1)
  want=$(printf 'opts-same\nsrc_rc=0\nhas-wtf_conf_files\nhas-wtf_conf_get\nhas-wtf_conf_list\nhas-wtf_work_root\n10\nrepos.yaml\n%s\nwtf: unknown config key: nope\nnope_rc=1\n1' "$cf/hm/work")
  ck "sourcing changes no option and the functions work ($sh)" "$out" eq "$out" "$want"
  out=$(cenv HOME="$cf/hm" "$sh" -c '. "'"$CONF"'"' 2>&1)
  ck "sourcing prints nothing ($sh)" "'$out'" eq "$out" ""
  out=$(cenv HOME="$cf/hm" "$sh" -c 'set -eu; . "'"$CONF"'"; wtf_conf_get max_fan_out; echo "$-" | tr -d "\n"' 2>&1)
  ck "sourcing under set -eu works and leaves them set ($sh)" "$out" has "$out" "4"
done
out=$(cenv HOME="$cf/hm" bash -c '. "'"$CONF"'"; WORK=/w wtf_work_root')
ck "wtf_work_root honours WORK when sourced" "'$out'" eq "$out" "/w"

echo "wtf-state: fork-check, close-check, cwd-kind"
STATE="$PLUGIN/scripts/wtf-state.sh"
st="$T/state"; mkdir -p "$st/hm"
st="$(cd -P "$st" && pwd)"
# senv: a clean environment; HOME points at an empty folder so ~/work is not the real one.
senv() { env -u GU_WTF_CONFIG -u CLAUDE_PLUGIN_DATA -u WORK HOME="$st/hm" "$@"; }
gt() { git -c commit.gpgsign=false -c user.name=test -c user.email=user@example.invalid "$@"; }
# sout DIR SHELL ARGS...: run wtf-state.sh in DIR; sets so (stdout), se (stderr), src.
sout() {
  local d="$1" sh="$2"; shift 2
  src=0
  so=$(cd "$d" && senv "$sh" "$STATE" "$@" 2>"$st/stderr") || src=$?
  se=$(cat "$st/stderr")
}
# kv KEY: the value of "KEY: value" in $so.
kv() { printf '%s\n' "$so" | sed -n "s/^$1: //p"; }
# new_repo NAME [BRANCH]: a clone of a fresh bare origin with one commit pushed.
new_repo() {
  local n="$1" b="${2:-main}"
  git init -q --bare -b "$b" "$st/$n-origin.git"
  git clone -q "$st/$n-origin.git" "$st/$n" 2>/dev/null
  git -C "$st/$n" checkout -q -b "$b" 2>/dev/null
  gt -C "$st/$n" commit -q --allow-empty -m init
  git -C "$st/$n" push -q origin "$b" 2>/dev/null
}

new_repo repo
R="$st/repo"
mkdir -p "$R/.claude/worktrees" "$st/elsewhere"
for b in foo-bar claude/baz-ab12cd feat/qux zed solo-ab12cd claude/nine-abcdef0 claude/short-abc both merged-b; do git -C "$R" branch "$b"; done
# Remote-only branches: pushed, then the local copy deleted, so only origin/<name> remains.
for b in rem-only claude/rmt-0a1b2c; do
  git -C "$R" branch "$b"; git -C "$R" push -q origin "$b" 2>/dev/null; git -C "$R" branch -q -D "$b"
done
git -C "$R" fetch -q origin
git -C "$R" worktree add -q --detach "$R/.claude/worktrees/wtonly"
git -C "$R" worktree add -q --detach "$st/elsewhere/wtx"
git -C "$R" worktree add -q --detach "$R/.claude/worktrees/both"
mkdir -p "$R/.claude/worktrees/stray"

fork_taken() { # NAME EXPECTED_SUBSTRING [SHELL]: exit 1 and a taken: line with the substring
  local sh="${3:-bash}"
  sout "$R" "$sh" fork-check "$1"
  ck "fork-check $1 is taken, exit 1 ($sh)" "rc=$src so=$so se=$se" eq "$src" 1
  ck "  says taken: ... $2" "$so" has "$so" "taken: $2"
}
fork_free() {
  local sh="${2:-bash}"
  sout "$R" "$sh" fork-check "$1"
  ck "fork-check $1 is free: exit 0, nothing printed ($sh)" "rc=$src so='$so' se='$se'" eq "$src:$so:$se" "0::"
}
for sh in $BASHES; do
  fork_taken zed "local branch zed" "$sh"
  fork_taken foo-bar "local branch foo-bar" "$sh"
  fork_taken qux "local branch feat/qux" "$sh"
  fork_taken baz "local branch claude/baz-ab12cd" "$sh"
  fork_taken rem-only "remote-tracking branch origin/rem-only" "$sh"
  fork_taken rmt "remote-tracking branch origin/claude/rmt-0a1b2c" "$sh"
  fork_taken wtonly "worktree $R/.claude/worktrees/wtonly" "$sh"
  fork_free foo "$sh"
  fork_free free-name "$sh"
done
fork_taken wtx "worktree $st/elsewhere/wtx"
fork_taken stray "worktree $R/.claude/worktrees/stray"
fork_taken baz-ab12cd "local branch claude/baz-ab12cd"
# False-positive guards: a longer name, a shorter suffix, a longer suffix, no prefix.
fork_free foo            # foo-bar exists; foo is not foo-bar
fork_free bar            # bar is the tail of foo-bar, not a /bar path component
fork_free nine           # claude/nine-abcdef0: the suffix has 7 characters, the regex wants 6
fork_free short          # claude/short-abc: the suffix has 3
fork_free solo           # solo-ab12cd has no <prefix>/ part
fork_free ba             # a prefix of baz
fork_free qu             # a prefix of qux
fork_free rm             # a prefix of rmt
fork_free wton           # a prefix of wtonly
# The origin/ prefix of a remote-tracking branch is not a branch prefix.
fork_free origin
# Two collisions are two lines.
sout "$R" bash fork-check both
ck "fork-check both: a branch and a worktree give two taken: lines" "rc=$src so=$so" eq "$src:$(printf '%s\n' "$so" | grep -c '^taken: ')" "1:2"
sout "$R" bash fork-check wtonly
ck "a worktree seen as a folder under worktrees_dir and in the worktree list is reported once" "$so" eq "$(printf '%s\n' "$so" | grep -c '^taken: worktree')" 1
# From inside a linked worktree, and from a subfolder.
fork_taken_in() { # DIR NAME
  sout "$1" bash fork-check "$2"
  ck "fork-check $2 from $(basename "$1") is taken, exit 1" "rc=$src so=$so se=$se" eq "$src" 1
}
mkdir -p "$R/sub/dir"
fork_taken_in "$R/.claude/worktrees/wtonly" qux
fork_taken_in "$R/sub/dir" qux
sout "$R/.claude/worktrees/wtonly" bash fork-check wtonly
ck "from inside the worktree itself its own name is taken" "rc=$src" eq "$src" 1
sout "$R/.claude/worktrees/wtonly" bash fork-check brand-new
ck "a free name is free from inside a worktree" "rc=$src '$so'" eq "$src:$so" "0:"
# A custom worktrees_dir comes from the config.
printf 'worktrees_dir: ws\n' > "$st/ws.yaml"
mkdir -p "$R/ws/viaconf"
so=$(cd "$R" && senv GU_WTF_CONFIG="$st/ws.yaml" bash "$STATE" fork-check viaconf); src=$?
ck "worktrees_dir from the config is honoured" "rc=$src so=$so" eq "$src" 1
rmdir "$R/ws/viaconf" "$R/ws"
# A custom suffix regex comes from the config.
printf "app_branch_suffix_regex: '[a-z]{3}'\n" > "$st/suf.yaml"
so=$(cd "$R" && senv GU_WTF_CONFIG="$st/suf.yaml" bash "$STATE" fork-check short); src=$?
ck "app_branch_suffix_regex from the config is honoured (claude/short-abc now collides)" "rc=$src so=$so" eq "$src" 1
so=$(cd "$R" && senv GU_WTF_CONFIG="$st/suf.yaml" bash "$STATE" fork-check baz); src=$?
ck "  and the old 6-hex form no longer does" "rc=$src so=$so" eq "$src:$so" "0:"
# Invalid names go to naming.sh: exit 2 and its message.
for sh in $BASHES; do
  sout "$R" "$sh" fork-check Bad_Name
  ck "fork-check of an invalid name exits 2 ($sh)" "rc=$src" eq "$src" 2
  ck "  with naming's message and suggestion" "$se" has "$se" "naming: invalid name Bad_Name"
  ck "  and nothing on stdout" "'$so'" eq "$so" ""
done
sout "$R" bash fork-check ""
ck "fork-check of an empty name exits 2" "rc=$src" eq "$src" 2
sout "$R" bash fork-check
ck "fork-check with no name exits 2 (usage)" "rc=$src" eq "$src" 2
sout "$st" bash fork-check foo
ck "fork-check outside a repository exits 2 with a wtf: line" "rc=$src se=$se" eq "$src:$se" "2:wtf: not inside a git repository"

# ---- close-check
ahead_wt="$R/.claude/worktrees/ahead-w"
git -C "$R" worktree add -q -b ahead-b "$ahead_wt"
gt -C "$ahead_wt" commit -q --allow-empty -m one
gt -C "$ahead_wt" commit -q --allow-empty -m two
dirty_wt="$R/.claude/worktrees/dirty-w"
git -C "$R" worktree add -q -b dirty-b "$dirty_wt"
printf 'x\n' > "$dirty_wt/untracked.txt"
clean_wt="$R/.claude/worktrees/clean-w"
git -C "$R" worktree add -q -b clean-b "$clean_wt"
git -C "$R" branch pushed-b
git -C "$R" worktree add -q "$R/.claude/worktrees/pushed-w" pushed-b
gt -C "$R/.claude/worktrees/pushed-w" commit -q --allow-empty -m p1
git -C "$R/.claude/worktrees/pushed-w" push -q -u origin pushed-b 2>/dev/null
# parent / child: child sits on parent's tip, which main does not contain.
git -C "$R" worktree add -q -b parent-b "$R/.claude/worktrees/parent-w"
gt -C "$R/.claude/worktrees/parent-w" commit -q --allow-empty -m parent-work
git -C "$R" branch child-b parent-b

cc() { # ARG... : close-check in $R under bash; sets so se src
  sout "$R" bash close-check "$@"
}
keys_of() { printf '%s\n' "$so" | sed -n 's/^\([a-z-]*\): .*/\1/p' | tr '\n' ' '; }
for sh in $BASHES; do
  sout "$R" "$sh" close-check merged-b
  ck "close-check merged branch: exit 0 ($sh)" "rc=$src so=$so se=$se" eq "$src" 0
  ck "  merged: yes, merged-into: main" "$so" eq "$(kv merged)/$(kv merged-into)" "yes/main"
  ck "  no worktree: worktree - and dirty -" "$so" eq "$(kv worktree)/$(kv dirty)" "-/-"
done
ck "close-check prints the keys in the specified order" "$(keys_of)" eq "$(keys_of)" "branch worktree dirty upstream ahead default merged merged-into "
ck "  branch, upstream and default values" "$so" eq "$(kv branch)/$(kv upstream)/$(kv default)/$(kv ahead)" "merged-b/none/main/0"
cc clean-b
ck "close-check clean worktree on a merged branch: exit 0" "rc=$src so=$so" eq "$src" 0
ck "  worktree path, dirty: no" "$so" eq "$(kv worktree)/$(kv dirty)" "$clean_wt/no"
cc dirty-b
ck "close-check dirty worktree: exit 1 even though merged" "rc=$src so=$so" eq "$src" 1
ck "  dirty: yes, merged: yes" "$so" eq "$(kv dirty)/$(kv merged)" "yes/yes"
cc ahead-b
ck "close-check unmerged, unpushed branch: exit 1" "rc=$src so=$so" eq "$src" 1
ck "  ahead: 2, merged: no, merged-into: -, upstream: none" "$so" eq "$(kv ahead)/$(kv merged)/$(kv merged-into)/$(kv upstream)" "2/no/-/none"
cc pushed-b
ck "close-check pushed branch with nothing ahead: exit 0" "rc=$src so=$so" eq "$src" 0
ck "  upstream: origin/pushed-b, ahead: 0, merged: no" "$so" eq "$(kv upstream)/$(kv ahead)/$(kv merged)" "origin/pushed-b/0/no"
gt -C "$R/.claude/worktrees/pushed-w" commit -q --allow-empty -m p2
cc pushed-b
ck "close-check pushed branch with a new local commit: exit 1, ahead 1" "rc=$src so=$so" eq "$src:$(kv ahead)" "1:1"
cc child-b
ck "close-check child of an unmerged parent, no --into: exit 1, merged no" "rc=$src so=$so" eq "$src:$(kv merged)" "1:no"
cc child-b --into parent-b
ck "close-check --into the parent: exit 0" "rc=$src so=$so se=$se" eq "$src" 0
ck "  merged: yes, merged-into: parent-b" "$so" eq "$(kv merged)/$(kv merged-into)" "yes/parent-b"
sout "$R" bash close-check --into parent-b child-b
ck "--into may come before the branch" "rc=$src" eq "$src" 0
cc merged-b --into parent-b
ck "merged into the default branch: merged-into names the default, not --into" "$so" eq "$(kv merged-into)" "main"
cc ahead-b --into parent-b
ck "--into a ref that does not contain the branch: still exit 1, merged no" "rc=$src so=$so" eq "$src:$(kv merged)" "1:no"
cc ahead-b --into no-such-ref
ck "close-check with a bad --into ref: exit 2" "rc=$src so=$so se=$se" eq "$src" 2
ck "  with a wtf: line and nothing on stdout" "se=$se so=$so" eq "$se:$so" "wtf: bad --into ref: no-such-ref:"
cc ahead-b --into
ck "close-check --into with no ref: exit 2" "rc=$src" eq "$src" 2
cc no-such-branch
ck "close-check unknown branch: exit 2" "rc=$src so=$so" eq "$src" 2
ck "  with a wtf: line and nothing on stdout" "se=$se so=$so" eq "$se:$so" "wtf: unknown branch or path: no-such-branch:"
cc
ck "close-check with no argument: exit 2 (usage)" "rc=$src" eq "$src" 2
cc a b
ck "close-check with two arguments: exit 2" "rc=$src" eq "$src" 2
cc --bogus x
ck "close-check with an unknown option: exit 2" "rc=$src" eq "$src" 2
# Path arguments.
cc "$ahead_wt"
ck "close-check by worktree path matches the branch name answer" "rc=$src so=$so" eq "$src:$(kv branch)/$(kv ahead)/$(kv worktree)" "1:ahead-b/2/$ahead_wt"
mkdir -p "$ahead_wt/sub"
cc "$ahead_wt/sub"
ck "a folder inside the worktree resolves to its top level" "rc=$src so=$so" eq "$src:$(kv worktree)" "1:$ahead_wt"
sout "$ahead_wt" bash close-check .
ck "a relative path (.) works from inside the worktree" "rc=$src so=$so" eq "$src:$(kv branch)" "1:ahead-b"
cc "$dirty_wt"
ck "close-check dirty worktree by path: exit 1, dirty yes" "rc=$src so=$so" eq "$src:$(kv dirty)" "1:yes"
cc "$clean_wt"
ck "close-check clean merged worktree by path: exit 0" "rc=$src so=$so" eq "$src" 0
cc "$st/elsewhere"
ck "close-check on a folder that is not a worktree: exit 2" "rc=$src se=$se" eq "$src" 2
ck "  with a wtf: line" "$se" has "$se" "wtf: not a git worktree: $st/elsewhere"
cc "$st/does-not-exist"
ck "close-check on a missing path: exit 2" "rc=$src" eq "$src" 2
cc "$R/.claude/worktrees/wtonly"
ck "close-check on a detached worktree: exit 2 (no branch)" "rc=$src se=$se" eq "$src" 2
ck "  with a wtf: line naming the detached HEAD" "$se" has "$se" "detached HEAD"
sout "$ahead_wt" bash close-check ahead-b
ck "close-check from inside the worktree by branch name works" "rc=$src" eq "$src:$(kv worktree)" "1:$ahead_wt"
# --into may also be a remote-tracking ref or a SHA.
cc ahead-b --into "$(git -C "$R" rev-parse parent-b)"
ck "--into accepts a commit id" "rc=$src" eq "$src:$(kv merged)" "1:no"

# default branch detection: origin/HEAD, main, master, none.
new_repo trunkrepo trunk
git -C "$st/trunkrepo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
git -C "$st/trunkrepo" branch tb
sout "$st/trunkrepo" bash close-check tb
ck "default branch comes from origin/HEAD (trunk)" "rc=$src so=$so" eq "$src:$(kv default)/$(kv merged-into)" "0:trunk/trunk"
new_repo masterrepo master
git -C "$st/masterrepo" branch mb
sout "$st/masterrepo" bash close-check mb
ck "default branch falls back to master when it exists" "rc=$src so=$so" eq "$src:$(kv default)" "0:master"
new_repo devrepo dev
git -C "$st/devrepo" branch db
gt -C "$st/devrepo" commit -q --allow-empty -m more
git -C "$st/devrepo" checkout -q db
gt -C "$st/devrepo" commit -q --allow-empty -m on-db
sout "$st/devrepo" bash close-check db
ck "no origin/HEAD, no main or master: default -, merged no, exit 1" "rc=$src so=$so" eq "$src:$(kv default)/$(kv merged)/$(kv merged-into)" "1:-/no/-"
ck "  ahead counts every commit on the branch (init and on-db)" "$so" eq "$(kv ahead)" 2
# Merged through the remote-tracking copy of the default branch (local main is behind).
git clone -q "$st/repo-origin.git" "$st/repo2" 2>/dev/null
gt -C "$st/repo2" commit -q --allow-empty -m remote-advance
git -C "$st/repo2" push -q origin main 2>/dev/null
git -C "$R" fetch -q origin
git -C "$R" branch -q --no-track viaremote origin/main
cc viaremote
ck "a branch contained in origin/main (local main behind) is merged into main" "rc=$src so=$so" eq "$src:$(kv merged)/$(kv merged-into)" "0:yes/main"

# ---- cwd-kind
mkdir -p "$st/wk/sub"
wk="$st/wk"
ln -s "$wk" "$st/wk-link"
sout "$st" bash cwd-kind "$wk"
ck "cwd-kind: a folder that is not a repo and not the work root is none" "rc=$src so=$so" eq "$src:$so" "0:none"
so=$(cd "$st" && senv WORK="$wk" bash "$STATE" cwd-kind "$wk"); src=$?
ck "cwd-kind: the work root (WORK) is work" "rc=$src so=$so" eq "$src:$so" "0:work"
so=$(cd "$wk" && senv WORK="$wk" bash "$STATE" cwd-kind); src=$?
ck "cwd-kind: defaults to \$PWD" "rc=$src so=$so" eq "$src:$so" "0:work"
so=$(senv WORK="$wk" bash "$STATE" cwd-kind "$st/wk-link"); src=$?
ck "cwd-kind: a symlink to the work root is work (physical compare)" "rc=$src so=$so" eq "$src:$so" "0:work"
so=$(senv WORK="$st/wk-link" bash "$STATE" cwd-kind "$wk"); src=$?
ck "cwd-kind: WORK given as a symlink still matches the real folder" "rc=$src so=$so" eq "$src:$so" "0:work"
so=$(senv WORK="$wk" bash "$STATE" cwd-kind "$wk/sub"); src=$?
ck "cwd-kind: a plain subfolder of the work root is none" "rc=$src so=$so" eq "$src:$so" "0:none"
mkdir -p "$st/hm/work"
sout "$st/hm/work" bash cwd-kind
ck "cwd-kind: the work root from the config (~/work under HOME) is work" "rc=$src so=$so" eq "$src:$so" "0:work"
for sh in $BASHES; do
  so=$(senv WORK="$wk" "$sh" "$STATE" cwd-kind "$wk"); src=$?
  ck "cwd-kind work ($sh)" "rc=$src so=$so" eq "$src:$so" "0:work"
done
# A work root that is itself inside a repo is a repo, not work.
new_repo workrepo
so=$(senv WORK="$st/workrepo" bash "$STATE" cwd-kind "$st/workrepo"); src=$?
ck "cwd-kind: a work root that is a git work tree is main, not work" "rc=$src so=$so" eq "$src:$so" "0:main"

sout "$R" bash cwd-kind
ck "cwd-kind: a main checkout is main" "rc=$src so=$so" eq "$src:$so" "0:main"
sout "$R/sub/dir" bash cwd-kind
ck "cwd-kind: a subfolder of a main checkout is main" "rc=$src so=$so" eq "$src:$so" "0:main"
sout "$R/.claude/worktrees/wtonly" bash cwd-kind
ck "cwd-kind: a linked worktree is worktree" "rc=$src so=$so" eq "$src:$so" "0:worktree"
sout "$st/elsewhere/wtx" bash cwd-kind
ck "cwd-kind: a linked worktree outside worktrees_dir is worktree" "rc=$src so=$so" eq "$src:$so" "0:worktree"
sout "$R/.git" bash cwd-kind
ck "cwd-kind: inside the .git folder is none" "rc=$src so=$so" eq "$src:$so" "0:none"
sout "$st/repo-origin.git" bash cwd-kind
ck "cwd-kind: a bare repository is none" "rc=$src so=$so" eq "$src:$so" "0:none"
for sh in $BASHES; do
  sout "$R" "$sh" cwd-kind
  ck "cwd-kind main ($sh)" "rc=$src so=$so" eq "$src:$so" "0:main"
  sout "$R/.claude/worktrees/wtonly" "$sh" cwd-kind
  ck "cwd-kind worktree ($sh)" "rc=$src so=$so" eq "$src:$so" "0:worktree"
done
ln -s "$R" "$st/repo-link"
sout "$st" bash cwd-kind "$st/repo-link"
ck "cwd-kind: a symlink to a repo resolves to the repo" "rc=$src so=$so" eq "$src:$so" "0:main"

# A home repo: a marker at the top level of the main checkout.
new_repo homerepo
printf 'repos: []\n' > "$st/homerepo/repos.yaml"
sout "$st/homerepo" bash cwd-kind
ck "cwd-kind: a main checkout with repos.yaml is home" "rc=$src so=$so" eq "$src:$so" "0:home"
mkdir -p "$st/homerepo/plans/sub"
sout "$st/homerepo/plans/sub" bash cwd-kind
ck "cwd-kind: a subfolder of a home repo is home" "rc=$src so=$so" eq "$src:$so" "0:home"
mkdir -p "$st/homerepo/nested"
printf 'x\n' > "$st/homerepo/nested/repos.yaml"
sout "$R" bash cwd-kind
ck "cwd-kind: a marker below the top level does not count" "rc=$src so=$so" eq "$src:$so" "0:main"
git -C "$st/homerepo" add repos.yaml
gt -C "$st/homerepo" commit -q -m marker
git -C "$st/homerepo" worktree add -q -b home-wt "$st/home-wt"
sout "$st/home-wt" bash cwd-kind
ck "cwd-kind: a linked worktree of a home repo is worktree, not home" "rc=$src so=$so" eq "$src:$so" "0:worktree"
sout "$st/home-wt" bash cwd-kind --detail
ck "cwd-kind --detail on a worktree of a home repo: first line worktree" "$so" eq "$(printf '%s\n' "$so" | sed -n 1p)" worktree
ck "  toplevel: the worktree" "$so" eq "$(kv toplevel)" "$st/home-wt"
ck "  main-checkout: the home repo" "$so" eq "$(kv main-checkout)" "$st/homerepo"
ck "  home-repo: yes" "$so" eq "$(kv home-repo)" yes
ck "  exactly four lines, in order" "$so" eq "$(printf '%s\n' "$so" | sed 's/:.*//' | tr '\n' ' ')" "worktree toplevel main-checkout home-repo "
sout "$R/.claude/worktrees/wtonly" bash cwd-kind --detail
ck "cwd-kind --detail on a worktree of a non-home repo: home-repo no" "$so" eq "$(kv home-repo)/$(kv main-checkout)" "no/$R"
sout "$st/homerepo/plans/sub" bash cwd-kind --detail
ck "cwd-kind --detail from a subfolder: toplevel is the repo root, home-repo yes" "$so" eq "$(kv toplevel)/$(kv home-repo)/$(kv main-checkout)" "$st/homerepo/yes/$st/homerepo"
sout "$R" bash cwd-kind --detail "$R/sub"
ck "cwd-kind --detail accepts the dir after the flag" "$so" eq "$(printf '%s\n' "$so" | sed -n 1p)/$(kv toplevel)" "main/$R"
sout "$R" bash cwd-kind "$R/sub" --detail
ck "cwd-kind accepts --detail after the dir" "$so" eq "$(printf '%s\n' "$so" | sed -n 1p)/$(kv toplevel)" "main/$R"
sout "$st" bash cwd-kind --detail "$wk"
ck "cwd-kind --detail outside a repo: none, with - placeholders" "$so" eq "$(printf '%s\n' "$so" | tr '\n' '|')" "none|toplevel: -|main-checkout: -|home-repo: no|"
# Markers come from the config.
printf 'home_markers:\n  - MARKER.txt\n' > "$st/marker.yaml"
printf 'x\n' > "$R/MARKER.txt"
so=$(cd "$R" && senv GU_WTF_CONFIG="$st/marker.yaml" bash "$STATE" cwd-kind); src=$?
ck "cwd-kind: a configured home marker makes a repo home" "rc=$src so=$so" eq "$src:$so" "0:home"
so=$(cd "$st/homerepo" && senv GU_WTF_CONFIG="$st/marker.yaml" bash "$STATE" cwd-kind); src=$?
ck "  and the default marker no longer counts once replaced" "rc=$src so=$so" eq "$src:$so" "0:main"
rm -f "$R/MARKER.txt"
sout "$st" bash cwd-kind "$st/no-such-dir"
ck "cwd-kind of a missing folder: exit 2 with a wtf: line" "rc=$src se=$se" eq "$src:$se" "2:wtf: not a directory: $st/no-such-dir"
sout "$st" bash cwd-kind --bogus
ck "cwd-kind with an unknown option: exit 2" "rc=$src" eq "$src" 2
printf 'bogus: 1\n' > "$st/bad.yaml"
so=$(cd "$R" && senv GU_WTF_CONFIG="$st/bad.yaml" bash "$STATE" cwd-kind 2>"$st/stderr"); src=$?
ck "a bad config stops cwd-kind: exit 2 and a file:line message" "rc=$src se=$(cat "$st/stderr")" eq "$src" 2
ck "  naming the file and line" "$(cat "$st/stderr")" has "$(cat "$st/stderr")" "bad.yaml:1: unknown key 'bogus'"
so=$(cd "$R" && senv GU_WTF_CONFIG="$st/bad.yaml" bash "$STATE" fork-check free-name 2>/dev/null); src=$?
ck "a bad config stops fork-check: exit 2, not 0" "rc=$src" eq "$src" 2

# ---- usage, help, symlinks, read-only
for sh in $BASHES; do
  sout "$R" "$sh" help
  ck "help exits 0 ($sh)" "rc=$src" eq "$src" 0
  ck "  usage names the script" "$so" has "$so" "usage: wtf-state.sh fork-check <name>"
done
sout "$R" bash --help
ck "--help exits 0" "rc=$src" eq "$src" 0
sout "$R" bash bogus
ck "an unknown command exits 2" "rc=$src" eq "$src" 2
sout "$R" bash
ck "no command exits 2" "rc=$src" eq "$src" 2
mkdir -p "$st/links"
ln -s "$STATE" "$st/links/state-link"
ln -s "$st/links/state-link" "$st/links/state-link2"
for l in state-link state-link2; do
  so=$(cd "$R" && senv bash "$st/links/$l" fork-check qux 2>&1); src=$?
  ck "symlink $l finds wtf-conf.sh and naming.sh and works" "rc=$src so=$so" eq "$src" 1
done
so=$(cd "$R" && senv bash "$st/links/state-link" --help); src=$?
ck "usage names the invoked link" "$so" has "$so" "usage: state-link fork-check <name>"
# Sourcing the state script defines nothing that runs and changes no option.
out=$(senv bash -c 'before=$(set +o); . "'"$STATE"'"; after=$(set +o); [ "$before" = "$after" ] && echo same' 2>&1)
ck "sourcing wtf-state.sh prints nothing else and changes no option" "$out" eq "$out" "same"

# Read-only: on a repo with a dirty worktree and an untracked file, run every command, then
# check that no file under any git dir is newer than a marker made just before, and that refs,
# config and the index are byte for byte as before.
new_repo ro
ro="$st/ro"
printf 'tracked\n' > "$ro/t.txt"
git -C "$ro" add t.txt
gt -C "$ro" commit -q -m tracked
git -C "$ro" worktree add -q -b ro-b "$st/ro-wt"
# A tracked file with a new mtime and the same content: a plain `git status` would refresh and rewrite the index.
sleep 1; touch "$st/ro-wt/t.txt" "$ro/t.txt"
printf 'u\n' > "$st/ro-wt/untracked.txt"
printf 'u\n' > "$ro/untracked.txt"
sum_of() { (cd "$ro" && { git for-each-ref; git config -l | sort; cksum .git/index "$st/ro-wt/.git" 2>/dev/null; ls -la .git/worktrees/ro-wt; cksum .git/HEAD; ls -la .git/refs/heads; }) ; }
before_sum=$(sum_of)
touch "$st/marker"; sleep 1
for sh in $BASHES; do
  (cd "$ro" && senv "$sh" "$STATE" fork-check ro-b >/dev/null 2>&1)
  (cd "$ro" && senv "$sh" "$STATE" fork-check free-ro >/dev/null 2>&1)
  (cd "$ro" && senv "$sh" "$STATE" close-check ro-b >/dev/null 2>&1)
  (cd "$ro" && senv "$sh" "$STATE" close-check "$st/ro-wt" --into main >/dev/null 2>&1)
  (cd "$ro" && senv "$sh" "$STATE" cwd-kind --detail >/dev/null 2>&1)
  (cd "$st/ro-wt" && senv "$sh" "$STATE" cwd-kind --detail >/dev/null 2>&1)
done
newer=$(find "$ro/.git" -newer "$st/marker" 2>/dev/null)
ck "no command touched any file under the git dir" "newer: $newer" eq "$newer" ""
ck "refs, config, HEAD and the index are unchanged" "" eq "$before_sum" "$(sum_of)"

echo "skills"
SK="$PLUGIN/skills"
SKILLS="gu-wtf-plan gu-wtf-ask gu-wtf-spawn gu-wtf-close gu-wtf-implement gu-claude-statusline"
# plugins/gu holds the other skills too; the session checks cover these six files only.
SKFILES=""; for s in $SKILLS; do SKFILES="$SKFILES $SK/$s/SKILL.md"; done
GUARD_FILE="$PLUGIN/config/mode-guard.txt"
GUARD_TEXT='MODE GUARD. This session never switches itself, or any session it starts, to acceptEdits, auto or bypassPermissions unless the user has just said yes to an explicit AskUserQuestion that names the target mode. The app'"'"'s approval card is a second gate, not a replacement for that question.'

# fm_get FILE KEY: the raw value of a top-level frontmatter key (between the first two --- lines).
fm_get() {
  awk -v k="$2" '
    NR == 1 { if ($0 != "---") exit 1; next }
    $0 == "---" { exit }
    index($0, k ": ") == 1 { print substr($0, length(k) + 3); exit }
  ' "$1"
}
# fm_closed FILE: the frontmatter opens on line 1 and closes with a second --- line.
fm_closed() { [ "$(sed -n 1p "$1")" = "---" ] && [ "$(sed -n '2,$p' "$1" | grep -c '^---$')" -ge 1 ]; }
# yaml_scalar_ok VALUE: a one-line scalar that is safely quoted: either one pair of double quotes with
# no quote inside, or a plain scalar with no ": ", no " #" and no leading indicator character.
yaml_scalar_ok() {
  local v="$1"
  [ -n "$v" ] || return 1
  case "$v" in
    \"*) case "$v" in *\") ;; *) return 1 ;; esac
         local inner="${v#\"}"; inner="${inner%\"}"
         case "$inner" in *\"*) return 1 ;; esac
         return 0 ;;
    \'*|\[*|\{*|\&*|\**|\!*|\|*|\>*|\%*|\@*|\`*) return 1 ;;
  esac
  case "$v" in *": "*|*" #"*) return 1 ;; esac
  return 0
}
unquote() { local v="$1"; v="${v#\"}"; v="${v%\"}"; printf '%s' "$v"; }
# last_para_is_guard FILE: the file ends with the guard file's content verbatim, nothing after it, as its own paragraph.
last_para_is_guard() {
  local f="$1" n
  n=$(wc -c < "$GUARD_FILE" | tr -d ' ')
  [ "$(tail -c "$n" "$f")" = "$(cat "$GUARD_FILE")" ] || return 1
  [ "$(tail -c "$n" "$f" | od -An -c | tr -d ' \n')" = "$(od -An -c "$GUARD_FILE" | tr -d ' \n')" ] || return 1
  # the line before the guard line is blank (it is a paragraph of its own)
  [ -z "$(tail -n 2 "$f" | head -n 1)" ]
}
# strip_guard FILE: the file without the guard line.
strip_guard() { grep -vxF "$GUARD_TEXT" "$1"; }

echo "skills: layout and frontmatter"
for s in $SKILLS; do
  f="$SK/$s/SKILL.md"
  ck "$s: SKILL.md exists" "$f" test -f "$f"
  [ -f "$f" ] || continue
  ck "$s: frontmatter opens on line 1 and closes" "" fm_closed "$f"
  ck "$s: frontmatter name equals the directory" "'$(fm_get "$f" name)'" eq "$(fm_get "$f" name)" "$s"
  desc=$(fm_get "$f" description)
  ck "$s: description is not empty" "" test -n "$desc"
  ck "$s: description is one safely quoted YAML scalar" "$desc" yaml_scalar_ok "$desc"
  wtu=$(fm_get "$f" when_to_use)
  total=$(( ${#desc} + ${#wtu} ))
  ck "$s: description + when_to_use under 1536 characters" "$total" test "$total" -lt 1536
  hint=$(fm_get "$f" argument-hint)
  ck "$s: argument-hint is safely quoted" "$hint" yaml_scalar_ok "$hint"
  dmi=$(fm_get "$f" disable-model-invocation)
  case "$s" in
    gu-wtf-ask|gu-wtf-implement|gu-claude-statusline) ck "$s: user-driven (disable-model-invocation: true)" "'$dmi'" eq "$dmi" "true" ;;
    *)   ck "$s: model-invocable (no disable-model-invocation)" "'$dmi'" eq "$dmi" "" ;;
  esac
  # no field outside the documented set slipped in
  extra=$(awk 'NR>1 && $0=="---"{exit} NR>1 && /^[A-Za-z-]+:/{sub(/:.*/,""); print}' "$f" | grep -vxE 'name|description|argument-hint|disable-model-invocation' || true)
  ck "$s: only name, description, argument-hint, disable-model-invocation in frontmatter" "$extra" test -z "$extra"
done
if python3 -I -c 'import yaml' 2>/dev/null; then
  for s in $SKILLS; do
    ck "$s: frontmatter parses as YAML (PyYAML)" "" python3 -I -c '
import sys, yaml
t = open(sys.argv[1]).read().split("---\n")
d = yaml.safe_load(t[1])
assert isinstance(d, dict) and d["name"] == sys.argv[2] and str(d["description"]).strip()
' "$SK/$s/SKILL.md" "$s"
  done
else
  echo "  skip YAML parse (PyYAML is not installed; the scalar check above covers quoting)"
fi

echo "skills: claude plugin validate"
if command -v claude >/dev/null 2>&1; then
  vout=$(cd "$REPO" && claude plugin validate plugins/gu 2>&1); vrc=$?
  ck "claude plugin validate exits 0" "rc=$vrc" eq "$vrc" "0"
  # The CLI pinned in CI (2.1.181) does not print the "Provides:" list that newer CLIs
  # print, so the per-skill lines are required only when the list is there.
  case $vout in
    *"Provides:"*)
      for s in $SKILLS; do
        ck "claude plugin validate lists skill gu:$s" "" has "$vout" "skills: gu:$s"
      done
      ;;
    *) echo "  skip skill list (this claude CLI prints no Provides: list)" ;;
  esac
elif [ -n "${CI:-}" ]; then
  ck "claude CLI is on PATH in CI" "validate cannot be skipped when CI is set" false
else
  echo "  skip claude plugin validate (no claude CLI on PATH)"
fi

# gu-wtf-plan replaced two skills, start and plan: it answers to the phrases of both.
echo "skills: gu-wtf-plan took over start and plan"
plan="$SK/gu-wtf-plan/SKILL.md"
plan_desc=$(fm_get "$plan" description)
for ph in "/gu-wtf-plan" "new session" "name this session" "plan this" "plan then build"; do
  ck "gu-wtf-plan: the description has the trigger '$ph'" "" has "$plan_desc" "$ph"
done
ck "gu-wtf-plan does not call itself or another skill an alias" "" test -z "$(grep -i 'alias' "$plan" || true)"

echo "skills: mode guard"
ck "mode-guard.txt is exactly the one paragraph and a final newline" "" \
  eq "$(od -An -c "$GUARD_FILE" | tr -d ' \n')" "$(printf '%s\n' "$GUARD_TEXT" | od -An -c | tr -d ' \n')"
ck "mode-guard.txt is a single line" "" eq "$(wc -l < "$GUARD_FILE" | tr -d ' ')" 1
for s in gu-wtf-plan gu-wtf-ask gu-wtf-spawn gu-wtf-implement; do
  ck "$s: ends with the mode guard, verbatim, as its last paragraph" "" last_para_is_guard "$SK/$s/SKILL.md"
done
for s in gu-wtf-plan gu-wtf-ask gu-wtf-spawn gu-wtf-implement; do
  ck "$s: tells Claude to append the guard to every brief" "" grep -q 'MODE GUARD paragraph' "$SK/$s/SKILL.md"
  ck "$s: starts children with permission_mode \"default\"" "" grep -q 'permission_mode: "default"' "$SK/$s/SKILL.md"
done
for s in $SKILLS; do
  hits=$(strip_guard "$SK/$s/SKILL.md" | grep -nE 'acceptEdits|bypassPermissions|(^|[^A-Za-z-])auto([^A-Za-z-]|$)' || true)
  ck "$s: no elevated permission mode outside the guard text" "$hits" test -z "$hits"
done
# The session skills' rules are the last section of libexec/CONVENTIONS.md.
SESSION_CONV="$T/session-conventions.md"
awk '/^## Session skills$/ { f = 1 } f' "$PLUGIN/libexec/CONVENTIONS.md" > "$SESSION_CONV"
ck "CONVENTIONS.md has a Session skills section" "" test -s "$SESSION_CONV"
ck "every session skill points at that section" "" eq "$(grep -lF 'Session skills" section of `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`' $SKFILES | wc -l | tr -d ' ')" 6
ck "the Session skills section has no elevated permission mode" "" \
  test -z "$(grep -nE 'acceptEdits|bypassPermissions|(^|[^A-Za-z-])auto([^A-Za-z-]|$)' "$SESSION_CONV" || true)"

echo "skills: scripts the skills name"
for s in $SKILLS; do
  names=$(grep -oE 'scripts/[A-Za-z0-9._-]+' "$SK/$s/SKILL.md" | sed 's#^scripts/##' | sort -u)
  for n in $names; do
    ck "$s: scripts/$n exists" "plugins/gu/scripts/$n" test -f "$PLUGIN/scripts/$n"
  done
done
for sub in fork-check close-check cwd-kind; do
  ck "wtf-state.sh subcommand $sub is named by a skill" "" grep -rq -- "wtf-state.sh\" $sub" "$SK"
done
bad_sub=$(grep -rhoE 'wtf-state\.sh" [a-z-]+' "$SK" | sed 's/.*" //' | sort -u | grep -vxE 'fork-check|close-check|cwd-kind' || true)
ck "skills call only the documented wtf-state.sh subcommands" "$bad_sub" test -z "$bad_sub"
bad_nm=$(grep -rhoE 'naming\.sh" [a-z-]+' "$SK" | sed 's/.*" //' | sort -u | grep -vxE 'slug|check' || true)
ck "skills call only the documented naming.sh subcommands" "$bad_nm" test -z "$bad_nm"

echo "skills: quoting of \${CLAUDE_PLUGIN_ROOT} in commands"
for f in $SKFILES "$SESSION_CONV"; do
  rel="${f#$PLUGIN/}"
  total=$(grep -o '\${CLAUDE_PLUGIN_ROOT}/scripts/' "$f" | wc -l | tr -d ' ')
  good=$(grep -oE '"\$\{CLAUDE_PLUGIN_ROOT\}/scripts/[A-Za-z0-9._-]+"' "$f" | wc -l | tr -d ' ')
  ck "$rel: every \${CLAUDE_PLUGIN_ROOT}/scripts/ use is a double-quoted path ($good of $total)" "" eq "$good" "$total"
done

echo "skills: wording and hygiene"
for s in $SKILLS; do
  ck "$s: never contains the legacy start phrase" "" test -z "$(grep -il 'move out' "$SK/$s/SKILL.md" || true)"
done
ck "no skill or plugin doc contains the legacy start phrase" "" test -z "$(grep -rli 'move out' "$SK" "$SESSION_CONV" || true)"
ck "gu-wtf-plan accepts the legacy phrase from a config file, never inline" "" grep -q 'legacy-start-phrase.txt' "$SK/gu-wtf-plan/SKILL.md"
ck "gu-wtf-plan never asks whether to leave plan mode" "" grep -q 'Never ask whether to leave plan mode' "$SK/gu-wtf-plan/SKILL.md"
for ph in "start building" "build it" "go build" "exit plan mode" "go ahead"; do
  ck "gu-wtf-plan lists the start phrase '$ph'" "" grep -qF "\`$ph\`" "$SK/gu-wtf-plan/SKILL.md"
done
ck "gu-wtf-plan asks the exact name question" "" grep -qF 'What would you like to name this claude session?' "$SK/gu-wtf-plan/SKILL.md"
# Home repos may use a worktree or a branch in place (step 5b): the skill asks, the docs agree.
ck "gu-wtf-plan asks where a home repo builds" "" grep -qF 'Where should this session build?' "$SK/gu-wtf-plan/SKILL.md"
ck "gu-wtf-plan offers both a worktree and a branch in place for a home repo" "" \
  sh -c 'grep -qF "Branch in place" "$1" && grep -qF "\`Worktree\`" "$1"' _ "$SK/gu-wtf-plan/SKILL.md"
ck "gu-wtf-plan says a branch in place needs a clean tree on the default branch" "" grep -qF 'A branch in place' "$SK/gu-wtf-plan/SKILL.md"
ck "no skill, hook, config or doc says a home repo never gets a worktree" "" \
  test -z "$(grep -niE 'never (gets )?a worktree|not worktrees|home repos use short-lived' "$SK/gu-wtf-plan/SKILL.md" "$PLUGIN/hooks/session-start.sh" "$PLUGIN/config/wtf.yaml" "$PLUGIN/README.md" "$REPO/docs/wtf.md" || true)"
ck "gu-wtf-plan and gu-wtf-ask cut children from the parent's branch tip (source_branch)" "" \
  sh -c 'grep -q "source_branch: <the parent" "$1" && grep -q "source_branch: <the parent" "$2"' sh "$SK/gu-wtf-plan/SKILL.md" "$SK/gu-wtf-ask/SKILL.md"
ck "gu-wtf-spawn uses no source_branch" "" grep -qF 'NO `source_branch`' "$SK/gu-wtf-spawn/SKILL.md"
ck "gu-wtf-close removes a worktree without --force" "" grep -qF 'never `--force`' "$SK/gu-wtf-close/SKILL.md"
ck "gu-wtf-close names gh pr list --head with headRefOid" "" grep -qF -- '--json number,state,mergedAt,headRefOid' "$SK/gu-wtf-close/SKILL.md"
ck "gu-wtf-close takes branch and path from get_session" "" grep -q 'get_session' "$SK/gu-wtf-close/SKILL.md"
pers=$(grep -rnE '/Users/|/home/[A-Za-z]|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z]{2,}' $SKFILES "$SESSION_CONV" "$PLUGIN/config/mode-guard.txt" || true)
ck "no personal path or email in the skills, CONVENTIONS.md or mode-guard.txt" "$pers" test -z "$pers"

echo "setup.sh"

# --- fixtures: a fake `claude` on PATH, and a fixture checkout --------------
# The fake keeps its state in $FAKE (marketplace record, installed plugins) and
# logs every call's argv. `plugin list --available` gives gu no version, as the
# real CLI does for relative-path sources, so setup.sh must read it from the
# plugin.json under the marketplace. setup.yaml lists gu-wtf as a legacy plugin.
SU="$T/setup"
SU_BIN="$SU/bin"; SU_HOME="$SU/home"; FAKE="$SU/fake"; CK="$SU/checkout"
LOG="$FAKE/log"
mkdir -p "$SU_BIN" "$SU_HOME"
cat > "$SU_BIN/claude" <<'FAKEEOF'
#!/usr/bin/env bash
# Fake claude for setup.sh tests. FAKE_DIR holds state; FAKE_FAIL lists calls to fail.
F="$FAKE_DIR"; printf '%s\n' "$*" >> "$F/log"
failing() { case " ${FAKE_FAIL:-} " in *" $1 "*) echo "fake: $1 failed on purpose" >&2; exit 1 ;; esac; }
ckver() { sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$F/checkout/plugins/$1/.claude-plugin/plugin.json"; }
[ "$1" = plugin ] || exit 64
shift
case "$1 ${2:-}" in
  "marketplace list")
    # $F/mp is this marketplace (good-utils); $F/mp_old is one added under the old name, gu.
    entry() {
      IFS='|' read -r kind detail < "$2"
      case "$kind" in
        directory) printf '{"name":"%s","source":"directory","path":"%s","installLocation":"%s"}' "$1" "$detail" "$detail" ;;
        git)       printf '{"name":"%s","source":"git","url":"%s","installLocation":"%s"}' "$1" "$detail" "$F/checkout" ;;
        *)         printf '{"name":"%s","source":"github","repo":"%s","installLocation":"%s"}' "$1" "$detail" "$F/checkout" ;;
      esac
    }
    printf '[{"name":"other","source":"github","repo":"x/y","installLocation":"/x"}'
    [ ! -f "$F/mp" ] || { printf ','; entry good-utils "$F/mp"; }
    [ ! -f "$F/mp_old" ] || { printf ','; entry gu "$F/mp_old"; }
    echo ']'
    exit 0 ;;
  "marketplace add")
    failing marketplace-add
    case "$3" in /*) echo "directory|$3" > "$F/mp" ;; *) echo "github|$3" > "$F/mp" ;; esac
    echo "added"; exit 0 ;;
  "marketplace update") failing marketplace-update; echo "updated"; exit 0 ;;
  "marketplace remove")
    failing marketplace-remove
    case "$3" in gu) rm -f "$F/mp_old" ;; *) rm -f "$F/mp" ;; esac
    # The real CLI may or may not drop the plugins of a removed marketplace; FAKE_RM_KEEPS=1 keeps them.
    if [ -z "${FAKE_RM_KEEPS:-}" ] && [ -f "$F/plugins" ]; then
      grep -v "@$3 " "$F/plugins" > "$F/plugins.new"; mv "$F/plugins.new" "$F/plugins"
    fi
    echo "removed"; exit 0 ;;
esac
case "$1" in
  list)
    if [ "${2:-}" = "--available" ]; then
      printf '{"installed":[],"available":[{"pluginId":"gu@good-utils","name":"gu","marketplaceName":"good-utils","source":"./plugins/gu"},{"pluginId":"gu@elsewhere","name":"gu","version":"9.9.9"}]}\n'
      exit 0
    fi
    printf '[{"id":"cc-plugin-x@builtin","version":"unknown","scope":"user"}'
    printf ',{"id":"gu@elsewhere","version":"5.0.0","scope":"user"}'
    printf ',{"id":"gu-wtf@good-utils","version":"7.7.7","scope":"project"}'
    if [ -f "$F/plugins" ]; then
      while read -r id ver; do [ -n "$id" ] && printf ',{"id":"%s","version":"%s","scope":"user","enabled":true}' "$id" "$ver"; done < "$F/plugins"
    fi
    echo ']'; exit 0 ;;
  install)
    failing "install:$2"
    echo "$2 $(ckver "${2%@*}")" >> "$F/plugins"; echo "installed $2"; exit 0 ;;
  update)
    failing "update:$2"
    grep -q "^$2 " "$F/plugins" 2>/dev/null || { echo "not installed" >&2; exit 1; }
    sed "s|^$2 .*|$2 $(ckver "${2%@*}")|" "$F/plugins" > "$F/plugins.new" && mv "$F/plugins.new" "$F/plugins"
    echo "updated $2"; exit 0 ;;
  uninstall)
    failing "uninstall:$2"
    grep -v "^$2 " "$F/plugins" > "$F/plugins.new"; mv "$F/plugins.new" "$F/plugins"; echo "gone $2"; exit 0 ;;
esac
exit 64
FAKEEOF
chmod +x "$SU_BIN/claude"

# su_reset CAT_GU: a fresh fixture checkout and empty fake state. The checkout
# holds a copy of setup.sh, setup.yaml and the YAML parser, a marketplace.json
# listing gu, and its plugin.json.
su_reset() {
  rm -rf "$FAKE" "$CK"; mkdir -p "$FAKE" "$CK/.claude-plugin" "$CK/plugins/gu/.claude-plugin" "$CK/lib"
  cp "$REPO/setup.sh" "$CK/setup.sh"; chmod +x "$CK/setup.sh"
  cp "$REPO/setup.yaml" "$CK/setup.yaml"; cp "$REPO/lib/yaml-subset.bash" "$CK/lib/yaml-subset.bash"
  cat > "$CK/.claude-plugin/marketplace.json" <<'MPEOF'
{"name":"good-utils","owner":{"name":"Test Owner"},"plugins":[
 {"name":"gu","source":"./plugins/gu","description":"first"}]}
MPEOF
  su_cat "$1"
  ln -s "$CK" "$FAKE/checkout"
  : > "$LOG"
}
# su_cat GU: set the version the catalog (plugin.json) holds.
su_cat() { printf '{"name":"gu","version":"%s"}\n' "$1" > "$CK/plugins/gu/.claude-plugin/plugin.json"; }
# su_have SOURCE: the marketplace is already added: checkout, github, or a path/slug as "kind|detail".
su_have() {
  case "$1" in
    checkout) echo "directory|$(cd "$CK" && pwd -P)" > "$FAKE/mp" ;;
    github)   echo "github|amit-varde/good-utils" > "$FAKE/mp" ;;
    *)        echo "$1" > "$FAKE/mp" ;;
  esac
}
# su_inst GU [LEGACY]: gu is installed at this version (empty = absent), and the
# legacy gu-wtf too when a second version is given.
su_inst() {
  : > "$FAKE/plugins"
  [ -z "$1" ] || echo "gu@good-utils $1" >> "$FAKE/plugins"
  [ -z "${2:-}" ] || echo "gu-wtf@good-utils $2" >> "$FAKE/plugins"
}
# su_run [ANSWER] -- ARGS: run the fixture's setup.sh under $SH; set OUT (stdout and stderr) and RC.
su_run() {
  local answer=""
  if [ "$1" != "--" ]; then answer="$1"; shift; fi
  shift
  : > "$LOG"
  OUT=$(env HOME="$SU_HOME" PATH="$SU_BIN:$PATH" FAKE_DIR="$FAKE" FAKE_FAIL="${FAIL:-}" FAKE_RM_KEEPS="${RM_KEEPS:-}" \
        ${answer:+GU_SETUP_ANSWER="$answer"} GU_SETUP_UID="${UID_FAKE:-}" \
        "$SH" "$CK/setup.sh" "$@" 2>&1 </dev/null); RC=$?
}
# Calls that change something, from the log.
su_muts() { grep -E '^plugin (marketplace (add|update|remove)|install|update|uninstall)' "$LOG"; }
su_nomut() { ! su_muts >/dev/null; }
su_called() { grep -qxF "$1" "$LOG"; }
su_count() { grep -cE "$1" "$LOG"; }
su_version() { awk -v k="$1" '$1 == k { print $2 }' "$FAKE/plugins"; }

for SH in $BASHES; do
  P="$SH"
  echo "  [$SH]"

  # fresh machine: marketplace added from the checkout, every listed plugin installed
  su_reset 0.1.0; FAIL=""; UID_FAKE=""
  su_run -- ; ck "$P fresh: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P fresh: marketplace added from the checkout, user scope" "$(cat "$LOG")" su_called "plugin marketplace add $(cd "$CK" && pwd -P) --scope user"
  ck "$P fresh: gu installed at user scope" "$(cat "$LOG")" su_called "plugin install gu@good-utils --scope user"
  ck "$P fresh: tells the user to restart" "$OUT" has "$OUT" "Restart your Claude Code sessions"
  ck "$P fresh: gu is in the fake state at the catalog version" "$(cat "$FAKE/plugins")" eq "$(su_version gu@good-utils)" "0.1.0"

  # rerun with equal versions: up to date, no mutating call
  su_run -- ; ck "$P rerun: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P rerun: says up to date" "$OUT" has "$OUT" "gu@good-utils: installed 0.1.0, up to date"
  ck "$P rerun: no mutating call" "$(su_muts)" su_nomut
  ck "$P rerun: says git pull for a checkout source" "$OUT" has "$OUT" "run git pull in "
  ck "$P rerun: does not run marketplace update for a checkout" "$(su_muts)" eq "$(su_count 'marketplace update')" 0
  ck "$P rerun: no restart message when nothing changed" "$OUT" eq "${OUT#*Restart your Claude Code sessions}" "$OUT"
  ck "$P rerun: a project-scope gu-wtf entry is not read as installed" "$OUT" eq "${OUT#*gu-wtf@good-utils}" "$OUT"

  # an older installed version: offered; yes upgrades, no leaves, no terminal reports only
  su_cat 0.2.0
  su_run no --; ck "$P older, answer no: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P older, answer no: names the pending command" "$OUT" has "$OUT" "claude plugin update gu@good-utils --scope user"
  ck "$P older, answer no: nothing changed" "$(su_muts)" su_nomut
  ck "$P older, answer no: installed version still 0.1.0" "$(su_version gu@good-utils)" eq "$(su_version gu@good-utils)" 0.1.0
  su_run -- ; ck "$P older, no terminal and no flag: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P older, no terminal and no flag: only prints the command" "$OUT" has "$OUT" "claude plugin update gu@good-utils --scope user"
  ck "$P older, no terminal and no flag: runs nothing" "$(su_muts)" su_nomut
  ck "$P older, no terminal and no flag: says why" "$OUT" has "$OUT" "no terminal"
  su_run yes --; ck "$P older, answer yes: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P older, answer yes: upgrades gu only" "$(su_muts)" eq "$(su_muts)" "plugin update gu@good-utils --scope user"
  ck "$P older, answer yes: installed is now 0.2.0" "$(su_version gu@good-utils)" eq "$(su_version gu@good-utils)" 0.2.0
  ck "$P older, answer yes: restart message" "$OUT" has "$OUT" "Restart your Claude Code sessions"

  # --upgrade asks nothing; --no-upgrade stays silent
  su_cat 0.3.0
  su_run no -- --upgrade; ck "$P --upgrade: upgrades gu without asking (even with answer no)" "$(su_muts)" eq "$(su_muts | sort | tr '\n' ' ')" "plugin update gu@good-utils --scope user "
  su_cat 0.4.0
  su_run yes -- --no-upgrade; ck "$P --no-upgrade: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P --no-upgrade: runs nothing" "$(su_muts)" su_nomut
  ck "$P --no-upgrade: never mentions an upgrade" "$OUT" eq "${OUT#*pgrade}" "$OUT"
  ck "$P --no-upgrade: says no git pull hint either" "$OUT" eq "${OUT#*git pull}" "$OUT"
  su_cat 0.5.0
  su_run -- -f; ck "$P -f upgrades like --upgrade" "$(su_muts)" eq "$(su_count 'plugin update')" 1
  ck "$P --upgrade and --no-upgrade together: exit 2" "" eq "$(su_run -- --upgrade --no-upgrade; echo $RC)" 2

  # installed NEWER than the catalog: reported as differs, never upgraded
  su_inst 9.0.0; su_cat 0.5.0
  su_run -- --upgrade; ck "$P newer installed: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P newer installed: reported as differs" "$OUT" has "$OUT" "gu@good-utils: installed 9.0.0, catalog 0.5.0: differs"
  ck "$P newer installed: not updated, even with --upgrade" "$(su_muts)" su_nomut
  ck "$P newer installed: version untouched" "$(su_version gu@good-utils)" eq "$(su_version gu@good-utils)" 9.0.0

  # a version that cannot be ordered (not plain dotted integers) is offered
  su_inst 0.5.0-rc1
  su_run -- ; ck "$P unorderable version: offered" "$OUT" has "$OUT" "claude plugin update gu@good-utils --scope user"

  # a marketplace from a different source: report both, change nothing, exit 1
  su_reset 0.1.0; su_have "github|someone/else"; su_inst 0.1.0
  su_run -- --upgrade; ck "$P other source: exit 1" "rc=$RC" eq "$RC" 1
  ck "$P other source: names both sources" "$OUT" has "$OUT" "someone/else"
  ck "$P other source: names this checkout" "$OUT" has "$OUT" "this checkout"
  ck "$P other source: changed nothing" "$(su_muts)" su_nomut
  su_reset 0.1.0; su_have "directory|/nowhere/else"; su_run -- ; ck "$P other checkout: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  su_run -- --uninstall; ck "$P other source with --uninstall: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1

  # the swap of a different source: both shown with the two commands, one question, then
  # remove, add, and the plugins are read again (whatever the CLI does to them on remove)
  CKP="$(cd "$CK" && pwd -P)"
  su_reset 0.1.0; su_have github; su_inst 0.1.0
  su_run -- --replace-source; ck "$P swap, --replace-source: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P swap: shows both sources and the two commands first" "$OUT" has "$OUT" "Swapping runs:"
  ck "$P swap: remove, then add from the checkout's full path, then install again" "$(su_muts | tr '\n' '|')" eq "$(su_muts | tr '\n' '|')" "plugin marketplace remove good-utils|plugin marketplace add $CKP --scope user|plugin install gu@good-utils --scope user|"
  ck "$P swap: the marketplace is now the checkout" "$(cat "$FAKE/mp")" eq "$(cat "$FAKE/mp")" "directory|$CKP"
  ck "$P swap: says to restart" "$OUT" has "$OUT" "Restart your Claude Code sessions"
  su_reset 0.1.0; su_have github; su_inst 0.1.0; RM_KEEPS=1
  su_run -- --replace-source; ck "$P swap, the CLI keeps the plugins: no reinstall" "$(su_muts | tr '\n' '|')" eq "$(su_muts | tr '\n' '|')" "plugin marketplace remove good-utils|plugin marketplace add $CKP --scope user|"
  RM_KEEPS=""
  su_reset 0.1.0; su_have github; su_inst 0.1.0
  su_run yes --; ck "$P swap, answer yes: swapped, exit 0" "rc=$RC $(cat "$FAKE/mp")" eq "$RC $(cat "$FAKE/mp")" "0 directory|$CKP"
  su_reset 0.1.0; su_have github; su_inst 0.1.0
  su_run no --; ck "$P swap, answer no: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  ck "$P swap, answer no: says how to work with what is added" "$OUT" has "$OUT" "setup.sh --from github"
  su_run --; ck "$P swap, no terminal and no answer: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  ck "$P swap, no terminal: names --replace-source" "$OUT" has "$OUT" "setup.sh --replace-source"
  su_run -- -f --upgrade; ck "$P swap: -f and --upgrade do not answer it (exit 1, nothing changed)" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  su_run -- -n --replace-source; ck "$P swap, dry run: exit 0, nothing run" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 0
  ck "$P swap, dry run: says nothing is asked or run" "$OUT" has "$OUT" "[dry-run] nothing is asked or run"
  su_reset 0.1.0; su_have checkout; su_inst 0.1.0
  su_run -- --from github --replace-source; ck "$P swap checkout to github: adds the GitHub repository" "$(cat "$LOG")" su_called "plugin marketplace add amit-varde/good-utils --scope user"
  su_reset 0.1.0; su_have github; su_inst 0.1.0
  FAIL="marketplace-remove"; su_run -- --replace-source; FAIL=""
  ck "$P swap, a failed remove: exit 1, no add" "rc=$RC $(su_count 'marketplace add')" eq "$RC $(su_count 'marketplace add')" "1 0"
  ck "$P swap, a failed remove: says nothing was swapped" "$OUT" has "$OUT" "nothing was swapped"
  su_reset 0.1.0; su_have github; su_inst 0.1.0
  FAIL="marketplace-add"; su_run -- --replace-source; FAIL=""
  ck "$P swap, a failed add: exit 1" "rc=$RC" eq "$RC" 1
  ck "$P swap, a failed add: prints the command that gets the old source back" "$OUT" has "$OUT" "claude plugin marketplace add amit-varde/good-utils --scope user"
  su_run -- --uninstall --replace-source; ck "$P --uninstall --replace-source: exit 2" "rc=$RC" eq "$RC" 2

  # setup.yaml legacy_plugins: a leftover gu-wtf is offered for removal in the one question
  su_reset 0.1.0; su_have checkout; su_inst 0.1.0 0.1.0
  su_run no --; ck "$P legacy: exit 0, answer no" "rc=$RC $OUT" eq "$RC" 0
  ck "$P legacy: says it is no longer shipped" "$OUT" has "$OUT" "gu-wtf@good-utils: installed 0.1.0, no longer shipped"
  ck "$P legacy: names the uninstall command" "$OUT" has "$OUT" "claude plugin uninstall gu-wtf@good-utils --scope user"
  ck "$P legacy, answer no: left installed, nothing run" "$(su_muts)" su_nomut
  ck "$P legacy, answer no: says so" "$OUT" has "$OUT" "Leftover plugins left installed."
  su_run yes --; ck "$P legacy, answer yes: uninstalls only gu-wtf" "$(su_muts)" eq "$(su_muts)" "plugin uninstall gu-wtf@good-utils --scope user"
  ck "$P legacy, answer yes: it is gone from the fake state" "$(cat "$FAKE/plugins")" eq "$(su_version gu-wtf@good-utils)" ""
  ck "$P legacy, answer yes: gu is still installed" "$(su_version gu@good-utils)" eq "$(su_version gu@good-utils)" 0.1.0
  su_inst 0.1.0 0.1.0; su_run --; ck "$P legacy, no terminal: reported, nothing run" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 0
  su_run -- --upgrade; ck "$P legacy, --upgrade: removed without asking" "$(su_muts)" eq "$(su_muts)" "plugin uninstall gu-wtf@good-utils --scope user"
  su_inst 0.1.0 0.1.0; su_run yes -- --no-upgrade; ck "$P legacy, --no-upgrade: left installed, nothing run" "$(su_muts)" su_nomut
  ck "$P legacy, --no-upgrade: says it is left, and why it matters" "$OUT" has "$OUT" "left installed (--no-upgrade)"
  su_inst 0.1.0 0.1.0; su_run yes -- --only gu; ck "$P legacy, --only: not touched" "$(su_muts)" su_nomut
  su_inst 0.1.0 0.1.0; FAIL="uninstall:gu-wtf@good-utils"; su_run -- --upgrade; FAIL=""; ck "$P legacy, a failed uninstall: exit 1" "rc=$RC" eq "$RC" 1
  su_inst 0.1.0 0.1.0; su_run -- --uninstall
  ck "$P legacy, --uninstall: gu, then gu-wtf, then the marketplace" "$(su_muts | tr '\n' '|')" eq "$(su_muts | tr '\n' '|')" "plugin uninstall gu@good-utils --scope user|plugin uninstall gu-wtf@good-utils --scope user|plugin marketplace remove good-utils|"
  su_have checkout; su_inst 0.1.0; su_run yes --; ck "$P legacy: a project-scope gu-wtf is never removed" "$(su_muts)" su_nomut

  # setup.yaml legacy_marketplaces: an install under the old name gu is moved
  CKP="$(cd "$CK" && pwd -P)"
  export CLAUDE_CONFIG_DIR="$SU/cfg"; DATA="$SU/cfg/plugins/data"
  su_old() { su_reset 0.1.0; rm -rf "$SU/cfg"; echo "${1:-directory|$CKP}" > "$FAKE/mp_old"; printf 'gu@gu 0.1.0\ngu-wtf@gu 0.1.0\n' > "$FAKE/plugins"; }
  MOVE="plugin uninstall gu@gu --scope user|plugin uninstall gu-wtf@gu --scope user|plugin marketplace remove gu|plugin marketplace add $CKP --scope user|plugin install gu@good-utils --scope user|"
  su_old; mkdir -p "$DATA/gu-gu"; echo 'max_fan_out: 2' > "$DATA/gu-gu/wtf.yaml"
  su_run -- --upgrade; ck "$P rename, --upgrade: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P rename: uninstalls the old ids, removes gu, adds, installs" "$(su_muts | tr '\n' '|')" eq "$(su_muts | tr '\n' '|')" "$MOVE"
  ck "$P rename: the old marketplace is gone" "" test ! -e "$FAKE/mp_old"
  ck "$P rename: the user's wtf.yaml follows the new name" "$OUT" grep -qx 'max_fan_out: 2' "$DATA/gu-good-utils/wtf.yaml"
  su_run -- --upgrade; ck "$P rename, again: exit 0, nothing to move" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 0
  su_old; mkdir -p "$DATA/gu-gu" "$DATA/gu-good-utils"; echo old > "$DATA/gu-gu/wtf.yaml"; echo new > "$DATA/gu-good-utils/wtf.yaml"
  su_run yes --; ck "$P rename, answer yes: moved" "rc=$RC $(su_muts | tr '\n' '|')" eq "$RC $(su_muts | tr '\n' '|')" "0 $MOVE"
  ck "$P rename: an existing wtf.yaml is not overwritten" "$OUT" grep -qx new "$DATA/gu-good-utils/wtf.yaml"
  su_old; su_run --; ck "$P rename, no terminal: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  ck "$P rename, no terminal: names the commands" "$OUT" has "$OUT" "claude plugin marketplace remove gu"
  su_run no --; ck "$P rename, answer no: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  su_run yes -- --no-upgrade; ck "$P rename, --no-upgrade: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  su_run -- -n; ck "$P rename, dry run: exit 0, nothing run" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 0
  ck "$P rename, dry run: prints the removal" "$OUT" has "$OUT" "[dry-run] claude plugin marketplace remove gu"
  su_old "github|amit-varde/good-utils"
  su_run -- --upgrade; ck "$P rename, another source: --upgrade does not move it" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  su_run -- --replace-source; ck "$P rename, another source, --replace-source: moved to this checkout" "rc=$RC $(su_muts | tr '\n' '|')" eq "$RC $(su_muts | tr '\n' '|')" "0 $MOVE"
  su_old "github|someone/else"
  su_run -- --upgrade; ck "$P a gu marketplace that is not good-utils: left alone, exit 0" "rc=$RC $(cat "$FAKE/mp_old")" eq "$RC $(cat "$FAKE/mp_old")" "0 github|someone/else"
  ck "$P a gu marketplace that is not good-utils: nothing of it uninstalled" "$(su_muts)" eq "$(su_count 'uninstall|marketplace remove')" 0
  su_old; FAIL="uninstall:gu@gu"; su_run -- --upgrade; FAIL=""
  ck "$P rename, a failed uninstall: exit 1, gu kept, nothing added" "rc=$RC $(su_count 'marketplace (remove|add)')" eq "$RC $(su_count 'marketplace (remove|add)')" "1 0"
  su_run -- --upgrade; ck "$P rename, run again after the failure: finishes" "rc=$RC $(su_version gu@good-utils)" eq "$RC $(su_version gu@good-utils)" "0 0.1.0"
  su_old; FAIL="marketplace-add"; su_run -- --upgrade; FAIL=""
  ck "$P rename, a failed add: exit 1" "rc=$RC" eq "$RC" 1
  su_run -- --upgrade; ck "$P rename, run again after a failed add: finishes" "rc=$RC $(su_version gu@good-utils)" eq "$RC $(su_version gu@good-utils)" "0 0.1.0"
  su_old; su_run -- --uninstall
  ck "$P rename, --uninstall: removes what is under the old name" "rc=$RC $(su_muts | tr '\n' '|')" eq "$RC $(su_muts | tr '\n' '|')" "0 plugin uninstall gu@gu --scope user|plugin uninstall gu-wtf@gu --scope user|plugin marketplace remove gu|"
  su_reset 0.1.0; printf 'legacy_marketplaces:\n  - good-utils\n' > "$CK/setup.yaml"
  su_run --; ck "$P setup.yaml names the current marketplace: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  unset CLAUDE_CONFIG_DIR

  # setup.yaml is read strictly: nothing changes when it is wrong
  su_reset 0.1.0; printf 'legacy_plugins:\n  - gu\n' > "$CK/setup.yaml"
  su_run --; ck "$P setup.yaml names a listed plugin: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  ck "$P setup.yaml names a listed plugin: says which" "$OUT" has "$OUT" "legacy_plugins names gu"
  printf 'bogus: 1\n' > "$CK/setup.yaml"; su_run --; ck "$P setup.yaml unknown key: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  printf 'legacy_plugins:\n  - "bad name!"\n' > "$CK/setup.yaml"; su_run --; ck "$P setup.yaml bad plugin name: exit 1" "rc=$RC" eq "$RC" 1
  printf 'legacy_plugins: [x]\n' > "$CK/setup.yaml"; su_run --; ck "$P setup.yaml outside the YAML subset: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  rm -f "$CK/setup.yaml"; su_run --; ck "$P no setup.yaml: exit 1, nothing changed" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 1
  ck "$P no setup.yaml: says so" "$OUT" has "$OUT" "no setup.yaml next to setup.sh"

  # a GitHub source: matches --from github (also as an https git URL); offers marketplace update
  su_reset 0.1.0; su_have github; su_inst 0.1.0
  su_run no -- --from github; ck "$P github: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P github: offers marketplace update" "$OUT" has "$OUT" "claude plugin marketplace update good-utils"
  ck "$P github: answer no runs nothing" "$(su_muts)" su_nomut
  su_run yes -- --from github; ck "$P github, yes: runs marketplace update" "$(su_muts)" eq "$(su_muts)" "plugin marketplace update good-utils"
  su_have "git|https://github.com/amit-varde/good-utils.git"
  su_run no -- --from github; ck "$P github as a https git URL: accepted as the same source" "rc=$RC $OUT" eq "$RC" 0
  su_run -- ; ck "$P github source, checkout run: exit 1 (different source)" "rc=$RC" eq "$RC" 1
  su_reset 0.1.0
  su_run -- --from github; ck "$P --from github fresh: adds amit-varde/good-utils" "$(cat "$LOG")" su_called "plugin marketplace add amit-varde/good-utils --scope user"
  # github: a refresh changes the catalog, then only the plugins that still differ are updated
  su_reset 0.1.0; su_have github; su_inst 0.1.0
  su_run -- --from github --upgrade; ck "$P github --upgrade: refreshes, then finds both current" "$(su_muts)" eq "$(su_muts)" "plugin marketplace update good-utils"
  ck "$P github --upgrade: says every plugin matches" "$OUT" has "$OUT" "every plugin matches the catalog"

  # --only
  su_reset 0.1.0
  su_run -- --only gu; ck "$P --only: installs just that plugin" "$(su_muts)" eq "$(su_muts | grep -c 'plugin install')" 1
  ck "$P --only: it is gu" "$(cat "$LOG")" su_called "plugin install gu@good-utils --scope user"
  su_run -- --only gu-wtf; ck "$P --only a legacy plugin: exit 2 (it is not in the marketplace)" "rc=$RC" eq "$RC" 2
  su_run -- --only nope; ck "$P --only unknown plugin: exit 2" "rc=$RC $OUT" eq "$RC" 2
  su_run -- --only; ck "$P --only without a value: exit 2" "rc=$RC" eq "$RC" 2
  su_run -- --only=gu --only gu; ck "$P --only twice and --only=NAME: exit 0" "rc=$RC $OUT" eq "$RC" 0

  # --uninstall
  su_reset 0.1.0; su_have checkout; su_inst 0.1.0
  su_run -- --uninstall; ck "$P --uninstall: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P --uninstall: uninstalls gu, then removes the marketplace" "$(su_muts)" eq "$(su_muts | tr '\n' '|')" "plugin uninstall gu@good-utils --scope user|plugin marketplace remove good-utils|"
  su_run -- --uninstall; ck "$P --uninstall again: exit 0, nothing left to do" "rc=$RC $(su_muts)" eq "$RC$(su_muts)" 0
  su_have checkout; su_inst 0.1.0
  su_run -- --uninstall --only gu; ck "$P --uninstall --only: removes that plugin, keeps the marketplace" "$(su_muts)" eq "$(su_muts)" "plugin uninstall gu@good-utils --scope user"
  su_run -- --uninstall --upgrade; ck "$P --uninstall --upgrade: exit 2" "rc=$RC" eq "$RC" 2
  su_have checkout; su_inst 0.1.0; FAIL="uninstall:gu@good-utils"
  su_run -- --uninstall; ck "$P --uninstall with a failure: exit 1, marketplace kept" "rc=$RC $(su_muts)" eq "$RC $(su_count 'marketplace remove')" "1 0"
  FAIL=""

  # --dry-run: every command printed, none that changes anything run
  su_reset 0.1.0
  su_run -- -n; ck "$P dry run, fresh: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$P dry run, fresh: prints marketplace add" "$OUT" has "$OUT" "claude plugin marketplace add "
  ck "$P dry run, fresh: prints the install" "$OUT" has "$OUT" "[dry-run] claude plugin install gu@good-utils --scope user"
  ck "$P dry run, fresh: runs no mutating call" "$(su_muts)" su_nomut
  ck "$P dry run, fresh: no restart message" "$OUT" eq "${OUT#*Restart your Claude}" "$OUT"
  su_cat 0.2.0; su_have checkout; su_inst 0.1.0
  su_run -- --dry-run --upgrade; ck "$P dry run, upgrade: prints both updates" "$OUT" has "$OUT" "[dry-run] claude plugin update gu@good-utils --scope user"
  ck "$P dry run, upgrade: runs none" "$(su_muts)" su_nomut
  su_run -- --dry-run; ck "$P dry run, no flag: lists the upgrades and runs none" "$(su_muts)" su_nomut
  su_run -- --dry-run --uninstall; ck "$P dry run, uninstall: runs none and prints them" "$OUT" has "$OUT" "[dry-run] claude plugin marketplace remove good-utils"
  ck "$P dry run, uninstall: runs none" "$(su_muts)" su_nomut

  # one failing plugin does not stop the rest; exit 1
  su_reset 0.1.0; FAIL="install:gu@good-utils"
  su_run -- ; ck "$P a failed install: exit 1" "rc=$RC" eq "$RC" 1
  ck "$P a failed install: prints the command and the output" "$OUT" has "$OUT" "fake: install:gu@good-utils failed on purpose"
  FAIL="marketplace-add"; su_reset 0.1.0
  su_run -- ; ck "$P a failed marketplace add: exit 1" "rc=$RC" eq "$RC" 1
  ck "$P a failed marketplace add: no plugin call" "$(cat "$LOG")" eq "$(su_count 'plugin install')" 0
  FAIL="update:gu@good-utils"; su_reset 0.1.0; su_have checkout; su_inst 0.1.0; su_cat 0.2.0
  su_run -- --upgrade; ck "$P a failed update: exit 1, the version is unchanged" "rc=$RC" eq "$RC$(su_version gu@good-utils)" 10.1.0
  FAIL=""

  # usage errors, help, root
  su_reset 0.1.0
  su_run -- --bogus;      ck "$P unknown option: exit 2" "rc=$RC" eq "$RC" 2
  su_run -- stray;        ck "$P a positional argument: exit 2" "rc=$RC" eq "$RC" 2
  su_run -- --from;       ck "$P --from without a value: exit 2" "rc=$RC" eq "$RC" 2
  su_run -- --from npm;   ck "$P --from with a bad value: exit 2" "rc=$RC" eq "$RC" 2
  su_run -- -x;           ck "$P an unknown short flag: exit 2" "rc=$RC" eq "$RC" 2
  ck "$P usage errors change nothing" "$(su_muts)" su_nomut
  su_run -- --help;       ck "$P --help: exit 0 with the usage" "rc=$RC" eq "$RC$([ "${OUT#*usage: setup.sh}" != "$OUT" ] && echo y)" 0y
  UID_FAKE=0; su_run -- ; ck "$P root: refused, exit 1" "rc=$RC" eq "$RC" 1
  ck "$P root: says so and runs nothing" "$OUT" has "$OUT" "refusing to run as root"
  ck "$P root: no claude call at all" "$(cat "$LOG")" eq "$(wc -l < "$LOG" | tr -d ' ')" 0
  UID_FAKE=""

  # no claude on PATH
  OUT=$(env HOME="$SU_HOME" PATH="/usr/bin:/bin" "$SH" "$CK/setup.sh" 2>&1 </dev/null); RC=$?
  if [ -z "$(PATH=/usr/bin:/bin command -v claude)" ]; then
    ck "$P no claude: exit 1 with the pointer" "rc=$RC $OUT" eq "$RC$([ "${OUT#*claude CLI is not on PATH}" != "$OUT" ] && echo y)" 1y
  fi

  # the checkout path is resolved physically, so a symlinked checkout still matches
  su_reset 0.1.0; su_have checkout; su_inst 0.1.0
  ln -s "$CK" "$SU/checkout-link"
  OUT=$(env HOME="$SU_HOME" PATH="$SU_BIN:$PATH" FAKE_DIR="$FAKE" FAKE_FAIL="" "$SH" "$SU/checkout-link/setup.sh" 2>&1 </dev/null); RC=$?
  ck "$P run through a symlinked folder: same source, exit 0" "rc=$RC $OUT" eq "$RC" 0
  rm -f "$SU/checkout-link"
done

# the settings the test knows about stay in step with the files they mirror
ck "setup.sh: GITHUB_SLUG equals install.sh REPO_SLUG" "" eq "$(sed -n 's/^GITHUB_SLUG="\([^"]*\)".*/\1/p' "$REPO/setup.sh")" "$(sed -n 's/^REPO_SLUG="\([^"]*\)".*/\1/p' "$REPO/install.sh")"
ck "setup.sh: is executable" "" test -x "$REPO/setup.sh"
ck "setup.yaml: legacy_plugins lists gu-wtf" "" eq "$(grep -c '^  - gu-wtf$' "$REPO/setup.yaml")" 1
ck "setup.yaml: no legacy plugin is in marketplace.json" "" eq "$(grep -c '"name": *"gu-wtf"' "$REPO/.claude-plugin/marketplace.json")" 0
ck "setup.sh: the header names USAGE, EXIT, STATE and FAILURE MODES" "" eq "$(head -130 "$REPO/setup.sh" | grep -cE '^# (USAGE|EXIT|STATE|FAILURE MODES):')" 4
ck "setup.sh: no short flag but -f, -n and -h" "" eq "$(grep -oE "^      -[A-Za-z]\\|" "$REPO/setup.sh" | sort -u | tr -d ' \n')" "-f|-h|-n|"

echo "setup.sh --statusline"

# Reuses the helpers of the "setup.sh" section above it (su_reset, su_have, su_inst,
# su_cat, su_run, su_muts, su_nomut, su_called, su_count, $SU, $CK, $FAKE, $LOG,
# $SU_HOME, $BASHES) and adds only ss_* names. The fixture checkout gets the REAL
# installer and its sources; CLAUDE_CONFIG_DIR (exported, so su_run passes it on)
# points at a folder under $T, so no real settings.json is ever opened.
SS_CFG="$SU/cfg-statusline"
SS_OTHER='{"keep":1,"statusLine":{"type":"command","command":"echo hi"}}'
ss_reset() { # fresh fixture checkout with the installer, empty config dir, plugins current
  su_reset 0.1.0
  mkdir -p "$CK/plugins/gu/scripts"
  cp "$PLUGIN/scripts/"{statusline-install.sh,statusline.sh,hook-json.sh,naming.sh,wtf-conf.sh} "$CK/plugins/gu/scripts/"
  chmod +x "$CK/plugins/gu/scripts/"*.sh
  chmod -R u+rwx "$SS_CFG" 2>/dev/null; rm -rf "$SS_CFG"; mkdir -p "$SS_CFG"
  export CLAUDE_CONFIG_DIR="$SS_CFG"
  su_have checkout; su_inst 0.1.0
}
ss_sum() { (cd "$SS_CFG" && { find . | LC_ALL=C sort; find . -type f -exec cksum {} + | LC_ALL=C sort; }); }
ss_files() { find "$SS_CFG" -type f | wc -l | tr -d ' '; }
ss_settings() { cat "$SS_CFG/settings.json" 2>/dev/null; }
ss_ours() { has "$(ss_settings)" "gu-wtf/statusline.sh"; }
ss_in() { has "$OUT" "$1"; }
SS_INST="$REPO/plugins/gu/scripts/statusline-install.sh"

ss_cases() { # FULL: 1 for the whole set, 0 for the key cases only
  local full="$1" before p="$SH" real
  echo "  [$SH]"

  # no flag: behaves as before; the installer is not called and nothing is mentioned
  ss_reset; printf '%s\n' "$SS_OTHER" > "$SS_CFG/settings.json"; before=$(ss_sum)
  su_run -- --upgrade; ck "$p no flag: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$p no flag: config dir untouched" "" eq "$(ss_sum)" "$before"
  ck "$p no flag: says nothing about a status line" "$OUT" eq "$(has "$OUT" "tatus line" && echo y)" ""
  ck "$p no flag: the real ~/.claude (HOME) is never created" "" test ! -e "$SU_HOME/.claude"

  # fresh install through the single question
  ss_reset
  su_run yes -- --statusline; ck "$p fresh, answer yes: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$p fresh, answer yes: offers Install the gu status line" "$OUT" ss_in "Install the gu status line"
  ck "$p fresh, answer yes: installer ran, statusLine is ours" "$(ss_settings)" ss_ours
  ck "$p fresh, answer yes: files copied" "" test -f "$SS_CFG/gu-wtf/statusline.sh"
  ck "$p fresh, answer yes: says it appears on the next refresh" "$OUT" ss_in "appears on its next refresh"
  ck "$p fresh, answer yes: no plugin call was needed" "$(su_muts)" su_nomut
  ck "$p fresh, answer yes: no restart message for the status line alone" "$OUT" eq "${OUT#*Restart your Claude}" "$OUT"
  before=$(ss_sum)
  su_run -- --statusline; ck "$p rerun: exit 0, up to date" "rc=$RC $OUT" eq "$RC$(has "$OUT" 'status line: up to date' && echo y)" 0y
  ck "$p rerun: nothing written" "" eq "$(ss_sum)" "$before"
  su_run yes -- --statusline --no-upgrade; ck "$p rerun --no-upgrade: exit 0" "rc=$RC" eq "$RC" 0

  ss_reset
  su_run no -- --statusline; ck "$p fresh, answer no: exit 0, left as it is" "rc=$RC $OUT" eq "$RC$(has "$OUT" 'Status line left as it is.' && echo y)" 0y
  ck "$p fresh, answer no: nothing written" "" eq "$(ss_files)" 0
  if [ "$full" = 1 ]; then
    su_run -- --statusline; ck "$p fresh, no terminal and no flag: exit 0" "rc=$RC $OUT" eq "$RC" 0
    ck "$p fresh, no terminal and no flag: prints the exact installer command" "$OUT" ss_in "$(cd "$CK" && pwd -P)/plugins/gu/scripts/statusline-install.sh"
    ck "$p fresh, no terminal and no flag: says why, writes nothing" "$OUT" eq "$(has "$OUT" 'no terminal' && echo y)$(ss_files)" y0
    su_run no -- --statusline --upgrade; ck "$p fresh, --upgrade beats answer no" "$(ss_settings)" ss_ours
    ss_reset; su_run no -- --statusline -f; ck "$p fresh, -f installs" "$(ss_settings)" ss_ours
    ss_reset; su_run yes -- --statusline --no-upgrade
    ck "$p fresh, --no-upgrade: silent, nothing written, exit 0" "rc=$RC $OUT" eq "$RC$(ss_files)$(has "$OUT" 'tatus line' && echo y)" 00
    ss_reset; su_run yes -- --statusline --upgrade --no-upgrade; ck "$p --upgrade with --no-upgrade: exit 2" "rc=$RC" eq "$RC" 2
  fi

  # stale copy: refreshed through the same question
  ss_reset; su_run -- --statusline -f
  printf '# changed\n' >> "$SS_CFG/gu-wtf/statusline.sh"
  su_run no -- --statusline; ck "$p stale, answer no: offers Refresh the gu status line" "$OUT" ss_in "Refresh the gu status line"
  ck "$p stale, answer no: file still differs" "" eq "$(cmp -s "$CK/plugins/gu/scripts/statusline.sh" "$SS_CFG/gu-wtf/statusline.sh" && echo same)" ""
  su_run yes -- --statusline; ck "$p stale, answer yes: refreshed" "rc=$RC $OUT" eq "$RC$(cmp -s "$CK/plugins/gu/scripts/statusline.sh" "$SS_CFG/gu-wtf/statusline.sh" && echo y)" 0y

  # one question when a plugin upgrade and the status line are both pending
  ss_reset; su_cat 0.2.0
  su_run no -- --statusline; ck "$p combined, answer no: one list names the plugin update and the status line" "$OUT" eq "$(has "$OUT" 'claude plugin update gu@good-utils --scope user' && has "$OUT" 'Install the gu status line' && echo y)$(printf '%s\n' "$OUT" | grep -c '^Upgrades available:')" y1
  ck "$p combined, answer no: nothing run" "$(su_muts)" eq "$(su_count 'plugin update')$(ss_files)" 00
  su_run -- --statusline; ck "$p combined, no terminal: only reports, runs nothing" "rc=$RC" eq "$RC$(su_count 'plugin update')$(ss_files)" 000
  su_run yes -- --statusline; ck "$p combined, answer yes: the plugin update and the status line" "rc=$RC $OUT" eq "$RC$(su_count 'plugin update')$(ss_ours && echo y)" 01y
  ck "$p combined, answer yes: restart message and refresh message" "$OUT" eq "$(has "$OUT" 'Restart your Claude Code' && has "$OUT" 'appears on its next refresh' && echo y)" y

  # an existing statusLine that is not ours: shown, never changed, exit 0
  ss_reset; printf '%s\n' "$SS_OTHER" > "$SS_CFG/settings.json"; before=$(ss_sum)
  su_run yes -- --statusline -f; ck "$p other: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$p other: shows the existing command" "$OUT" ss_in "echo hi"
  ck "$p other: points at /gu-claude-statusline to compose or replace" "$OUT" ss_in "run /gu-claude-statusline to integrate it (compose or replace)"
  ck "$p other: the last line says it was left alone" "$OUT" eq "$(printf '%s\n' "$OUT" | tail -n 1 | grep -c 'left alone')" 1
  ck "$p other: nothing in the config dir changed (checksums), no backup, no folder" "" eq "$(ss_sum)" "$before"
  if [ "$full" = 1 ]; then
    su_run -- --statusline --upgrade; ck "$p other, --upgrade: still untouched" "rc=$RC" eq "$RC$([ "$(ss_sum)" = "$before" ] && echo y)" 0y
    su_run -- --statusline -n; ck "$p other, -n: untouched" "rc=$RC" eq "$RC$([ "$(ss_sum)" = "$before" ] && echo y)" 0y
    su_run -- --statusline --no-upgrade; ck "$p other, --no-upgrade: untouched, still reported" "rc=$RC" eq "$RC$([ "$(ss_sum)" = "$before" ] && echo y)$(has "$OUT" 'left alone' && echo y)" 0yy
  fi

  # -n: only --status runs; the installer command is printed with -n
  ss_reset; before=$(ss_sum)
  su_run -- --statusline -n; ck "$p -n: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$p -n: prints the installer command with -n" "$OUT" ss_in "statusline-install.sh -n"
  ck "$p -n: writes nothing" "" eq "$(ss_sum)" "$before"
  if [ "$full" = 1 ]; then
    su_run -- --statusline -n -f; ck "$p -n -f: still writes nothing, prints the command" "rc=$RC" eq "$RC$([ "$(ss_sum)" = "$before" ] && echo y)$(has "$OUT" 'statusline-install.sh -n' && echo y)" 0yy
    ss_reset; su_run -- --statusline -f; printf '# changed\n' >> "$SS_CFG/gu-wtf/statusline.sh"; before=$(ss_sum)
    su_run -- --statusline -n; ck "$p -n, stale: offers the refresh, writes nothing" "rc=$RC" eq "$RC$([ "$(ss_sum)" = "$before" ] && echo y)$(has "$OUT" 'Refresh the gu status line' && echo y)" 0yy
  fi

  # --uninstall: the status line goes only with --statusline, and the saved line comes back
  ss_reset; printf '%s\n' "$SS_OTHER" > "$SS_CFG/settings.json"
  bash "$CK/plugins/gu/scripts/statusline-install.sh" --replace >/dev/null 2>&1
  ck "$p (fixture) the installer replaced the other line with ours" "$(ss_settings)" ss_ours
  before=$(ss_sum)
  su_run -- --uninstall; ck "$p --uninstall alone: exit 0, plugins removed" "rc=$RC $OUT" eq "$RC$(su_count 'plugin uninstall')" 01
  ck "$p --uninstall alone: the status line is left as it is" "" eq "$(ss_sum)" "$before"
  su_run -- --uninstall --statusline -n; ck "$p --uninstall --statusline -n: prints, changes nothing" "rc=$RC" eq "$RC$([ "$(ss_sum)" = "$before" ] && echo y)$(has "$OUT" 'statusline-install.sh --uninstall -n' && echo y)" 0yy
  ss_reset; printf '%s\n' "$SS_OTHER" > "$SS_CFG/settings.json"
  bash "$CK/plugins/gu/scripts/statusline-install.sh" --replace >/dev/null 2>&1
  su_run -- --uninstall --statusline; ck "$p --uninstall --statusline: exit 0" "rc=$RC $OUT" eq "$RC" 0
  ck "$p --uninstall --statusline: plugins and marketplace removed first" "$(su_muts)" eq "$(su_count 'plugin uninstall')$(su_count 'marketplace remove')" 11
  ck "$p --uninstall --statusline: the saved statusLine is back" "$(ss_settings)" has "$(ss_settings)" '"command": "echo hi"'
  ck "$p --uninstall --statusline: our folder is gone" "" test ! -e "$SS_CFG/gu-wtf"
  if [ "$full" = 1 ]; then
    ss_reset; su_run -- --statusline -f; su_run -- --uninstall --statusline
    ck "$p --uninstall --statusline after a fresh install: ours removed" "rc=$RC" eq "$RC$(ss_ours && echo y)$([ -e "$SS_CFG/gu-wtf" ] && echo y)" 0
    ss_reset; su_run -- --uninstall --statusline; ck "$p --uninstall --statusline with none: not installed, exit 0" "rc=$RC $OUT" eq "$RC$(has "$OUT" 'status line: not installed' && echo y)" 0y
    ss_reset; printf '%s\n' "$SS_OTHER" > "$SS_CFG/settings.json"; before=$(ss_sum)
    su_run -- --uninstall --statusline; ck "$p --uninstall --statusline with another line: left alone, exit 0" "rc=$RC" eq "$RC$([ "$(ss_sum)" = "$before" ] && echo y)$(has "$OUT" 'left alone' && echo y)" 0yy
  fi

  if [ "$full" = 1 ]; then
    # an installer failure counts like a failed claude call: the rest still runs, exit 1
    ss_reset; su_cat 0.2.0; printf '{bad json\n' > "$SS_CFG/settings.json"; before=$(ss_sum)
    su_run -- --statusline --upgrade; ck "$p installer --status fails (invalid settings.json): exit 1" "rc=$RC $OUT" eq "$RC" 1
    ck "$p installer --status fails: the plugin update still ran" "$(su_muts)" eq "$(su_count 'plugin update')" 1
    ck "$p installer --status fails: settings.json untouched, failure counted" "$OUT" eq "$([ "$(ss_sum)" = "$before" ] && echo y)$(has "$OUT" '1 call(s) failed' && echo y)" yy
    ss_reset; su_cat 0.2.0; chmod 555 "$SS_CFG"
    su_run -- --statusline --upgrade; ck "$p installer install fails (config dir read-only): exit 1" "rc=$RC $OUT" eq "$RC" 1
    ck "$p installer install fails: plugin update ran first, failure printed" "$OUT" eq "$(su_count 'plugin update')$(has "$OUT" 'FAILED (exit 1)' && echo y)" 1y
    chmod 755 "$SS_CFG"
    # --from github without the installer in the checkout
    ss_reset; rm -rf "$CK/plugins/gu/scripts"; su_have github
    su_run -- --from github --statusline --no-upgrade; ck "$p --from github, no installer in the checkout: exit 1" "rc=$RC $OUT" eq "$RC$(has "$OUT" 'only available from a checkout' && echo y)" 1y
    ck "$p --from github, no installer: no config dir write" "" eq "$(ss_files)" 0
    # usage and help
    ss_reset
    su_run -- --statusline=1; ck "$p --statusline=1: exit 2" "rc=$RC" eq "$RC" 2
    su_run -- --statusline stray; ck "$p --statusline with a stray word: exit 2" "rc=$RC" eq "$RC" 2
    su_run -- --uninstall --statusline --upgrade; ck "$p --uninstall --statusline --upgrade: exit 2" "rc=$RC" eq "$RC" 2
    su_run -- --help; ck "$p --help: documents --statusline and that --uninstall alone leaves it" "rc=$RC" eq "$RC$(has "$OUT" '--statusline' && has "$OUT" '--uninstall alone does not' && echo y)" 0y
  fi
}

first=1
for SH in $BASHES; do
  ss_cases "$first"
  first=0
done
unset CLAUDE_CONFIG_DIR
ck "setup.sh header: names --statusline in USAGE, OPTIONS and FAILURE MODES" "" test "$(sed -n '1,/^set -uo pipefail/p' "$REPO/setup.sh" | grep -c -- '--statusline')" -ge 3
chmod -R u+rwx "$SS_CFG" 2>/dev/null

echo "docs"
PREADME="$PLUGIN/README.md"
GUIDE="$REPO/docs/wtf.md"
RREADME="$REPO/README.md"
DOCS3="$PREADME $GUIDE $RREADME"

ck "the plugin README exists" "$PREADME" test -f "$PREADME"
ck "the guide exists" "$GUIDE" test -f "$GUIDE"

doc_names() { # DIR_GLOB_BASE: print the basenames under it, one per line
  local d
  for d in "$1"/*; do [ -e "$d" ] && basename "$d"; done
}

# Every session skill by name, as a person types it: /gu-<category>-<function>.
# typed_in SKILL FILE: the file types /SKILL (not a path such as skills/SKILL, and not a longer name).
typed_in() { grep -qE "(^|[^A-Za-z0-9_/:.>)}~-])/$1([^a-z0-9-]|\$)" "$2"; }
skills=$(printf '%s\n' $SKILLS)
miss=""
for s in $skills; do typed_in "$s" "$PREADME" || miss="$miss $s"; done
ck "the plugin README names every session skill (/gu-<name>)" "missing:$miss" test -z "$miss"
ck "the plugin README lists six session skills" "$skills" eq "$(printf '%s\n' $skills | wc -l | tr -d ' ')" 6

# Every script, by basename.
scripts=$(doc_names "$PLUGIN/scripts")
miss=""
for s in $scripts; do grep -qF "$s" "$PREADME" || miss="$miss $s"; done
ck "the plugin README names every script" "missing:$miss" test -z "$miss"

# Every key of config/wtf.yaml (a line that starts a key at column 0).
keys=$(sed -n 's/^\([a-z_][a-z_0-9]*\):.*/\1/p' "$PLUGIN/config/wtf.yaml")
miss=""
for k in $keys; do grep -qF "\`$k\`" "$PREADME" || miss="$miss $k"; done
ck "the plugin README names every key of config/wtf.yaml" "missing:$miss" test -z "$miss"
ck "wtf.yaml has ten keys" "$keys" eq "$(printf '%s\n' $keys | wc -l | tr -d ' ')" 10

# Lookup chain.
miss=""
for w in 'GU_WTF_CONFIG' 'CLAUDE_PLUGIN_DATA' 'mode-guard.txt'; do grep -qF "$w" "$PREADME" || miss="$miss $w"; done
ck "the plugin README gives the config lookup chain and the mode guard" "missing:$miss" test -z "$miss"

# Install lines.
ck "the plugin README gives the marketplace and install commands" "" \
  test -n "$(grep -F '/plugin marketplace add amit-varde/good-utils' "$PREADME")" -a \
       -n "$(grep -F '/plugin install gu@good-utils' "$PREADME")"
ck "the plugin README mentions setup.sh" "" grep -qF 'setup.sh' "$PREADME"

# Mermaid and sections.
ck "the plugin README has a mermaid block" "" grep -q '^```mermaid$' "$PREADME"
ck "the plugin README has a flowchart" "" grep -q '^flowchart ' "$PREADME"
ck "the plugin README has a Development section" "" grep -q '^## Development$' "$PREADME"
ck "the plugin README has a Release section" "" grep -q '^## Release$' "$PREADME"
ck "the plugin README says there is one plugin and one version" "" grep -q 'There is one plugin and one version' "$PREADME"
ck "the plugin README says the desktop app names worktrees itself" "" grep -q 'desktop app names worktrees itself' "$PREADME"
ck "the guide has a mermaid block" "" grep -q '^```mermaid$' "$GUIDE"
ck "the guide has a Failure modes and recovery section" "" grep -q '^## Failure modes and recovery$' "$GUIDE"
ck "the guide has a Security section" "" grep -q '^## Security$' "$GUIDE"
ck "the guide has a FAQ" "" grep -q '^## FAQ$' "$GUIDE"
miss=""
for s in $skills; do typed_in "$s" "$GUIDE" || miss="$miss $s"; done
ck "the guide names every session skill (/gu-<name>)" "missing:$miss" test -z "$miss"

# Every mermaid fence closes (an odd count of fences is a broken file).
for f in $DOCS3; do
  n=$(grep -c '^```' "$f")
  ck "code fences pair up in ${f#"$REPO"/}" "$n fences" test $((n % 2)) -eq 0
done

# The root README.
ck "the root README installs gu@good-utils" "" grep -qF '/plugin install gu@good-utils' "$RREADME"
ck "the root README mentions setup.sh and --upgrade" "" sh -c 'grep -qF "setup.sh" "$1" && grep -qF -e "--upgrade" "$1"' _ "$RREADME"
ck "the root README links the plugin README and the guide" "" sh -c 'grep -qF "plugins/gu/README.md" "$1" && grep -qF "docs/wtf.md" "$1"' _ "$RREADME"
miss=""
for s in $skills; do grep -qF "\`$s\`" "$RREADME" || miss="$miss $s"; done
ck "the root README lists every session skill" "missing:$miss" test -z "$miss"
miss=""
for s in $skills; do typed_in "$s" "$RREADME" || miss="$miss $s"; done
ck "the root README names every session skill (/gu-<name>)" "missing:$miss" test -z "$miss"

# Every relative markdown link resolves to an existing file (an anchor after # is ignored).
bad_links() { # FILE: print each relative link that does not resolve
  local f="$1" dir link target
  dir=$(dirname "$f")
  grep -oE '\]\([^)]+\)' "$f" | sed -e 's/^](//' -e 's/)$//' | while IFS= read -r link; do
    case $link in
      http://*|https://*|mailto:*|\#*) continue ;;
    esac
    target=${link%%#*}
    [ -n "$target" ] || continue
    [ -e "$dir/$target" ] || printf '%s\n' "$link"
  done
}
for f in $DOCS3; do
  b=$(bad_links "$f" | tr '\n' ' ')
  ck "every relative link in ${f#"$REPO"/} resolves" "$b" test -z "$b"
done

# Hygiene: no banned phrase, no personal path or address.
banned=$(printf 'move%sout' ' ')
ck "no document holds the banned phrase" "" sh -c '! grep -qF "$1" "$2" "$3" "$4"' _ "$banned" $DOCS3
ck "no document holds a personal path" "" sh -c '! grep -qE "/Users/[A-Za-z]|/home/[a-z]" "$@"' _ $DOCS3
ck "no document holds an email address" "" sh -c '! grep -qE "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}" "$@"' _ $DOCS3

echo "hooks: hooks.json"
HKD="$PLUGIN/hooks"
HK_PY=$(bash "$PLUGIN/scripts/hook-json.sh" python 2>/dev/null)
# hk_json_check: a python program that prints "ok" when hooks.json has the required shape.
hk_json_check() {
  "$HK_PY" -I -c '
import json, os, re, sys
path, hooks_dir = sys.argv[1], sys.argv[2]
d = json.load(open(path))
problems = []
if sorted(d) != ["hooks", "modules"]:
    problems.append("top-level keys are %r, not [hooks, modules]" % sorted(d))
if d.get("modules") != ["./register.ts"] or not os.path.isfile(os.path.join(hooks_dir, "register.ts")):
    problems.append("modules is not the one file ./register.ts: %r" % d.get("modules"))
h = d.get("hooks", {})
if sorted(h) != ["SessionStart", "WorktreeCreate", "WorktreeRemove"]:
    problems.append("events are %r" % sorted(h))
ss = h.get("SessionStart", [])
if len(ss) != 1 or ss[0].get("matcher") != "startup":
    problems.append("SessionStart matcher is not exactly startup: %r" % ss)
for ev in ("WorktreeCreate", "WorktreeRemove"):
    for ent in h.get(ev, []):
        if "matcher" in ent:
            problems.append("%s has a matcher" % ev)
want = {"SessionStart": "session-start.sh", "WorktreeCreate": "worktree-create.sh", "WorktreeRemove": "worktree-remove.sh"}
pat = re.compile(r"^\"\$\{CLAUDE_PLUGIN_ROOT\}/hooks/([a-z-]+\.sh)\"$")
for ev, ents in h.items():
    for ent in ents:
        for hook in ent.get("hooks", []):
            m = pat.match(hook.get("command", ""))
            if hook.get("type") != "command" or not m:
                problems.append("%s command is not the quoted form: %r" % (ev, hook.get("command")))
                continue
            if m.group(1) != want.get(ev):
                problems.append("%s runs %s" % (ev, m.group(1)))
            f = os.path.join(hooks_dir, m.group(1))
            if not (os.path.isfile(f) and os.access(f, os.X_OK)):
                problems.append("%s is missing or not executable" % f)
            t = hook.get("timeout")
            if not isinstance(t, int) or t <= 0:
                problems.append("%s has no positive integer timeout" % ev)
            if ev == "WorktreeCreate" and isinstance(t, int) and t < 60:
                problems.append("WorktreeCreate timeout %s is below 60" % t)
print("ok" if not problems else "; ".join(problems))
' "$PLUGIN/hooks/hooks.json" "$HKD" 2>&1
}
hk_out=$(hk_json_check)
ck "hooks.json parses, has the three events, startup matcher, quoted commands, executable files, timeouts" "$hk_out" eq "$hk_out" "ok"
for hk_f in session-start.sh worktree-create.sh worktree-remove.sh; do
  ck "$hk_f is executable" "" test -x "$HKD/$hk_f"
  ck "$hk_f has a bash shebang" "" eq "$(head -n 1 "$HKD/$hk_f")" "#!/usr/bin/env bash"
  ck "$hk_f parses under bash 3.2 (bash -n)" "" bash -n "$HKD/$hk_f"
done

echo "hooks: fixtures"
hk="$T/hooks"; mkdir -p "$hk/home" "$hk/neutral" "$hk/work" "$hk/fakegit"
hk="$(cd -P "$hk" && pwd)"
hk_gt() { git -c commit.gpgsign=false -c user.name=test -c user.email=user@example.invalid "$@"; }
# hk_repo NAME [BRANCH]: a clone of a fresh bare origin with one commit pushed (origin/HEAD is set).
hk_repo() {
  local n="$1" b="${2:-main}"
  git init -q --bare -b "$b" "$hk/$n-origin.git"
  git clone -q "$hk/$n-origin.git" "$hk/$n" 2>/dev/null
  git -C "$hk/$n" checkout -q -b "$b" 2>/dev/null
  hk_gt -C "$hk/$n" commit -q --allow-empty -m init
  git -C "$hk/$n" push -q origin "$b" 2>/dev/null
  git -C "$hk/$n" remote set-head origin "$b" >/dev/null 2>&1
}
# hk_run SCRIPT SHELL INPUT [ENV=VALUE...]: run a hook with INPUT on stdin in a clean
# environment (HOME is an empty folder, no GU_WTF_CONFIG). The folder it runs in is
# $HK_RUNDIR (default: a neutral folder). Sets hso (stdout), hse (stderr), hrc.
HK_RUNDIR="$hk/neutral"
hk_run() {
  local script="$1" sh="$2" input="$3"; shift 3
  hrc=0
  hso=$(printf '%s' "$input" | (cd "$HK_RUNDIR" && env -u GU_WTF_CONFIG -u CLAUDE_PLUGIN_DATA -u WORK HOME="$hk/home" ${1+"$@"} "$sh" "$HKD/$script") 2>"$hk/stderr") || hrc=$?
  hse=$(cat "$hk/stderr")
}
hk_ctx() { # JSON: the additionalContext of a SessionStart output, empty when it is not that JSON
  printf '%s' "$1" | "$HK_PY" -I -c '
import json, sys
d = json.load(sys.stdin)
o = d["hookSpecificOutput"]
assert o["hookEventName"] == "SessionStart"
sys.stdout.write(o["additionalContext"])
' 2>/dev/null
}

hk_repo km                       # kind main
hk_repo kh                       # kind home
printf 'repos: []\n' > "$hk/kh/repos.yaml"
hk_gt -C "$hk/kh" add repos.yaml
hk_gt -C "$hk/kh" commit -q -m "add the home marker"
git -C "$hk/km" worktree add -q --detach "$hk/km/.claude/worktrees/w1"   # kind worktree
git -C "$hk/kh" worktree add -q --detach "$hk/kh/.claude/worktrees/w1"   # worktree of a home repo

echo "hooks: SessionStart"
# hk_ss KIND CWD SHELL [ENV...]: a SessionStart for CWD yields exit 0 and context for KIND.
hk_ss() {
  local kind="$1" cwd="$2" sh="$3" ctx; shift 3
  hk_run session-start.sh "$sh" "{\"hook_event_name\":\"SessionStart\",\"source\":\"startup\",\"cwd\":\"$cwd\"}" ${1+"$@"}
  ctx=$(hk_ctx "$hso")
  ck "SessionStart kind $kind: exit 0, valid JSON ($sh)" "rc=$hrc so=$hso se=$hse" eq "$hrc:$([ -n "$ctx" ] && echo json)" "0:json"
  ck "  tells Claude to run /gu-wtf-plan first" "$ctx" has "$ctx" "run /gu-wtf-plan"
  ck "  says Folder kind: $kind" "$ctx" has "$ctx" "Folder kind: $kind."
  ck "  prints one line" "$hso" eq "$(printf '%s\n' "$hso" | wc -l | tr -d ' ')" 1
}
for hk_sh in $BASHES; do
  hk_ss main "$hk/km" "$hk_sh"
  hk_ss home "$hk/kh" "$hk_sh"
  hk_ss worktree "$hk/km/.claude/worktrees/w1" "$hk_sh"
  hk_ss none "$hk/neutral" "$hk_sh"
  hk_ss work "$hk/work" "$hk_sh" "WORK=$hk/work"
done
hk_ss main "$hk/km/.claude" bash          # a sub-folder of a main checkout is still main
hk_ss none "$hk/does-not-exist" bash      # a cwd that is not a folder
hk_ss none "-dash" bash                   # a cwd that looks like an option
hk_ss none "$hk/neutral" bash "GU_WTF_CONFIG=$hk/no-such-config.yaml"   # a config that cannot be read: still exit 0

# session_start_hint: off prints nothing and exits 0; on, a bad value, and no key keep the hint.
printf 'session_start_hint: off\n' > "$hk/hint-off.yaml"
printf 'session_start_hint: on\n'  > "$hk/hint-on.yaml"
printf 'session_start_hint: maybe\n' > "$hk/hint-bad.yaml"
printf 'max_fan_out: 3\n' > "$hk/hint-absent.yaml"
hk_in="{\"hook_event_name\":\"SessionStart\",\"source\":\"startup\",\"cwd\":\"$hk/km\"}"
for hk_sh in $BASHES; do
  hk_run session-start.sh "$hk_sh" "$hk_in" "GU_WTF_CONFIG=$hk/hint-off.yaml"
  ck "session_start_hint off: exit 0 and no output ($hk_sh)" "rc=$hrc so=$hso" eq "$hrc:$hso" "0:"
  hk_run session-start.sh "$hk_sh" "$hk_in" "GU_WTF_CONFIG=$hk/hint-off.yaml" "GU_WTF_PYTHON_CANDIDATES="
  ck "session_start_hint off, without python3: exit 0 and no output ($hk_sh)" "rc=$hrc so=$hso" eq "$hrc:$hso" "0:"
  hk_run session-start.sh "$hk_sh" "$hk_in" "GU_WTF_CONFIG=$hk/hint-on.yaml"
  ck "session_start_hint on: the hint is printed ($hk_sh)" "rc=$hrc so=$hso" eq "$hrc:$(hk_ctx "$hso" | grep -c 'run /gu-wtf-plan')" "0:1"
  hk_run session-start.sh "$hk_sh" "$hk_in" "GU_WTF_CONFIG=$hk/hint-absent.yaml"
  ck "session_start_hint absent: the shipped default (on) prints the hint ($hk_sh)" "rc=$hrc so=$hso" eq "$hrc:$(hk_ctx "$hso" | grep -c 'run /gu-wtf-plan')" "0:1"
  hk_run session-start.sh "$hk_sh" "$hk_in" "GU_WTF_CONFIG=$hk/hint-bad.yaml"
  ck "session_start_hint with a bad value: exit 0, the hint stays on ($hk_sh)" "rc=$hrc so=$hso" eq "$hrc:$(hk_ctx "$hso" | grep -c 'run /gu-wtf-plan')" "0:1"
done
hk_run session-start.sh bash "$hk_in" "GU_WTF_CONFIG=$hk/hint-bad.yaml"
ck "session_start_hint with a bad value: nothing on stderr" "$hse" eq "$(printf '%s' "$hse" | grep -v 'xcrun_db')" ""
out=$(cenv bash "$CONF" get session_start_hint 2>&1); ck "the shipped session_start_hint is on" "$out" eq "$out" on
conf_out GU_WTF_CONFIG="$hk/hint-bad.yaml" -- get session_start_hint >/dev/null; ck "wtf-conf refuses session_start_hint: maybe, naming on or off" "rc=$conf_rc $conf_e" eq "$conf_rc$(has "$conf_e" 'must be on or off' && echo y)" 1y

hk_ss worktree "$hk/kh/.claude/worktrees/w1" bash
ck "a worktree of a home repo gets no WARNING (home repos may use worktrees)" "" eq "$(hk_ctx "$hso" | grep -c WARNING)" 0
ck "  and the text never says home repos have no worktrees" "" eq "$(hk_ctx "$hso" | grep -c 'not worktrees')" 0
hk_ss worktree "$hk/km/.claude/worktrees/w1" bash
ck "a worktree of an ordinary repo gets no warning" "" eq "$(hk_ctx "$hso" | grep -c WARNING)" 0
hk_ss home "$hk/kh" bash
ck "a home repo's main checkout gets no WARNING (it is not a worktree)" "" eq "$(hk_ctx "$hso" | grep -c WARNING)" 0
ck "  and says a worktree or a short-lived branch in place" "" has "$(hk_ctx "$hso")" "a worktree or a short-lived branch in place"
ck "  and says /gu-wtf-plan asks which" "" has "$(hk_ctx "$hso")" "/gu-wtf-plan asks which"

# Input that is not a JSON object is kind none, even when the hook runs inside a repository.
HK_RUNDIR="$hk/km"
for hk_in in "not json at all" "" "   " "[]" '"a string"' "42" '{"cwd":' "{'cwd': 'x'}"; do
  hk_run session-start.sh bash "$hk_in"
  hk_c=$(hk_ctx "$hso")
  ck "SessionStart on $(printf '%q' "$hk_in"): exit 0, kind none" "rc=$hrc so=$hso" eq "$hrc" 0
  ck "  still prints context for kind none" "$hk_c" has "$hk_c" "Folder kind: none."
done
hk_run session-start.sh /bin/bash "$(printf '\377\376\000garbage')"
ck "SessionStart on binary garbage under /bin/bash: exit 0" "rc=$hrc so=$hso" eq "$hrc" 0
ck "  prints context" "$hso" has "$hso" "run /gu-wtf-plan"
# A JSON object without cwd uses the folder the hook runs in.
hk_run session-start.sh bash '{"hook_event_name":"SessionStart"}'
hk_c=$(hk_ctx "$hso")
ck "SessionStart without cwd falls back to \$PWD (a main checkout)" "rc=$hrc $hk_c" eq "$hrc" 0
ck "  kind main" "$hk_c" has "$hk_c" "Folder kind: main."
hk_run session-start.sh bash '{"cwd":""}'
ck "SessionStart with an empty cwd falls back to \$PWD too" "$hso" has "$(hk_ctx "$hso")" "Folder kind: main."
HK_RUNDIR="$hk/neutral"
# Without python3: plain text, exit 0, nothing to escape.
hk_run session-start.sh bash "{\"cwd\":\"$hk/km\"}" "GU_WTF_PYTHON_CANDIDATES="
ck "SessionStart without python3: exit 0" "rc=$hrc se=$hse" eq "$hrc" 0
ck "  prints plain text, not JSON" "$hso" eq "${hso#\{}" "$hso"
ck "  the plain text tells Claude to run /gu-wtf-plan" "$hso" has "$hso" "run /gu-wtf-plan"
ck "  and names a folder kind" "$hso" has "$hso" "Folder kind:"
HK_RUNDIR="$hk/km"
hk_run session-start.sh /bin/bash "{\"cwd\":\"$hk/km\"}" "GU_WTF_PYTHON_CANDIDATES="
ck "SessionStart without python3 uses \$PWD for the kind (/bin/bash)" "$hso" has "$hso" "Folder kind: main."
HK_RUNDIR="$hk/neutral"
hk_before=$(git -C "$hk/km" status --porcelain; ls -A "$hk/km/.git" | tr '\n' ' ')
hk_run session-start.sh bash "{\"cwd\":\"$hk/km\"}"
# A python3 shim that cannot write its cache (a sandbox) may print its own noise; that is not the hook's.
ck "SessionStart writes nothing to stderr" "$hse" eq "$(printf '%s' "$hse" | grep -v 'xcrun_db')" ""
hk_after=$(git -C "$hk/km" status --porcelain; ls -A "$hk/km/.git" | tr '\n' ' ')
ck "SessionStart leaves the repository untouched" "$hk_after" eq "$hk_after" "$hk_before"

echo "hooks: WorktreeCreate"
# hk_create NAME CWD SHELL [ENV...]: run the create hook; sets hso, hse, hrc.
hk_create() {
  local name="$1" cwd="$2" sh="$3"; shift 3
  hk_run worktree-create.sh "$sh" "{\"hook_event_name\":\"WorktreeCreate\",\"session_id\":\"s1\",\"name\":\"$name\",\"cwd\":\"$cwd\"}" ${1+"$@"}
}
hk_branch() { git -C "$1" rev-parse --abbrev-ref HEAD 2>/dev/null; }
hk_nlines() { printf '%s\n' "$1" | wc -l | tr -d ' '; }
hk_count() { # FILE LINE: how many whole lines of FILE are LINE
  grep -c -x -F -- "$2" "$1" 2>/dev/null
}

# ---- from origin/HEAD, not from local HEAD
hk_repo cr
hk_gt -C "$hk/cr" commit -q --allow-empty -m "local only"
CR="$hk/cr"; CR_ORIGIN_TIP=$(git -C "$CR" rev-parse origin/main); CR_LOCAL_TIP=$(git -C "$CR" rev-parse HEAD)
ck "fixture: local HEAD differs from origin/HEAD" "" test "$CR_ORIGIN_TIP" != "$CR_LOCAL_TIP"
hk_create alpha "$CR" bash
ck "create: exit 0" "rc=$hrc se=$hse" eq "$hrc" 0
ck "create: stdout is exactly the path, one line" "so=$hso" eq "$hso" "$CR/.claude/worktrees/alpha"
ck "create: the path is a directory under <main>/.claude/worktrees" "" test -d "$CR/.claude/worktrees/alpha"
ck "create: stdout has no second line" "" eq "$(hk_nlines "$hso")" 1
ck "create: the branch is alpha, not worktree-alpha" "$(hk_branch "$hso")" eq "$(hk_branch "$hso")" "alpha"
ck "create: no worktree-alpha branch exists" "" eq "$(git -C "$CR" branch --list 'worktree-*')" ""
ck "create: a new branch starts at origin/HEAD, not at local HEAD" "tip=$(git -C "$hso" rev-parse HEAD)" eq "$(git -C "$hso" rev-parse HEAD)" "$CR_ORIGIN_TIP"
ck "create: the new branch does not track origin/main (--no-track)" "$(git -C "$CR" config --get branch.alpha.merge)" eq "$(git -C "$CR" config --get branch.alpha.merge)" ""
ck "create: git worktree list shows it" "" has "$(git -C "$CR" worktree list)" "$CR/.claude/worktrees/alpha"
ck "create: stderr says where it branched from" "$hse" has "$hse" "from origin/HEAD"
ck "create: info/exclude lists .claude/worktrees/" "" eq "$(hk_count "$CR/.git/info/exclude" ".claude/worktrees/")" 1
ck "create: git status of the main checkout stays clean (the folder is excluded)" "$(git -C "$CR" status --porcelain)" eq "$(git -C "$CR" status --porcelain)" ""

# ---- the same name again reuses the worktree; exclude is written once
hk_create alpha "$CR" bash
ck "reuse: exit 0 and the same path" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso" "0:$CR/.claude/worktrees/alpha"
ck "reuse: stderr says it reused it" "$hse" has "$hse" "reusing"
ck "reuse: still two worktrees (main and alpha)" "" eq "$(git -C "$CR" worktree list | wc -l | tr -d ' ')" 2
ck "reuse: info/exclude still has the line once (idempotent)" "" eq "$(hk_count "$CR/.git/info/exclude" ".claude/worktrees/")" 1
printf 'work in progress\n' > "$CR/.claude/worktrees/alpha/keep.txt"
hk_create alpha "$CR" /bin/bash
ck "reuse (/bin/bash): the worktree and its files are untouched" "rc=$hrc" eq "$hrc:$(cat "$CR/.claude/worktrees/alpha/keep.txt")" "0:work in progress"

# ---- cwd inside a linked worktree still resolves the main checkout
hk_create beta "$CR/.claude/worktrees/alpha" bash
ck "from inside a worktree: exit 0, the path is under the MAIN checkout" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso" "0:$CR/.claude/worktrees/beta"
ck "from inside a worktree: no nested .claude/worktrees was made" "" test ! -e "$CR/.claude/worktrees/alpha/.claude"
hk_create beta2 "$CR/.claude/worktrees/alpha/subdir-does-not-exist" bash
ck "a cwd that is not a folder fails, exit 1" "rc=$hrc" eq "$hrc" 1

# ---- /bin/bash runs the core path too
hk_create gamma "$CR" /bin/bash
ck "create (/bin/bash): exit 0, exact path" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso" "0:$CR/.claude/worktrees/gamma"
ck "create (/bin/bash): branch is gamma at origin/HEAD" "" eq "$(hk_branch "$hso"):$(git -C "$hso" rev-parse HEAD)" "gamma:$CR_ORIGIN_TIP"

# ---- fetch happens: a commit pushed from elsewhere is the start point
git clone -q "$CR-origin.git" "$hk/cr-other" 2>/dev/null
hk_gt -C "$hk/cr-other" commit -q --allow-empty -m "pushed by someone else"
git -C "$hk/cr-other" push -q origin main 2>/dev/null
CR_NEW_TIP=$(git -C "$hk/cr-other" rev-parse HEAD)
hk_create delta "$CR" bash
ck "create fetches first: the branch starts at the commit pushed meanwhile" "rc=$hrc tip=$(git -C "$hso" rev-parse HEAD)" eq "$hrc:$(git -C "$hso" rev-parse HEAD)" "0:$CR_NEW_TIP"

# ---- existing local branch is attached
git -C "$CR" branch pre-existing "$CR_LOCAL_TIP"
hk_create pre-existing "$CR" bash
ck "local branch: exit 0 and the path" "rc=$hrc se=$hse" eq "$hrc:$hso" "0:$CR/.claude/worktrees/pre-existing"
ck "local branch: the existing branch is attached at its own tip" "" eq "$(hk_branch "$hso"):$(git -C "$hso" rev-parse HEAD)" "pre-existing:$CR_LOCAL_TIP"
ck "local branch: stderr says it attached it" "$hse" has "$hse" "attaching the existing branch"

# ---- a branch checked out elsewhere makes git refuse: exit 1, nothing on stdout
git -C "$CR" branch busy "$CR_LOCAL_TIP"
git -C "$CR" worktree add -q "$hk/busy-elsewhere" busy
hk_create busy "$CR" bash
ck "branch checked out elsewhere: exit 1, stdout empty" "rc=$hrc so=$hso" eq "$hrc:$hso" "1:"
ck "  git's own words are relayed" "$hse" has "$hse" "busy"
ck "  with the /gu-git-unlock pointer" "$hse" has "$hse" "/gu-git-unlock"
git -C "$CR" worktree remove "$hk/busy-elsewhere"

# ---- remote-only branch is tracked
git -C "$CR" branch rem-only "$CR_LOCAL_TIP"
git -C "$CR" push -q origin rem-only 2>/dev/null
git -C "$CR" branch -q -D rem-only
git -C "$CR" fetch -q origin
hk_create rem-only "$CR" bash
ck "remote-only: exit 0 and the path" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso" "0:$CR/.claude/worktrees/rem-only"
ck "remote-only: branch rem-only is checked out" "" eq "$(hk_branch "$hso")" "rem-only"
ck "remote-only: branch.rem-only.merge is set (tracking)" "" eq "$(git -C "$CR" config --get branch.rem-only.merge)" "refs/heads/rem-only"
ck "remote-only: branch.rem-only.remote is origin" "" eq "$(git -C "$CR" config --get branch.rem-only.remote)" "origin"
ck "remote-only: at the remote tip" "" eq "$(git -C "$hso" rev-parse HEAD)" "$CR_LOCAL_TIP"

# ---- stale half-made entry: the directory vanished, the entry is still registered
hk_create stale "$CR" bash
HK_STALE_PATH="$hso"
rm -rf "$HK_STALE_PATH"
ck "fixture: git still lists the vanished worktree" "" has "$(git -C "$CR" worktree list)" "$HK_STALE_PATH"
hk_create stale "$CR" bash
ck "stale entry: exit 0, the path is back" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso:$([ -d "$HK_STALE_PATH" ] && echo dir)" "0:$HK_STALE_PATH:dir"
ck "stale entry: listed once, on branch stale" "" eq "$(git -C "$CR" worktree list | grep -c "worktrees/stale ")" 1
ck "stale entry: the branch is stale" "" eq "$(hk_branch "$HK_STALE_PATH")" "stale"
ck "stale entry: git worktree prune finds nothing left to do" "" eq "$(git -C "$CR" worktree prune -v 2>&1)" ""

# ---- bad names: reason and slug on stderr, nothing created, nothing on stdout
hk_repo cb
CB="$hk/cb"
hk_bad() { # NAME [EXPECTED_SLUG]
  hk_create "$1" "$CB" bash
  ck "bad name '$1': exit 1" "rc=$hrc so=$hso" eq "$hrc" 1
  ck "  stdout is empty" "$hso" eq "$hso" ""
  ck "  stderr gives a suggested slug" "$hse" has "$hse" "suggested:"
  [ -z "${2-}" ] || ck "  the slug is $2" "$hse" has "$hse" "suggested: $2"
}
hk_bad "Bad Name" bad-name
hk_bad "a/b" a-b
hk_bad ".."
hk_bad "."
hk_bad "../escape" escape
hk_bad "-x" x
hk_bad ""
hk_bad "a--b" a-b
hk_bad "trailing-" trailing
hk_bad "UPPER" upper
hk_bad "$(printf 'n%.0s' $(seq 1 51))"
ck "bad names created no .claude folder" "" test ! -e "$CB/.claude"
ck "bad names created no folder beside the repository" "" test ! -e "$hk/escape"
ck "bad names created no branch" "$(git -C "$CB" branch)" eq "$(git -C "$CB" branch | tr -d ' *\n')" "main"
ck "bad names left one worktree" "" eq "$(git -C "$CB" worktree list | wc -l | tr -d ' ')" 1
ck "bad names did not touch info/exclude" "" eq "$(hk_count "$CB/.git/info/exclude" ".claude/worktrees/")" 0

# ---- bad input
hk_run worktree-create.sh bash "not json"
ck "create on garbage input: exit 1, stdout empty" "rc=$hrc so=$hso" eq "$hrc:$hso" "1:"
hk_run worktree-create.sh bash "{\"cwd\":\"$CB\"}"
ck "create without a name: exit 1, says so" "rc=$hrc $hse" eq "$hrc" 1
ck "  stderr mentions the name" "$hse" has "$hse" "name"
hk_run worktree-create.sh bash "{\"name\":\"x\",\"cwd\":\"$hk/neutral\"}"
ck "create outside any repository: exit 1, says so" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso" "1:"
ck "  stderr says not inside a git repository" "$hse" has "$hse" "not inside a git repository"

# ---- no python3: fail closed
hk_run worktree-create.sh bash "{\"name\":\"nopy\",\"cwd\":\"$CB\"}" "GU_WTF_PYTHON_CANDIDATES="
ck "create without python3: exit 1, stdout empty" "rc=$hrc so=$hso" eq "$hrc:$hso" "1:"
ck "  clear message" "$hse" has "$hse" "no usable python3"
ck "  says nothing was created (fail closed)" "$hse" has "$hse" "fail closed"
ck "  created nothing" "" test ! -e "$CB/.claude"
hk_run worktree-create.sh /bin/bash "{\"name\":\"nopy\",\"cwd\":\"$CB\"}" "GU_WTF_PYTHON_CANDIDATES="
ck "create without python3 (/bin/bash): exit 1" "rc=$hrc" eq "$hrc" 1

# ---- no remote: from HEAD
git init -q -b main "$hk/nr"
hk_gt -C "$hk/nr" commit -q --allow-empty -m one
hk_gt -C "$hk/nr" commit -q --allow-empty -m two
hk_create local-only "$hk/nr" bash
ck "no remote: exit 0 and the path" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso" "0:$hk/nr/.claude/worktrees/local-only"
ck "no remote: the branch starts at HEAD" "" eq "$(hk_branch "$hso"):$(git -C "$hso" rev-parse HEAD)" "local-only:$(git -C "$hk/nr" rev-parse HEAD)"
ck "no remote: stderr says it branched from HEAD" "$hse" has "$hse" "from HEAD"
hk_create local-only-2 "$hk/nr" /bin/bash
ck "no remote (/bin/bash): exit 0" "rc=$hrc se=$hse" eq "$hrc" 0
# a repository with no commit has nothing to branch from
git init -q -b main "$hk/empty"
hk_create nothing "$hk/empty" bash
ck "no commits yet: exit 1, stdout empty, says why" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso" "1:"
ck "  stderr says there are no commits" "$hse" has "$hse" "no commits"

# ---- a name whose folder already exists but is not a worktree: git refuses, hint printed
mkdir -p "$CR/.claude/worktrees/squatter"; printf 'x\n' > "$CR/.claude/worktrees/squatter/file"
hk_create squatter "$CR" bash
ck "a non-worktree folder in the way: exit 1, stdout empty" "rc=$hrc so=$hso" eq "$hrc:$hso" "1:"
ck "  the hint about a locked repo is printed" "$hse" has "$hse" "(a locked repo? try /gu-git-unlock)"
ck "  the folder and its file are untouched" "" test -f "$CR/.claude/worktrees/squatter/file"
ck "  the branch git was about to make is deleted again (none left behind)" "" eq "$(git -C "$CR" branch --list squatter)" ""
ck "  stderr says the branch was removed" "$hse" has "$hse" "removed the branch squatter"

# ---- info/exclude: no trailing newline, and an entry that is already there
hk_repo cx
printf 'keep-me' > "$hk/cx/.git/info/exclude"
hk_create one "$hk/cx" bash
hk_create two "$hk/cx" bash
ck "exclude without trailing newline: both lines intact" "$(cat "$hk/cx/.git/info/exclude")" eq "$(cat "$hk/cx/.git/info/exclude")" "$(printf 'keep-me\n.claude/worktrees/')"
ck "exclude: the entry is there once after two creates" "" eq "$(hk_count "$hk/cx/.git/info/exclude" ".claude/worktrees/")" 1
hk_repo cy
printf '/.claude/worktrees/\n' > "$hk/cy/.git/info/exclude"
hk_create one "$hk/cy" bash
ck "exclude: an equivalent existing line is not duplicated" "$(cat "$hk/cy/.git/info/exclude")" eq "$(cat "$hk/cy/.git/info/exclude")" "/.claude/worktrees/"
# from a linked worktree the exclude file of the MAIN git dir is the one updated
hk_repo cz
hk_create one "$hk/cz" bash
hk_create two "$hk/cz/.claude/worktrees/one" bash
ck "exclude from inside a worktree: still one line, in the main git dir" "" eq "$(hk_count "$hk/cz/.git/info/exclude" ".claude/worktrees/")" 1

# ---- configuration: a different worktrees_dir; an unsafe one is refused
printf 'worktrees_dir: .wt\n' > "$hk/cfg-wt.yaml"
hk_repo cw
hk_create custom "$hk/cw" bash "GU_WTF_CONFIG=$hk/cfg-wt.yaml"
ck "worktrees_dir .wt: the worktree is under <main>/.wt" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso" "0:$hk/cw/.wt/custom"
ck "worktrees_dir .wt: info/exclude lists .wt/" "" eq "$(hk_count "$hk/cw/.git/info/exclude" ".wt/")" 1
for hk_bad_dir in "../up" "/abs/path" "a/../b" ".."; do
  printf 'worktrees_dir: %s\n' "$hk_bad_dir" > "$hk/cfg-bad.yaml"
  hk_create unsafe "$hk/cw" bash "GU_WTF_CONFIG=$hk/cfg-bad.yaml"
  ck "worktrees_dir '$hk_bad_dir' is refused: exit 1, stdout empty" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso" "1:"
done
printf 'worktrees_dir\n' > "$hk/cfg-broken.yaml"
hk_create unsafe "$hk/cw" bash "GU_WTF_CONFIG=$hk/cfg-broken.yaml"
ck "an unparseable config stops the hook: exit 1, stdout empty" "rc=$hrc so=$hso" eq "$hrc:$hso" "1:"

# ---- a fetch that fails does not fail the hook
hk_repo cf
git -C "$hk/cf" remote set-url origin "$hk/does-not-exist.git"
hk_create after-failed-fetch "$hk/cf" bash
ck "failed fetch: exit 0 and the path" "rc=$hrc so=$hso" eq "$hrc:$hso" "0:$hk/cf/.claude/worktrees/after-failed-fetch"
ck "failed fetch: stderr says the fetch failed" "$hse" has "$hse" "fetch of origin failed"
ck "failed fetch: it branched from the refs already there (origin/HEAD)" "" eq "$(git -C "$hso" rev-parse HEAD)" "$(git -C "$hk/cf" rev-parse refs/remotes/origin/HEAD)"

# ---- a hanging fetch is stopped by the watchdog
hk_repo ch
HK_REAL_GIT=$(command -v git)
printf '%s\n' '#!/bin/bash' \
  'for a in "$@"; do' \
  '  if [ "$a" = fetch ]; then sleep 37; exit 0; fi' \
  'done' \
  "exec \"$HK_REAL_GIT\" \"\$@\"" > "$hk/fakegit/git"
chmod +x "$hk/fakegit/git"
printf 'fetch_timeout_seconds: 1\n' > "$hk/cfg-timeout.yaml"
# The hook's own work (python3 launches, git) costs time on a slow machine, so the limit is
# the same hook with no fetch to wait for, plus fetch_timeout_seconds + 2.
hk_t0=$SECONDS
hk_create base-line "$hk/nr" bash "GU_WTF_CONFIG=$hk/cfg-timeout.yaml" "PATH=$hk/fakegit:$PATH"
hk_base=$((SECONDS - hk_t0))
hk_t0=$SECONDS
hk_create hung "$hk/ch" bash "GU_WTF_CONFIG=$hk/cfg-timeout.yaml" "PATH=$hk/fakegit:$PATH"
hk_elapsed=$((SECONDS - hk_t0))
ck "hanging fetch: returns within fetch_timeout_seconds + 2 of the no-fetch time (${hk_elapsed}s vs ${hk_base}s)" "" test "$hk_elapsed" -le $((hk_base + 3))
ck "hanging fetch: exit 0 and the path" "rc=$hrc so=$hso se=$hse" eq "$hrc:$hso" "0:$hk/ch/.claude/worktrees/hung"
ck "hanging fetch: stderr says it timed out" "$hse" has "$hse" "timed out after 1s"
hk_pg=$(pgrep -f 'sleep 37' 2>/dev/null | wc -l | tr -d ' ')
ck "hanging fetch: the watchdog killed the whole process group (no sleep left over)" "found $hk_pg" eq "$hk_pg" 0
hk_t0=$SECONDS
hk_create hung2 "$hk/ch" /bin/bash "GU_WTF_CONFIG=$hk/cfg-timeout.yaml" "PATH=$hk/fakegit:$PATH"
hk_elapsed=$((SECONDS - hk_t0))
ck "hanging fetch (/bin/bash): within fetch_timeout_seconds + 2 of the no-fetch time (${hk_elapsed}s), exit 0" "rc=$hrc" eq "$([ "$hk_elapsed" -le $((hk_base + 3)) ] && echo fast):$hrc" "fast:0"

echo "hooks: WorktreeRemove"
hk_remove() { # PATH SHELL [ENV...]
  local p="$1" sh="$2"; shift 2
  hk_run worktree-remove.sh "$sh" "{\"hook_event_name\":\"WorktreeRemove\",\"session_id\":\"s1\",\"worktree_path\":\"$p\"}" ${1+"$@"}
}
hk_repo rm1
RM="$hk/rm1"
for hk_sh in $BASHES; do
  hk_create "clean-$(basename "$hk_sh")" "$RM" bash
  hk_p="$hso"
  hk_remove "$hk_p" "$hk_sh"
  ck "remove clean worktree ($hk_sh): exit 0" "rc=$hrc se=$hse" eq "$hrc" 0
  ck "  the directory is gone" "" test ! -e "$hk_p"
  ck "  git no longer lists it" "" eq "$(git -C "$RM" worktree list | grep -c "$hk_p")" 0
  ck "  the branch is kept" "" eq "$(git -C "$RM" branch --list "clean-$(basename "$hk_sh")" | tr -d ' ')" "clean-$(basename "$hk_sh")"
  ck "  stdout is empty" "$hso" eq "$hso" ""
done

hk_create dirty-untracked "$RM" bash
hk_p="$hso"
printf 'precious\n' > "$hk_p/new.txt"
hk_remove "$hk_p" bash
ck "remove a worktree with an untracked file: exit 1" "rc=$hrc se=$hse" eq "$hrc" 1
ck "  the directory and the file are still there" "" eq "$(cat "$hk_p/new.txt" 2>/dev/null)" "precious"
ck "  stderr says it was NOT removed" "$hse" has "$hse" "NOT removed"
ck "  the branch is kept" "" eq "$(git -C "$RM" branch --list dirty-untracked | tr -d ' +')" "dirty-untracked"
ck "  git still lists the worktree" "" has "$(git -C "$RM" worktree list)" "$hk_p"
hk_remove "$hk_p" /bin/bash
ck "remove a dirty worktree (/bin/bash): exit 1, still there" "rc=$hrc" eq "$hrc:$([ -f "$hk_p/new.txt" ] && echo kept)" "1:kept"

hk_create dirty-staged "$RM" bash
hk_p="$hso"
printf 'staged\n' > "$hk_p/s.txt"; git -C "$hk_p" add s.txt
hk_remove "$hk_p" bash
ck "remove a worktree with a staged file: exit 1, directory stays" "rc=$hrc" eq "$hrc:$([ -f "$hk_p/s.txt" ] && echo kept)" "1:kept"

# paths the hook must refuse
mkdir -p "$RM/other-dir" "$RM/.claude/worktrees/plain-dir"
printf 'x\n' > "$RM/other-dir/f"; printf 'x\n' > "$RM/.claude/worktrees/plain-dir/f"
hk_refuse() { # PATH LABEL EXPECTED_WORD_IN_STDERR
  hk_remove "$1" bash
  ck "refuse $2: exit 1" "rc=$hrc se=$hse" eq "$hrc" 1
  ck "  stdout is empty" "$hso" eq "$hso" ""
  [ -z "${3-}" ] || ck "  stderr names why ($3)" "$hse" has "$hse" "$3"
}
hk_refuse "$RM/other-dir" "a path outside .claude/worktrees" "not under"
ck "  the folder outside is untouched" "" test -f "$RM/other-dir/f"
hk_refuse "$RM" "the main checkout itself" "not under"
ck "  the main checkout is untouched" "" test -d "$RM/.git"
hk_refuse "$RM/.claude/worktrees" "the worktrees folder itself" "not under"
hk_refuse "$RM/.claude/worktrees/" "the worktrees folder with a trailing slash" "not under"
hk_refuse "$RM/.claude/worktrees/../other-dir" "a path with .." "component"
hk_refuse "$RM/.claude/worktrees/plain-dir/../.." "a path climbing out with .." "component"
hk_refuse "relative/.claude/worktrees/x" "a relative path" "not absolute"
hk_refuse "/" "the root folder" "not under"
mkdir -p "$hk/norepo/.claude/worktrees/x"
hk_refuse "$hk/norepo/.claude/worktrees/x" "a folder under .claude/worktrees that is in no repository" "not inside a git repository"
ck "  that folder is untouched" "" test -d "$hk/norepo/.claude/worktrees/x"
ck "  nothing under the refused paths was removed" "" test -d "$RM/other-dir"
hk_remove "$RM/.claude/worktrees/plain-dir" bash
ck "a plain folder under .claude/worktrees (not a worktree): exit 1, stays" "rc=$hrc se=$hse" eq "$hrc:$([ -f "$RM/.claude/worktrees/plain-dir/f" ] && echo kept)" "1:kept"
hk_remove "$RM/.claude/worktrees/dirty-untracked/" bash
ck "a trailing slash is accepted and git still refuses the dirty worktree" "rc=$hrc" eq "$hrc" 1

# a path already gone: prune, exit 0
hk_create vanished "$RM" bash
hk_p="$hso"
rm -rf "$hk_p"
ck "fixture: git lists the vanished worktree" "" has "$(git -C "$RM" worktree list)" "$hk_p"
hk_remove "$hk_p" bash
ck "remove an already-gone path: exit 0" "rc=$hrc se=$hse" eq "$hrc" 0
ck "  the stale entry is pruned" "" eq "$(git -C "$RM" worktree list | grep -c "worktrees/vanished")" 0
ck "  the branch is kept" "" eq "$(git -C "$RM" branch --list vanished | tr -d ' ')" "vanished"
hk_remove "$RM/.claude/worktrees/never-existed" /bin/bash
ck "remove a path that never existed (/bin/bash): exit 0" "rc=$hrc se=$hse" eq "$hrc" 0
hk_remove "$hk/gone-repo/.claude/worktrees/x" bash
ck "remove a gone path whose repository is also gone: exit 0" "rc=$hrc se=$hse" eq "$hrc" 0

# a worktree outside .claude/worktrees is never removed, even though git knows it
git -C "$RM" worktree add -q --detach "$hk/rm1-elsewhere"
hk_remove "$hk/rm1-elsewhere" bash
ck "a registered worktree outside .claude/worktrees is refused and stays" "rc=$hrc" eq "$hrc:$([ -d "$hk/rm1-elsewhere" ] && echo kept)" "1:kept"
git -C "$RM" worktree remove "$hk/rm1-elsewhere"

# bad input and no python3: fail closed
hk_run worktree-remove.sh bash "not json"
ck "remove on garbage input: exit 1" "rc=$hrc" eq "$hrc" 1
hk_run worktree-remove.sh bash "{\"cwd\":\"$RM\"}"
ck "remove without worktree_path: exit 1, names the key" "rc=$hrc se=$hse" eq "$hrc" 1
ck "  stderr names worktree_path" "$hse" has "$hse" "worktree_path"
hk_create nopy-remove "$RM" bash
hk_p="$hso"
hk_remove "$hk_p" bash "GU_WTF_PYTHON_CANDIDATES="
ck "remove without python3: exit 1, fail closed, worktree stays" "rc=$hrc se=$hse" eq "$hrc:$([ -d "$hk_p" ] && echo kept)" "1:kept"
ck "  clear message" "$hse" has "$hse" "no usable python3"
hk_remove "$hk_p" /bin/bash "GU_WTF_PYTHON_CANDIDATES="
ck "remove without python3 (/bin/bash): exit 1, worktree stays" "rc=$hrc" eq "$hrc:$([ -d "$hk_p" ] && echo kept)" "1:kept"
# and with python3 it goes
hk_remove "$hk_p" bash
ck "remove with python3 again: exit 0, gone" "rc=$hrc" eq "$hrc:$([ -d "$hk_p" ] && echo kept || echo gone)" "0:gone"

# a custom worktrees_dir governs removal too
hk_create custom2 "$hk/cw" bash "GU_WTF_CONFIG=$hk/cfg-wt.yaml"
hk_p="$hso"
hk_remove "$hk_p" bash
ck "worktrees_dir .wt but the default config reads .claude/worktrees: refused, stays" "rc=$hrc" eq "$hrc:$([ -d "$hk_p" ] && echo kept)" "1:kept"
hk_remove "$hk_p" bash "GU_WTF_CONFIG=$hk/cfg-wt.yaml"
ck "worktrees_dir .wt: removal under .wt works" "rc=$hrc se=$hse" eq "$hrc:$([ -d "$hk_p" ] && echo kept || echo gone)" "0:gone"

# ---- the full round trip through both hooks under /bin/bash, branch kept with its commit
hk_repo rt
hk_create round-trip "$hk/rt" /bin/bash
hk_p="$hso"
hk_gt -C "$hk_p" commit -q --allow-empty -m "work on the branch"
hk_tip=$(git -C "$hk_p" rev-parse HEAD)
hk_remove "$hk_p" /bin/bash
ck "round trip: removed, and the branch still holds its commit" "rc=$hrc se=$hse" eq "$hrc:$(git -C "$hk/rt" rev-parse round-trip)" "0:$hk_tip"
hk_create round-trip "$hk/rt" /bin/bash
ck "round trip: creating the name again attaches the kept branch at its tip" "rc=$hrc se=$hse" eq "$hrc:$(git -C "$hso" rev-parse HEAD)" "0:$hk_tip"

echo "hook-json: fields"
HJ="$PLUGIN/scripts/hook-json.sh"
CONF="$PLUGIN/scripts/wtf-conf.sh"
SL="$PLUGIN/scripts/statusline.sh"
flt="$T/fields"; mkdir -p "$flt/cwd" "$flt/bad" "$flt/noexec" "$flt/cnt"
fl_py=$(bash "$HJ" python 2>/dev/null)
printf '#!/bin/sh\nexit 1\n' > "$flt/bad/python3"; chmod +x "$flt/bad/python3"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$fl_py" > "$flt/noexec/python3"; chmod -x "$flt/noexec/python3"
# A counter appends one line per python3 start, then runs the real one.
printf '#!/bin/sh\necho x >> "%s/count"\nexec "%s" "$@"\n' "$flt/cnt" "$fl_py" > "$flt/cnt/python3"; chmod +x "$flt/cnt/python3"
fl_count() { wc -l < "$flt/cnt/count" | tr -d ' '; }

# fields_case LABEL JSON EXPECTED_STDOUT EXPECTED_RC PATH...: the CLI, under each bash.
fields_case() {
  local label=$1 json=$2 want=$3 wrc=$4 sh out; shift 4
  for sh in $BASHES; do
    out=$(cd "$flt/cwd" && printf '%s' "$json" | "$sh" "$HJ" fields "$@" 2>/dev/null; printf 'rc=%s' "$?")
    ck "fields $label ($sh)" "got '$out'" eq "$out" "${want}rc=$wrc"
  done
}
fields_case "nested paths, one line each" \
  '{"model":{"display_name":"Opus"},"rate_limits":{"five_hour":{"used_percentage":18.5}}}' \
  $'Opus\n18.5\n' 0 model.display_name rate_limits.five_hour.used_percentage
fields_case "a top-level key" '{"a":"x"}' $'x\n' 0 a
fields_case "numbers and booleans are JSON text" \
  '{"i":42,"f":1.5,"e":1.5e-05,"t":true,"z":false,"n":-3,"zero":0}' \
  $'42\n1.5\n1.5e-05\ntrue\nfalse\n-3\n0\n' 0 i f e t z n zero
fields_case "an empty string is an empty line" '{"s":""}' $'\n' 0 s
fields_case "a UTF-8 string passes through" '{"s":"café é"}' $'café é\n' 0 s
fields_case "a missing path is an empty line, order is kept" '{"a":"x","c":"z"}' $'x\n\nz\n' 0 a b c
fields_case "a missing nested path" '{"a":{"b":1}}' $'\n\n' 0 a.c x.y
fields_case "null is an empty line" '{"a":null,"b":{"c":null}}' $'\n\n' 0 a b.c
fields_case "an array value is an empty line" '{"l":[1,2],"e":[]}' $'\n\n' 0 l e
fields_case "an object value is an empty line" '{"o":{"k":"v"},"e":{}}' $'\n\n' 0 o e
fields_case "an intermediate that is a string, a number or an array" \
  '{"s":"x","n":1,"l":[{"k":1}]}' $'\n\n\n\n' 0 s.k n.k l.0 l.k
fields_case "a key that holds a dot cannot be named" '{"a.b":1,"a":{"b":2}}' $'2\n' 0 a.b
fields_case "the same path twice" '{"a":1}' $'1\n1\n' 0 a a
fields_case "an empty path is an empty line" '{"a":1,"":2}' $'2\n' 0 ""
fields_case "a value with a newline is flattened to one space" '{"a":"l1\nl2"}' $'l1 l2\n' 0 a
fields_case "a value with CRLF and CR is flattened" '{"a":"x\r\ny\rz"}' $'x y z\n' 0 a
fields_case "a value with several newlines" '{"a":"\n\nq\n","b":"after"}' $'  q \nafter\n' 0 a b
fields_case "a value that looks like a command substitution" '{"a":"$(touch pwned)"}' $'$(touch pwned)\n' 0 a
fields_case "a value with quotes and backticks" '{"a":"it'"'"'s `x` \"q\""}' $'it\'s `x` "q"\n' 0 a
for fl_in in "" "   " "x" "[1]" '"s"' "42" "null" '{"a"' '{"a":NaN}' '{"a":1,}'; do
  fields_case "non-object input $(printf '%q' "$fl_in") prints one empty line per path, exit 1" "$fl_in" $'\n\n' 1 a b
done
ck "no file was created by shell-looking values" "$(ls "$flt/cwd")" eq "$(ls "$flt/cwd")x" "x"

# Paths reach python through argv, never through its source.
fields_case "a shell-looking path is only a key" '{"a":1}' $'\n' 0 '$(touch pwned).x'
fields_case "a python-looking path is only a key" '{"a":1}' $'\n' 0 "'); import os; os.system('touch pwned')#"
fields_case "a path of dashes and spaces is only a key" '{"-x":5,"a b":6}' $'5\n6\n' 0 -x "a b"
ck "no file was created by shell-looking or python-looking paths" "$(ls "$flt/cwd")" eq "$(ls "$flt/cwd")x" "x"

# Usage, exit codes, python3.
for sh in $BASHES; do
  out=$(printf '{}' | "$sh" "$HJ" fields 2>&1 >/dev/null); rc=$?
  ck "fields without a path: exit 2, usage on stderr ($sh)" "rc=$rc" eq "$rc:${out%%$'\n'*}" "2:usage: hook-json.sh python"
  out=$("$sh" "$HJ" --help)
  ck "usage lists fields ($sh)" "$out" has "$out" "fields PATH..."
  out=$(printf '{"a":"x"}' | GU_WTF_PYTHON_CANDIDATES="" "$sh" "$HJ" fields a 2>"$flt/err"); rc=$?
  ck "fields with no usable python3: exit 3, stdout empty ($sh)" "rc=$rc out='$out'" eq "$rc:$out" "3:"
  fl_err=$(cat "$flt/err")
  ck "  stderr says wtf: no usable python3 ($sh)" "$fl_err" has "$fl_err" "wtf: no usable python3 (looked at: nothing)"
  out=$(printf '{"a":"x"}' | GU_WTF_PYTHON_CANDIDATES="$flt/bad/python3:$flt/noexec/python3:$flt/missing/python3" "$sh" "$HJ" fields a 2>"$flt/err"); rc=$?
  fl_err=$(cat "$flt/err")
  ck "fields with only unusable candidates: exit 3, each candidate named once ($sh)" "rc=$rc err='$fl_err'" eq "$rc:$out:$fl_err" "3::wtf: no usable python3 (looked at: $flt/bad/python3, $flt/noexec/python3, $flt/missing/python3)"
  out=$(printf '{"a":"x"}' | GU_WTF_PYTHON_CANDIDATES="$flt/bad/python3:$flt/noexec/python3::$flt/cnt/python3" "$sh" "$HJ" fields a 2>/dev/null); rc=$?
  ck "fields skips a failing, a non-executable and an empty candidate ($sh)" "rc=$rc out='$out'" eq "$rc:$out" "0:x"
done

# One python3 start per call, with no separate probe.
: > "$flt/cnt/count"
printf '{"a":{"b":1}}' | GU_WTF_PYTHON_CANDIDATES="$flt/cnt/python3" bash "$HJ" fields a.b a.c x y z >/dev/null
ck "fields starts python3 once for five paths" "starts=$(fl_count)" eq "$(fl_count)" 1
: > "$flt/cnt/count"
printf 'not json' | GU_WTF_PYTHON_CANDIDATES="$flt/cnt/python3" bash "$HJ" fields a b >/dev/null
ck "fields starts python3 once on input that is not an object" "starts=$(fl_count)" eq "$(fl_count)" 1
: > "$flt/cnt/count"
printf '{"a":1}' | GU_WTF_PYTHON_CANDIDATES="$flt/bad/python3:$flt/cnt/python3" bash "$HJ" fields a >/dev/null
ck "a failing candidate before it does not touch the counted python3" "starts=$(fl_count)" eq "$(fl_count)" 1

# Sourced: hj_fields works, caches the python3 it used, and probes nothing.
for sh in $BASHES; do
  out=$(printf '{"k":"v","n":3}' | "$sh" -c '. "$1"; hj_read; hj_fields k n nope; echo "rc=$?"' _ "$HJ" 2>&1)
  ck "hj_fields works when sourced ($sh)" "$out" eq "$out" $'v\n3\n\nrc=0'
  out=$("$sh" -c '. "$1"; HJ_INPUT=garbage; hj_fields a b; echo "rc=$?"; hj_fields; echo "rc=$?"' _ "$HJ" 2>&1)
  ck "hj_fields on garbage prints one empty line per path and returns 1; no path returns 2 ($sh)" "$out" eq "$out" $'\n\nrc=1\nrc=2'
  out=$(GU_WTF_PYTHON_CANDIDATES="$flt/bad/python3" "$sh" -c '. "$1"; HJ_INPUT="{}"; hj_fields a; echo "rc=$?"' _ "$HJ" 2>/dev/null)
  ck "hj_fields without python3 returns 3 ($sh)" "$out" eq "$out" "rc=3"
done
: > "$flt/cnt/count"
GU_WTF_PYTHON_CANDIDATES="$flt/cnt/python3" bash -c '. "$1"; HJ_INPUT="{\"a\":1}"; hj_fields a >/dev/null; hj_fields a >/dev/null; hj_get a >/dev/null' _ "$HJ"
ck "sourced: two hj_fields calls and one hj_get start python3 three times (the probe is skipped)" "starts=$(fl_count)" eq "$(fl_count)" 3

echo "wtf-conf: statusline_bar_width"
slc="$T/slconf"; mkdir -p "$slc"
sl_env() { env -u GU_WTF_CONFIG -u CLAUDE_PLUGIN_DATA -u GU_WTF_PYTHON_CANDIDATES "$@"; }
sl_cfg() { # VALUE EXPECTED_RC EXPECTED_STDOUT: `wtf-conf.sh get statusline_bar_width` on a one-key file
  local sh out
  printf 'statusline_bar_width: %s\n' "$1" > "$slc/w.yaml"
  for sh in $BASHES; do
    out=$(sl_env GU_WTF_CONFIG="$slc/w.yaml" "$sh" "$CONF" get statusline_bar_width 2>"$slc/err"; printf 'rc=%s' "$?")
    ck "statusline_bar_width $1 -> rc $2 ($sh)" "got '$out'" eq "$out" "$3rc=$2"
  done
}
sl_cfg 1 0 $'1\n'
sl_cfg 20 0 $'20\n'
sl_cfg 40 0 $'40\n'
sl_cfg 7 0 $'7\n'
sl_cfg_bad() { # VALUE: rc 1, nothing on stdout, "file:line: ... positive integer" on stderr
  local out
  printf 'statusline_bar_width: %s\n' "$1" > "$slc/w.yaml"
  out=$(sl_env GU_WTF_CONFIG="$slc/w.yaml" bash "$CONF" get statusline_bar_width 2>&1 >/dev/null); rc=$?
  ck "statusline_bar_width $1 is refused with file:line (rc=$rc)" "$out" eq "$rc:${out%%positive integer*}" "1:wtf: $slc/w.yaml:1: statusline_bar_width must be a "
  ck "  and says positive integer of at most 40" "$out" has "$out" "positive integer of at most 40"
}
sl_cfg_bad 0
sl_cfg_bad 41
sl_cfg_bad 100
sl_cfg_bad -3
sl_cfg_bad abc
sl_cfg_bad "'2x'"
sl_cfg_bad 12345678901
sl_cfg_bad 3.5
out=$(sl_env bash "$CONF" get statusline_bar_width)
ck "the shipped statusline_bar_width is 10" "$out" eq "$out" 10
out=$(bash "$CONF" --help)
ck "wtf-conf usage lists statusline_bar_width" "$out" has "$out" "statusline_bar_width"
ck "the shipped wtf.yaml documents statusline_bar_width" "" grep -q '^statusline_bar_width: 10$' "$PLUGIN/config/wtf.yaml"

echo "statusline.sh"
slt="$T/sl"; mkdir -p "$slt/cnt" "$slt/bad"
sl_py=$fl_py
printf '#!/bin/sh\nexit 1\n' > "$slt/bad/python3"; chmod +x "$slt/bad/python3"
printf '#!/bin/sh\necho x >> "%s/cnt/count"\nexec "%s" "$@"\n' "$slt" "$sl_py" > "$slt/cnt/python3"; chmod +x "$slt/cnt/python3"
sl_count() { wc -l < "$slt/cnt/count" | tr -d ' '; }
sl_bar() { # FILLED WIDTH: the bar the contract describes
  local i=1 s=""
  while [ "$i" -le "$2" ]; do
    if [ "$i" -le "$1" ]; then s="${s}▓"; else s="${s}░"; fi
    i=$((i + 1))
  done
  printf '%s' "$s"
}
# sl_case LABEL JSON EXPECTED_LINE [ENV=VALUE...]: one line, exit 0, nothing on stderr, under each bash.
sl_case() {
  local label=$1 json=$2 want=$3 sh out; shift 3
  for sh in $BASHES; do
    out=$(printf '%s' "$json" | sl_env ${@+"$@"} "$sh" "$SL" 2>"$slt/err"; printf 'rc=%s' "$?")
    ck "$label ($sh)" "got '$out'" eq "$out" "$want"$'\nrc=0'
  done
  ck "  and nothing on stderr" "$(cat "$slt/err")" eq "$(cat "$slt/err")" ""
}
SL_SAMPLE='{"model":{"display_name":"Opus"},"cost":{"total_cost_usd":1.23,"total_duration_ms":385000},"context_window":{"used_percentage":42}}'
sl_case "the paste's sample" "$SL_SAMPLE" '[Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s'
sl_case "with the 5-hour limit" \
  '{"model":{"display_name":"Opus"},"cost":{"total_cost_usd":1.23,"total_duration_ms":385000},"context_window":{"used_percentage":42},"rate_limits":{"five_hour":{"used_percentage":18,"resets_at":1738425600}}}' \
  '[Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s | 5h limit 18%'
sl_case "the limit is truncated, not rounded" \
  '{"model":{"display_name":"Opus"},"rate_limits":{"five_hour":{"used_percentage":23.9}}}' \
  '[Opus] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s | 5h limit 23%'
sl_case "a limit of 0 is shown" '{"model":{"display_name":"S"},"rate_limits":{"five_hour":{"used_percentage":0}}}' \
  '[S] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s | 5h limit 0%'
sl_case "a limit above 100 is clamped" '{"model":{"display_name":"S"},"rate_limits":{"five_hour":{"used_percentage":250}}}' \
  '[S] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s | 5h limit 100%'
sl_case "a null limit is left out" '{"model":{"display_name":"S"},"rate_limits":{"five_hour":{"used_percentage":null}}}' \
  '[S] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'
sl_case "a rate_limits object without five_hour is left out" '{"model":{"display_name":"S"},"rate_limits":{"seven_day":{"used_percentage":41.2}}}' \
  '[S] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'
sl_case "a non-numeric limit is left out" '{"model":{"display_name":"S"},"rate_limits":{"five_hour":{"used_percentage":true}}}' \
  '[S] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'

# The bar: width from the config, clamping, flooring.
printf 'statusline_bar_width: 20\n' > "$slt/w20.yaml"
printf 'statusline_bar_width: 40\n' > "$slt/w40.yaml"
printf 'statusline_bar_width: 1\n' > "$slt/w1.yaml"
printf 'statusline_bar_width: 41\n' > "$slt/w41.yaml"
printf 'statusline_bar_width: 0\n' > "$slt/w0.yaml"
printf 'statusline_bar_width: ten\n' > "$slt/wbad.yaml"
printf 'max_fan_out: 3\nstatusline_bar_width: 5\n' > "$slt/w5.yaml"
printf 'this is: not: valid: yaml\n\tx\n' > "$slt/junk.yaml"
sl_case "a bar width of 20 from GU_WTF_CONFIG" "$SL_SAMPLE" "[Opus] \$1.23 | ctx $(sl_bar 8 20) 42% | 6m 25s" GU_WTF_CONFIG="$slt/w20.yaml"
sl_case "a bar width of 40, 42% fills 16" "$SL_SAMPLE" "[Opus] \$1.23 | ctx $(sl_bar 16 40) 42% | 6m 25s" GU_WTF_CONFIG="$slt/w40.yaml"
sl_case "a bar width of 1, 42% fills none" "$SL_SAMPLE" "[Opus] \$1.23 | ctx $(sl_bar 0 1) 42% | 6m 25s" GU_WTF_CONFIG="$slt/w1.yaml"
sl_case "a bar width of 5 among other keys" "$SL_SAMPLE" "[Opus] \$1.23 | ctx $(sl_bar 2 5) 42% | 6m 25s" GU_WTF_CONFIG="$slt/w5.yaml"
sl_case "a bar width above 40 falls back to 10" "$SL_SAMPLE" "[Opus] \$1.23 | ctx $(sl_bar 4 10) 42% | 6m 25s" GU_WTF_CONFIG="$slt/w41.yaml"
sl_case "a bar width of 0 falls back to 10" "$SL_SAMPLE" "[Opus] \$1.23 | ctx $(sl_bar 4 10) 42% | 6m 25s" GU_WTF_CONFIG="$slt/w0.yaml"
sl_case "a bar width that is not a number falls back to 10" "$SL_SAMPLE" "[Opus] \$1.23 | ctx $(sl_bar 4 10) 42% | 6m 25s" GU_WTF_CONFIG="$slt/wbad.yaml"
sl_case "a config that does not parse falls back to 10" "$SL_SAMPLE" "[Opus] \$1.23 | ctx $(sl_bar 4 10) 42% | 6m 25s" GU_WTF_CONFIG="$slt/junk.yaml"
sl_case "a GU_WTF_CONFIG that does not exist falls back to 10" "$SL_SAMPLE" "[Opus] \$1.23 | ctx $(sl_bar 4 10) 42% | 6m 25s" GU_WTF_CONFIG="$slt/missing.yaml"
mkdir -p "$slt/pdata"
printf 'statusline_bar_width: 15\n' > "$slt/pdata/wtf.yaml"
sl_case "a bar width from CLAUDE_PLUGIN_DATA" "$SL_SAMPLE" "[Opus] \$1.23 | ctx $(sl_bar 6 15) 42% | 6m 25s" CLAUDE_PLUGIN_DATA="$slt/pdata"

sl_pct() { # LABEL PERCENT_JSON EXPECTED_PERCENT_TEXT EXPECTED_FILLED
  sl_case "context $1" "{\"model\":{\"display_name\":\"M\"},\"context_window\":{\"used_percentage\":$2}}" \
    "[M] \$0.00 | ctx $(sl_bar "$4" 10) $3% | 0m 0s"
}
sl_pct "0%" 0 0 0
sl_pct "9% fills none (floor)" 9 9 0
sl_pct "10% fills one" 10 10 1
sl_pct "99% fills nine" 99 99 9
sl_pct "100%" 100 100 10
sl_pct "150% is clamped to 100" 150 100 10
sl_pct "-5% is clamped to 0" -5 0 0
sl_pct "42.9% is truncated to 42" 42.9 42 4
sl_pct "-0.5% is 0" -0.5 0 0
sl_pct "null is 0" null 0 0
sl_pct "a string is 0" '"high"' 0 0
sl_pct "a boolean is 0" true 0 0
sl_pct "a JSON exponent form is read by value (4.2e1)" 4.2e1 42 4
sl_pct "a tiny exponent form is 0 (1e-7)" 1e-7 0 0
sl_pct "an absurdly long number is clamped to 100" 99999999999999999999999 100 10

# Missing pieces.
sl_case "no model shows ?" '{"cost":{"total_cost_usd":1.23,"total_duration_ms":385000},"context_window":{"used_percentage":42}}' \
  '[?] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s'
sl_case "a null model shows ?" '{"model":{"display_name":null}}' '[?] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'
sl_case "an empty model shows ?" '{"model":{"display_name":""}}' '[?] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'
sl_case "control characters are removed from the model" '{"model":{"display_name":"Op\u001b[31mus\u0007"}}' '[Op[31mus] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'
sl_case "a model with a newline stays on one line" '{"model":{"display_name":"A\nB"}}' '[A B] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'
sl_case "a UTF-8 model name" '{"model":{"display_name":"Sonnet é"}}' '[Sonnet é] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'
sl_case "no cost shows 0.00" '{"model":{"display_name":"M"},"cost":{"total_duration_ms":385000}}' '[M] $0.00 | ctx ░░░░░░░░░░ 0% | 6m 25s'
sl_case "no duration shows 0m 0s" '{"model":{"display_name":"M"},"cost":{"total_cost_usd":2}}' '[M] $2.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'
sl_case "no context_window shows 0%" '{"model":{"display_name":"M"},"cost":{"total_cost_usd":2,"total_duration_ms":1000}}' '[M] $2.00 | ctx ░░░░░░░░░░ 0% | 0m 1s'
sl_case "an empty object shows every default" '{}' '[?] $0.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'

# Cost: two decimals, half up, from the text.
sl_cost() { # COST_JSON EXPECTED
  sl_case "cost $1 prints \$$2" "{\"model\":{\"display_name\":\"M\"},\"cost\":{\"total_cost_usd\":$1}}" "[M] \$$2 | ctx ░░░░░░░░░░ 0% | 0m 0s"
}
sl_cost 0 0.00
sl_cost 7 7.00
sl_cost 1.2 1.20
sl_cost 1.23 1.23
sl_cost 0.01234 0.01
sl_cost 0.125 0.13
sl_cost 0.005 0.01
sl_cost 0.004 0.00
sl_cost 1.005 1.01
sl_cost 1.994 1.99
sl_cost 1.995 2.00
sl_cost 99.999 100.00
sl_cost 1234.5 1234.50
sl_cost 1.5e-05 0.00
sl_cost 1.5e2 150.00
sl_cost 1.5e16 15000000000000000.00
sl_cost -2.5 0.00
sl_cost null 0.00
sl_cost '"abc"' 0.00
sl_cost true 0.00
sl_cost 123456789012345678 999999999999.99

# Time: whole minutes and seconds.
sl_ms() { # MS_JSON EXPECTED_TEXT
  sl_case "duration $1 ms is $2" "{\"model\":{\"display_name\":\"M\"},\"cost\":{\"total_duration_ms\":$1}}" "[M] \$0.00 | ctx ░░░░░░░░░░ 0% | $2"
}
sl_ms 0 "0m 0s"
sl_ms 999 "0m 0s"
sl_ms 1000 "0m 1s"
sl_ms 59999 "0m 59s"
sl_ms 60000 "1m 0s"
sl_ms 385000 "6m 25s"
sl_ms 385000.9 "6m 25s"
sl_ms 3600000 "60m 0s"
sl_ms 90061000 "1501m 1s"
sl_ms -5000 "0m 0s"
sl_ms null "0m 0s"
sl_ms '"x"' "0m 0s"

# Garbage in, "[?]" out, exit 0.
for sl_in in "" "   " "garbage" "[1]" '"s"' "42" "null" '{"model":' '{"a":NaN}' '{{{'; do
  sl_case "input $(printf '%q' "$sl_in") prints [?]" "$sl_in" '[?]'
done
for sh in $BASHES; do
  out=$(sl_env "$sh" "$SL" </dev/null 2>/dev/null; printf 'rc=%s' "$?")
  ck "stdin from /dev/null prints [?], exit 0 ($sh)" "got '$out'" eq "$out" $'[?]\nrc=0'
  out=$(printf '%s' "$SL_SAMPLE" | sl_env GU_WTF_PYTHON_CANDIDATES="$slt/bad/python3" "$sh" "$SL" 2>"$slt/err"; printf 'rc=%s' "$?")
  ck "no usable python3 prints [?], exit 0 ($sh)" "got '$out'" eq "$out" $'[?]\nrc=0'
  ck "  and nothing on stderr ($sh)" "$(cat "$slt/err")" eq "$(cat "$slt/err")" ""
  out=$(printf '%s' "$SL_SAMPLE" | sl_env GU_WTF_PYTHON_CANDIDATES="" "$sh" "$SL" 2>/dev/null; printf 'rc=%s' "$?")
  ck "an empty python3 candidate list prints [?], exit 0 ($sh)" "got '$out'" eq "$out" $'[?]\nrc=0'
done

# It finds hook-json.sh (and wtf-conf.sh) next to itself, through symlinks, and nowhere else.
sld="$T/sl-install"; mkdir -p "$sld/one" "$sld/links/deep"
cp "$PLUGIN/scripts/statusline.sh" "$PLUGIN/scripts/hook-json.sh" "$sld/one/"
chmod +x "$sld/one/statusline.sh"
for sh in $BASHES; do
  out=$(printf '%s' "$SL_SAMPLE" | sl_env "$sh" "$sld/one/statusline.sh" 2>/dev/null; printf 'rc=%s' "$?")
  ck "a copy with only hook-json.sh next to it works ($sh)" "got '$out'" eq "$out" $'[Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s\nrc=0'
  out=$(printf '%s' "$SL_SAMPLE" | sl_env GU_WTF_CONFIG="$slt/w20.yaml" "$sh" "$sld/one/statusline.sh" 2>/dev/null; printf 'rc=%s' "$?")
  ck "  without wtf-conf.sh the width is 10 whatever the config says ($sh)" "got '$out'" eq "$out" $'[Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s\nrc=0'
done
ln -sf "$sld/one/statusline.sh" "$sld/links/statusline.sh"
ln -sf "../statusline.sh" "$sld/links/deep/statusline.sh"
ln -sf "$sld/links/deep/statusline.sh" "$sld/links/chain"
for sh in $BASHES; do
  for fl_link in "$sld/links/statusline.sh" "$sld/links/deep/statusline.sh" "$sld/links/chain"; do
    out=$(printf '%s' "$SL_SAMPLE" | sl_env "$sh" "$fl_link" 2>/dev/null; printf 'rc=%s' "$?")
    ck "symlink ${fl_link#"$sld"/} finds hook-json.sh next to the real file ($sh)" "got '$out'" eq "$out" $'[Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s\nrc=0'
  done
done
ln -sf "$PLUGIN/scripts/statusline.sh" "$sld/links/to-plugin"
out=$(printf '%s' "$SL_SAMPLE" | sl_env GU_WTF_CONFIG="$slt/w20.yaml" bash "$sld/links/to-plugin" 2>/dev/null)
ck "a symlink to the plugin copy finds wtf-conf.sh there too" "$out" eq "$out" "[Opus] \$1.23 | ctx $(sl_bar 8 20) 42% | 6m 25s"
mkdir -p "$sld/alone"
cp "$PLUGIN/scripts/statusline.sh" "$sld/alone/"
chmod +x "$sld/alone/statusline.sh"
for sh in $BASHES; do
  out=$(printf '%s' "$SL_SAMPLE" | sl_env "$sh" "$sld/alone/statusline.sh" 2>"$slt/err"; printf 'rc=%s' "$?")
  ck "without hook-json.sh next to it: [?], exit 0, nothing on stderr ($sh)" "got '$out' err='$(cat "$slt/err")'" eq "$out$(cat "$slt/err")" $'[?]\nrc=0'
done
out=$(cd "$sld/one" && printf '%s' "$SL_SAMPLE" | sl_env ./statusline.sh 2>/dev/null)
ck "run as ./statusline.sh from its own folder (executable bit, shebang)" "$out" eq "$out" '[Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s'
out=$(cd "$sld/one/.." && printf '%s' "$SL_SAMPLE" | sl_env one/statusline.sh 2>/dev/null)
ck "run through a relative path from another folder" "$out" eq "$out" '[Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s'
ck "statusline.sh is executable" "" test -x "$SL"

# Exactly one python3 start per run.
for sh in $BASHES; do
  : > "$slt/cnt/count"
  printf '%s' "$SL_SAMPLE" | sl_env GU_WTF_PYTHON_CANDIDATES="$slt/cnt/python3" "$sh" "$SL" >/dev/null 2>&1
  ck "one python3 start for the sample ($sh)" "starts=$(sl_count)" eq "$(sl_count)" 1
  : > "$slt/cnt/count"
  printf '%s' '{"model":{"display_name":"M"},"rate_limits":{"five_hour":{"used_percentage":3}}}' \
    | sl_env GU_WTF_PYTHON_CANDIDATES="$slt/cnt/python3" GU_WTF_CONFIG="$slt/w20.yaml" "$sh" "$SL" >/dev/null 2>&1
  ck "one python3 start with a limit and a config file ($sh)" "starts=$(sl_count)" eq "$(sl_count)" 1
  : > "$slt/cnt/count"
  printf '%s' 'garbage' | sl_env GU_WTF_PYTHON_CANDIDATES="$slt/cnt/python3" "$sh" "$SL" >/dev/null 2>&1
  ck "one python3 start on garbage ($sh)" "starts=$(sl_count)" eq "$(sl_count)" 1
  : > "$slt/cnt/count"
  printf '%s' "$SL_SAMPLE" | sl_env GU_WTF_PYTHON_CANDIDATES="$slt/bad/python3:$slt/cnt/python3" "$sh" "$SL" >/dev/null 2>&1
  ck "a failing candidate first adds no start of the counted python3 ($sh)" "starts=$(sl_count)" eq "$(sl_count)" 1
done

# It sources nothing; sourced, it defines functions only and runs nothing.
ck "statusline.sh has no source or dot command" "" eq "$(grep -cE '^[[:space:]]*(\.|source)[[:space:]]' "$SL")" 0
ck "statusline.sh has no jq" "" eq "$(grep -v '^[[:space:]]*#' "$SL" | grep -c 'jq')" 0
for sh in $BASHES; do
  out=$("$sh" -c '. "$1"; echo done' _ "$SL" </dev/null 2>&1)
  ck "sourcing prints nothing and reads no stdin ($sh)" "$out" eq "$out" "done"
  out=$("$sh" -c 'a=$( { set +o; shopt -p; } 2>&1 ); . "$1"; b=$( { set +o; shopt -p; } 2>&1 ); [ "$a" = "$b" ] && echo same' _ "$SL" </dev/null)
  ck "sourcing changes no shell option ($sh)" "$out" eq "$out" "same"
  out=$("$sh" -c '. "$1"; declare -F | grep -c -v "^declare -f _sl_"' _ "$SL" </dev/null)
  ck "sourcing defines no function outside the _sl_ prefix ($sh)" "$out" eq "$out" 0
  out=$("$sh" -c '. "$1"; declare -F | grep -c "^declare -f _sl_"' _ "$SL" </dev/null)
  ck "sourcing does define the _sl_ functions ($sh)" "$out" test "${out:-0}" -gt 0
done

# Locale: the cost never depends on the decimal separator.
if [ "$(locale -a 2>/dev/null | grep -c '^de_DE')" -gt 0 ]; then
  fl_loc=$(locale -a | grep '^de_DE' | head -1)
  for sh in $BASHES; do
    out=$(printf '%s' '{"model":{"display_name":"M"},"cost":{"total_cost_usd":1234.567,"total_duration_ms":61000},"context_window":{"used_percentage":55.5},"rate_limits":{"five_hour":{"used_percentage":7.7}}}' \
      | LC_ALL="$fl_loc" LC_NUMERIC="$fl_loc" LANG="$fl_loc" env -u GU_WTF_CONFIG "$sh" "$SL" 2>/dev/null)
    ck "under a comma-decimal locale ($fl_loc) the line is unchanged ($sh)" "$out" eq "$out" '[M] $1234.57 | ctx ▓▓▓▓▓░░░░░ 55% | 1m 1s | 5h limit 7%'
    out=$(printf '%s' '{"cost":{"total_cost_usd":1.5e16}}' | LC_ALL="$fl_loc" LC_NUMERIC="$fl_loc" env -u GU_WTF_CONFIG "$sh" "$SL" 2>/dev/null)
    ck "under a comma-decimal locale an exponent cost is still formatted ($sh)" "$out" eq "$out" '[?] $15000000000000000.00 | ctx ░░░░░░░░░░ 0% | 0m 0s'
  done
else
  ck "no comma-decimal locale is installed: the locale check is skipped" "" true
fi

echo "hook-json: here-string free"
ck "no here-string in hook-json.sh" "" test -z "$(grep -n '<<<' "$PLUGIN/scripts/hook-json.sh")"

echo "statusline-install"

# --- fixtures ----------------------------------------------------------------
# A fixture plugin folder holds the real statusline-install.sh and hook-json.sh
# and a stand-in statusline.sh that prints how many bytes of stdin it got, so a
# compose test can see that both commands received all of it. Every run sets
# CLAUDE_CONFIG_DIR under $T and HOME to a folder nobody may open, so the real
# user settings can never be read or written.
SL="$T/sl"
SL_PLUG="$SL/plug"
SLI="$SL_PLUG/scripts/statusline-install.sh"
SL_LOCKED="$SL/locked-user-dir"
mkdir -p "$SL_PLUG/scripts" "$SL_PLUG/.claude-plugin" "$SL_LOCKED" "$SL/bin"
cp "$PLUGIN/scripts/statusline-install.sh" "$PLUGIN/scripts/hook-json.sh" "$SL_PLUG/scripts/"
# shellcheck disable=SC2016 # the stand-in's text is literal
printf '%s\n' '#!/usr/bin/env bash' 'in=$(cat; printf x); in=${in%x}' 'printf "[ours:%s]\n" "${#in}"' \
  > "$SL_PLUG/scripts/statusline.sh"
chmod 0755 "$SL_PLUG/scripts/"*.sh
printf '{"name":"gu-wtf","version":"9.9.9"}\n' > "$SL_PLUG/.claude-plugin/plugin.json"
chmod 000 "$SL_LOCKED"
SL_PY=$(bash "$PLUGIN/scripts/hook-json.sh" python 2>/dev/null)

SL_CFG=""      # the config dir of the current case
SL_OUT=""; SL_ERR=""; SL_RC=0
# sl_new NAME: a fresh, empty config dir for one case.
sl_new() { SL_CFG="$SL/cfg-$1"; rm -rf "$SL_CFG"; mkdir -p "$SL_CFG"; }
# sl_run SHELL ARGS...: run the fixture installer; sets SL_OUT, SL_ERR, SL_RC.
sl_run() {
  local sh="$1"; shift
  SL_OUT=$(HOME="$SL_LOCKED" CLAUDE_CONFIG_DIR="$SL_CFG" "$sh" "$SLI" "$@" 2>"$SL/err"); SL_RC=$?
  SL_ERR=$(cat "$SL/err")
}
# sl_settings JSON: write settings.json of the current case.
sl_settings() { printf '%s\n' "$1" > "$SL_CFG/settings.json"; }
# sl_snap DIR: every path under DIR with its mode and a checksum of its bytes.
sl_snap() {
  "$SL_PY" -I -c '
import hashlib, os, sys
root = sys.argv[1]
for base, dirs, files in os.walk(root):
    dirs.sort()
    for name in sorted(dirs + files):
        p = os.path.join(base, name)
        st = os.lstat(p)
        if os.path.islink(p):
            kind = "link " + os.readlink(p)
        elif os.path.isdir(p):
            kind = "dir"
        else:
            with open(p, "rb") as fh:
                kind = hashlib.sha256(fh.read()).hexdigest()
        print("%s %o %s" % (os.path.relpath(p, root), st.st_mode & 0o7777, kind))
' "$1"
}
# sl_json FILE EXPR: evaluate a python expression over the JSON in FILE as `d`.
sl_json() {
  "$SL_PY" -I -c '
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
print(eval(sys.argv[2]))
' "$1" "$2"
}
sl_backups() { find "$SL_CFG" -maxdepth 1 -name 'settings.json.bak.*' | wc -l | tr -d ' '; }
# sl_status_is STATE FILES: --status prints these two lines.
sl_status_is() {
  sl_run bash --status
  has "$SL_OUT" "state: $1" && has "$SL_OUT" "files: $2" && [ "$SL_RC" = 0 ]
}

ORIG='{
  "zeta": {"nested": [1, 2.5, true, null], "s": "café ✓"},
  "statusLine": {"type": "command", "command": "printf \"old-line\\n\"", "padding": 2},
  "alpha": "last",
  "num": 1e3
}'
ORIG_SL='{"type": "command", "command": "printf \"old-line\\n\"", "padding": 2}'
NOSL='{
  "zeta": {"nested": [1, 2.5, true, null], "s": "café ✓"},
  "alpha": "last",
  "num": 1e3
}'

# --- usage -------------------------------------------------------------------
sl_new usage
for args in "--bogus" "-x" "--compose --replace" "--status --uninstall" "--status --preview" "extra"; do
  # shellcheck disable=SC2086
  sl_run bash $args
  ck "usage error for '$args' exits 2" "rc=$SL_RC" eq "$SL_RC" 2
done
sl_run bash -h
ck "-h exits 0 and prints usage" "rc=$SL_RC" eq "$SL_RC:$(has "$SL_OUT" usage: && echo y)" "0:y"
sl_run bash --help
ck "--help exits 0" "rc=$SL_RC" eq "$SL_RC" 0
ck "usage errors write nothing" "$(ls -A "$SL_CFG")" eq "$(ls -A "$SL_CFG")" ""

# --- state none: no settings.json at all, under each bash ---------------------
for sh in $BASHES; do
  sl_new "none-absent-${sh##*/}"
  ck "none (no file): --status says none, missing ($sh)" "$SL_OUT" sl_status_is none missing
  ck "  and names the settings file" "$SL_OUT" has "$SL_OUT" "settings: $SL_CFG/settings.json"
  ck "  and the command is -" "$SL_OUT" has "$SL_OUT" "command: -"
  sl_run "$sh"
  ck "install with no settings.json exits 0 ($sh)" "rc=$SL_RC $SL_ERR" eq "$SL_RC" 0
  ck "  settings.json is created with mode 600" "" eq "$(sl_snap "$SL_CFG" | sed -n 's/^settings.json \([0-7]*\) .*/\1/p')" 600
  ck "  statusLine is exactly type and command" "" eq \
    "$(sl_json "$SL_CFG/settings.json" 'd == {"statusLine": {"type": "command", "command": sys.argv[1].rsplit("/", 1)[0] + "/gu-wtf/statusline.sh"}}' 2>/dev/null || true)" "True"
  ck "  the command points at the copy" "" eq \
    "$(sl_json "$SL_CFG/settings.json" 'd["statusLine"]["command"]')" "$SL_CFG/gu-wtf/statusline.sh"
  ck "  no backup (there was no file)" "" eq "$(sl_backups)" 0
  ck "  statusline.sh copied byte for byte" "" cmp -s "$SL_PLUG/scripts/statusline.sh" "$SL_CFG/gu-wtf/statusline.sh"
  ck "  hook-json.sh copied byte for byte" "" cmp -s "$SL_PLUG/scripts/hook-json.sh" "$SL_CFG/gu-wtf/hook-json.sh"
  ck "  the copies are executable" "" test -x "$SL_CFG/gu-wtf/statusline.sh" -a -x "$SL_CFG/gu-wtf/hook-json.sh"
  ck "  VERSION is the plugin version" "" eq "$(cat "$SL_CFG/gu-wtf/VERSION")" "9.9.9"
  ck "  no compose or previous file" "" test ! -e "$SL_CFG/gu-wtf/statusline-compose.sh" -a ! -e "$SL_CFG/gu-wtf/previous-statusline.json"
  ck "  --status now says ours, current" "$SL_OUT" sl_status_is ours current
  before=$(sl_snap "$SL_CFG")
  sl_run "$sh"
  ck "rerun is a no-op that says current ($sh)" "$SL_OUT" eq "$SL_RC:$(has "$SL_OUT" "current" && echo y)" "0:y"
  ck "  and changes no file, makes no backup" "" eq "$(sl_snap "$SL_CFG")" "$before"
done

# --- state none: settings.json with other keys --------------------------------
sl_new none-keys
sl_settings "$NOSL"
chmod 640 "$SL_CFG/settings.json"
sl_run bash
ck "install over other keys exits 0" "rc=$SL_RC $SL_ERR" eq "$SL_RC" 0
ck "  every other key, its order and value survive the round trip" "" eq \
  "$(sl_json "$SL_CFG/settings.json" 'json.dumps({k: v for k, v in d.items() if k != "statusLine"}, indent=2, ensure_ascii=False)')" \
  "$(printf '%s' "$NOSL" > "$SL/nosl.json"; sl_json "$SL/nosl.json" 'json.dumps(d, indent=2, ensure_ascii=False)')"
ck "  statusLine is added last" "" eq "$(sl_json "$SL_CFG/settings.json" 'list(d)')" "['zeta', 'alpha', 'num', 'statusLine']"
ck "  non-ASCII is written as UTF-8, not escaped" "" has "$(cat "$SL_CFG/settings.json")" "café ✓"
ck "  the file keeps its mode 640" "" eq "$(sl_snap "$SL_CFG" | sed -n 's/^settings.json \([0-7]*\) .*/\1/p')" 640
ck "  one backup was made" "" eq "$(sl_backups)" 1
bak=$(find "$SL_CFG" -maxdepth 1 -name 'settings.json.bak.*')
ck "  the backup is the old file byte for byte" "" eq "$(cat "$bak")" "$NOSL"
ck "  the backup keeps the mode 640" "" eq "$(sl_snap "$SL_CFG" | sed -n "s/^${bak##*/} \([0-7]*\) .*/\1/p")" 640
sl_bak_name() { [[ "${1##*/}" =~ ^settings\.json\.bak\.[0-9]{14}$ ]]; }
ck "  the backup name is settings.json.bak.<14 digits>" "${bak##*/}" sl_bak_name "$bak"
ck "  no temp file is left" "" eq "$(find "$SL_CFG" -name '*.tmp*' | wc -l | tr -d ' ')" 0

# --- backups never overwrite, even in the same second -------------------------
sl_new backups
sl_settings "$NOSL"
now=$(date +%Y%m%d%H%M%S)
for s in "$now" "$((now + 1))" "$((now + 2))"; do printf 'sentinel\n' > "$SL_CFG/settings.json.bak.$s"; done
sl_run bash
sl_run bash --uninstall
ck "two changes make two more backups (5 in all)" "$(ls "$SL_CFG")" eq "$(sl_backups)" 5
ck "  the existing backup names keep their contents" "" eq \
  "$(cat "$SL_CFG/settings.json.bak.$now" "$SL_CFG/settings.json.bak.$((now + 1))")" "$(printf 'sentinel\nsentinel')"
ck "  settings.json is back to no statusLine" "" eq "$(sl_json "$SL_CFG/settings.json" '"statusLine" in d')" False

# --- state ours, stale --------------------------------------------------------
sl_new stale
sl_settings "$NOSL"
sl_run bash
printf '# a newer plugin version\n' >> "$SL_PLUG/scripts/statusline.sh"
ck "ours stale: --status says ours, stale" "$SL_OUT" sl_status_is ours stale
settings_sum=$(cksum < "$SL_CFG/settings.json"); nb=$(sl_backups)
sl_run bash
ck "  install refreshes and exits 0" "rc=$SL_RC $SL_OUT" eq "$SL_RC:$(has "$SL_OUT" "wrote: $SL_CFG/gu-wtf/statusline.sh" && echo y)" "0:y"
ck "  the copy matches the new source" "" cmp -s "$SL_PLUG/scripts/statusline.sh" "$SL_CFG/gu-wtf/statusline.sh"
ck "  settings.json is untouched and no backup made" "" eq "$(cksum < "$SL_CFG/settings.json"):$(sl_backups)" "$settings_sum:$nb"
ck "  --status says current again" "$SL_OUT" sl_status_is ours current
printf '{"name":"gu-wtf","version":"9.9.10"}\n' > "$SL_PLUG/.claude-plugin/plugin.json"
ck "a new plugin version alone makes the files stale" "$SL_OUT" sl_status_is ours stale
sl_run bash
ck "  and install writes the new VERSION" "" eq "$(cat "$SL_CFG/gu-wtf/VERSION")" "9.9.10"
printf '{"name":"gu-wtf","version":"9.9.9"}\n' > "$SL_PLUG/.claude-plugin/plugin.json"
rm -f "$SL_CFG/gu-wtf/hook-json.sh"
ck "a missing copy counts as stale" "$SL_OUT" sl_status_is ours stale

# --- state other: refused -----------------------------------------------------
for sh in $BASHES; do
  sl_new "other-${sh##*/}"
  sl_settings "$ORIG"
  ck "other: --status says other, missing ($sh)" "$SL_OUT" sl_status_is other missing
  ck "  and shows the existing command" "$SL_OUT" has "$SL_OUT" 'command: printf "old-line\n"'
  before=$(sl_snap "$SL_CFG")
  sl_run "$sh"
  ck "install over another statusLine is refused, exit 3 ($sh)" "rc=$SL_RC" eq "$SL_RC" 3
  ck "  it shows the existing statusLine" "$SL_OUT" has "$SL_OUT" '"padding": 2'
  ck "  and the integrate commands" "$SL_OUT" eq "$(has "$SL_OUT" --compose && has "$SL_OUT" --replace && has "$SL_OUT" /gu-claude-statusline && echo y)" y
  ck "  it prints no other key of settings.json" "$SL_OUT" eq "$(has "$SL_OUT" zeta && echo leaked)" ""
  ck "  nothing is written, not even the folder" "" eq "$(sl_snap "$SL_CFG")" "$before"
done

# --- invalid settings.json ----------------------------------------------------
sl_bad() { # NAME CONTENT REASON_FRAGMENT
  local sh mode
  for sh in $BASHES; do
    for mode in --status "" --compose --replace --uninstall --preview; do
      # Every mode under bash; install and --status under the other shells too.
      [ "$sh" = bash ] || [ -z "$mode" ] || [ "$mode" = --status ] || continue
      sl_new "bad-$1"
      printf '%s' "$2" > "$SL_CFG/settings.json"
      before=$(sl_snap "$SL_CFG")
      # shellcheck disable=SC2086
      sl_run "$sh" $mode
      ck "$1 settings.json refused by '${mode:-install}', exit 1 ($sh)" "rc=$SL_RC $SL_ERR" eq "$SL_RC" 1
      ck "  says statusline-install: $SL_CFG/settings.json$3" "$SL_ERR" has "$SL_ERR" "statusline-install: $SL_CFG/settings.json$3"
      ck "  and leaves everything as it was" "" eq "$(sl_snap "$SL_CFG")" "$before"
    done
  done
}
sl_bad invalid "$(printf '{\n  "a": 1,\n  ,\n}\n')" ":3: invalid JSON"
sl_bad array '[{"statusLine": 1}]' ":1: not a JSON object"
sl_bad nan '{"a": NaN}' ": not valid JSON: NaN"
sl_bad duplicate '{"a": 1, "a": 2}' ': duplicate key "a"'
sl_bad empty '' ":1: invalid JSON"

# --- --compose ----------------------------------------------------------------
sl_new compose
sl_settings "$ORIG"
sl_run bash --compose
ck "--compose over another statusLine exits 0" "rc=$SL_RC $SL_ERR" eq "$SL_RC" 0
printf '%s' "$ORIG_SL" > "$SL/orig-sl.json"
ck "  previous-statusline.json holds the old object" "" eq \
  "$(sl_json "$SL_CFG/gu-wtf/previous-statusline.json" 'd == json.load(open(sys.argv[1].replace("cfg-compose/gu-wtf/previous-statusline.json", "orig-sl.json")))')" True
ck "  the command is the compose wrapper" "" eq "$(sl_json "$SL_CFG/settings.json" 'd["statusLine"]["command"]')" "$SL_CFG/gu-wtf/statusline-compose.sh"
ck "  padding from the old object is kept" "" eq "$(sl_json "$SL_CFG/settings.json" 'd["statusLine"].get("padding")')" 2
ck "  the other keys and their order are kept" "" eq "$(sl_json "$SL_CFG/settings.json" 'list(d)')" "['zeta', 'statusLine', 'alpha', 'num']"
ck "  --status says ours, current" "$SL_OUT" sl_status_is ours current
for sh in $BASHES; do
  out=$(printf '{"a":1}' | "$sh" "$SL_CFG/gu-wtf/statusline-compose.sh"); rc=$?
  ck "  the wrapper prints the old line, then ours ($sh)" "rc=$rc '$out'" eq "$rc:$out" "0:old-line | [ours:7]"
done
before=$(sl_snap "$SL_CFG")
sl_run bash --compose
ck "  rerun of --compose is a no-op" "$SL_OUT" eq "$SL_RC:$(sl_snap "$SL_CFG")" "0:$before"
sl_run bash
ck "  a plain install on a composed line is a no-op too" "$SL_OUT" eq "$SL_RC:$(sl_snap "$SL_CFG")" "0:$before"
rm -f "$SL_CFG/gu-wtf/statusline-compose.sh"
ck "  a missing wrapper makes the files stale" "$SL_OUT" sl_status_is ours stale
sl_run bash
ck "  and install rewrites it" "" test -x "$SL_CFG/gu-wtf/statusline-compose.sh"
ck "  --status says current again" "$SL_OUT" sl_status_is ours current
nb=$(sl_backups)
sl_run bash --uninstall
ck "--uninstall of compose exits 0" "rc=$SL_RC $SL_ERR" eq "$SL_RC" 0
ck "  restores the old statusLine object" "" eq \
  "$(sl_json "$SL_CFG/settings.json" 'd["statusLine"] == json.load(open(sys.argv[1].replace("cfg-compose/settings.json", "orig-sl.json")))')" True
ck "  in its old place among the keys" "" eq "$(sl_json "$SL_CFG/settings.json" 'list(d)')" "['zeta', 'statusLine', 'alpha', 'num']"
printf '%s' "$ORIG" > "$SL/orig.json"
ck "  settings.json equals the original as JSON" "" eq \
  "$(sl_json "$SL_CFG/settings.json" 'json.dumps(d)')" "$(sl_json "$SL/orig.json" 'json.dumps(d)')"
ck "  removes the folder" "" test ! -e "$SL_CFG/gu-wtf"
ck "  keeps the backups and adds one" "" eq "$(sl_backups)" "$((nb + 1))"
ck "  --status says other, missing" "$SL_OUT" sl_status_is other missing

# The wrapper with awkward previous commands. COMMAND EXPECTED_OUTPUT
compose_case() {
  local sh out rc t0 t1 cmd_json
  sl_new compose-case
  cmd_json=$(HJ_T="$1" "$SL_PY" -I -c 'import json, os; print(json.dumps(os.environ["HJ_T"]))')
  sl_settings "{\"statusLine\": {\"type\": \"command\", \"command\": $cmd_json}}"
  sl_run bash --compose
  for sh in $BASHES; do
    t0=$(date +%s)
    out=$(printf '{"model":{"display_name":"Opus"}}' | "$sh" "$SL_CFG/gu-wtf/statusline-compose.sh" 2>&1); rc=$?
    t1=$(date +%s)
    ck "  wrapper over $(printf '%q' "$1") prints '$2' ($sh)" "rc=$rc '$out'" eq "$rc:$out" "0:$2"
    ck "    within 4 seconds" "$((t1 - t0)) s" eval "[ $((t1 - t0)) -le 4 ]"
  done
}
echo "statusline-install: the compose wrapper"
compose_case 'echo boom >&2; exit 3' '[ours:33]'
compose_case 'true' '[ours:33]'
compose_case 'printf "   \n"' '[ours:33]'
compose_case 'printf "one\ntwo\nthree\n"' 'one | [ours:33]'
compose_case 'wc -c | tr -d " "' '33 | [ours:33]'
compose_case 'printf "%600s" x | tr " " y' "$(printf '%500s' '' | tr ' ' y) | [ours:33]"
compose_case "printf 'it'\''s \$HOME-free\n'" "it's \$HOME-free | [ours:33]"
compose_case 'sleep 6.173; echo late' '[ours:33]'
compose_case 'echo early; sleep 6.173 & echo two' 'early | [ours:33]'
sleep 1
left=$(pgrep -f '^sleep 6\.173$' | wc -l | tr -d ' ')
ck "  a slow previous command leaves no process behind" "$left left" eq "$left" 0

# --- --replace and its --uninstall ---------------------------------------------
sl_new replace
sl_settings "$ORIG"
sl_run bash --replace
ck "--replace exits 0" "rc=$SL_RC $SL_ERR" eq "$SL_RC" 0
ck "  statusLine is ours, plain, without the old padding" "" eq \
  "$(sl_json "$SL_CFG/settings.json" 'd["statusLine"]')" "{'type': 'command', 'command': '$SL_CFG/gu-wtf/statusline.sh'}"
ck "  the old object is saved" "" eq \
  "$(sl_json "$SL_CFG/gu-wtf/previous-statusline.json" 'json.dumps(d)')" "$(sl_json "$SL/orig-sl.json" 'json.dumps(d)')"
ck "  no compose wrapper" "" test ! -e "$SL_CFG/gu-wtf/statusline-compose.sh"
ck "  --status says ours, current" "$SL_OUT" sl_status_is ours current
sl_run bash --uninstall
ck "--uninstall of replace restores the old object" "" eq \
  "$(sl_json "$SL_CFG/settings.json" 'json.dumps(d)')" "$(sl_json "$SL/orig.json" 'json.dumps(d)')"
ck "  and removes the folder" "" test ! -e "$SL_CFG/gu-wtf"

# compose, then replace, then uninstall: still the original.
sl_new compose-replace
sl_settings "$ORIG"
sl_run bash --compose
sl_run bash --replace
ck "--replace on a composed line switches to plain" "$SL_OUT" eq \
  "$(sl_json "$SL_CFG/settings.json" 'd["statusLine"]["command"]'):$([ -e "$SL_CFG/gu-wtf/statusline-compose.sh" ] && echo wrapper)" "$SL_CFG/gu-wtf/statusline.sh:"
sl_run bash --uninstall
ck "  and --uninstall still restores the original" "" eq \
  "$(sl_json "$SL_CFG/settings.json" 'json.dumps(d)')" "$(sl_json "$SL/orig.json" 'json.dumps(d)')"

# A statusLine that is not an object with a command: compose refuses, replace works.
sl_new odd
sl_settings '{"statusLine": "not an object"}'
before=$(sl_snap "$SL_CFG")
sl_run bash --compose
ck "--compose on a statusLine without a command exits 1" "rc=$SL_RC $SL_ERR" eq "$SL_RC:$(has "$SL_ERR" "--replace" && echo y)" "1:y"
ck "  and writes nothing" "" eq "$(sl_snap "$SL_CFG")" "$before"
sl_run bash --replace
sl_run bash --uninstall
ck "  --replace then --uninstall restores it" "" eq "$(sl_json "$SL_CFG/settings.json" 'd["statusLine"]')" "not an object"

# A different saved statusLine is never overwritten.
sl_new saved-differs
sl_settings "$ORIG"
mkdir -p "$SL_CFG/gu-wtf"; printf '{"type":"command","command":"other"}\n' > "$SL_CFG/gu-wtf/previous-statusline.json"
before=$(sl_snap "$SL_CFG")
sl_run bash --replace
ck "--replace refuses to overwrite a different saved statusLine, exit 1" "rc=$SL_RC $SL_ERR" eq "$SL_RC:$(has "$SL_ERR" "different saved statusLine" && echo y)" "1:y"
ck "  and settings.json and the saved file are untouched" "" eq \
  "$(sl_snap "$SL_CFG" | grep -E '^(settings.json|gu-wtf/previous-statusline.json) ')" "$(printf '%s\n' "$before" | grep -E '^(settings.json|gu-wtf/previous-statusline.json) ')"

# --- --uninstall of a plain install, and of nothing ----------------------------
sl_new uninstall-plain
sl_settings "$NOSL"
sl_run bash
sl_run bash --uninstall
ck "--uninstall of a plain install removes the key" "" eq "$(sl_json "$SL_CFG/settings.json" 'list(d)')" "['zeta', 'alpha', 'num']"
ck "  removes the folder and keeps both backups" "" eq "$([ -e "$SL_CFG/gu-wtf" ] && echo folder):$(sl_backups)" ":2"
before=$(sl_snap "$SL_CFG")
sl_run bash --uninstall
ck "  a second --uninstall (state none) is a no-op, exit 0" "$SL_OUT" eq "$SL_RC:$(sl_snap "$SL_CFG")" "0:$before"
sl_new uninstall-other
sl_settings "$ORIG"
before=$(sl_snap "$SL_CFG")
sl_run bash --uninstall
ck "--uninstall on another line changes nothing, exit 0" "$SL_OUT" eq "$SL_RC:$(sl_snap "$SL_CFG")" "0:$before"
ck "  and says so" "$SL_OUT" has "$SL_OUT" "not the gu line"

# A stop between the settings change and the folder removal: rerun cleans up.
sl_new uninstall-resume
sl_settings "$ORIG"
sl_run bash --replace
cp -R "$SL_CFG/gu-wtf" "$SL/kept-folder"
sl_run bash --uninstall
cp -R "$SL/kept-folder" "$SL_CFG/gu-wtf"; rm -rf "$SL/kept-folder"
sl_run bash --uninstall
ck "a rerun of a stopped --uninstall removes the left folder" "$SL_OUT" eq "$SL_RC:$([ -e "$SL_CFG/gu-wtf" ] && echo left)" "0:"
ck "  and settings.json keeps the restored line" "" eq \
  "$(sl_json "$SL_CFG/settings.json" 'json.dumps(d)')" "$(sl_json "$SL/orig.json" 'json.dumps(d)')"

# A stop between the file copy and the settings change: rerun finishes.
sl_new install-resume
sl_settings "$NOSL"
mkdir -p "$SL_CFG/gu-wtf"; cp "$SL_PLUG/scripts/statusline.sh" "$SL_CFG/gu-wtf/"
ck "files without the setting: --status says none, stale" "$SL_OUT" sl_status_is none stale
sl_run bash
ck "  install finishes the job" "$SL_OUT" sl_status_is ours current

# --- -n and --preview write nothing, in every mode and state ------------------
sl_dry() { # STATE_NAME SETUP_ARGS_FOR_A_REAL_RUN... -- the settings content comes from $DRY_SETTINGS
  local name="$1" flag mode sh; shift
  for sh in $BASHES; do
    for flag in -n --dry-run --preview; do
      # -n runs under every bash; the long spelling and --preview under one.
      [ "$flag" = "-n" ] || [ "$sh" = bash ] || continue
      for mode in "" --compose --replace --uninstall; do
        sl_new "dry-$name"
        [ -n "$DRY_SETTINGS" ] && sl_settings "$DRY_SETTINGS"
        if [ "${1-}" = install ]; then sl_run bash; elif [ "$#" -gt 0 ]; then sl_run bash "$@"; fi
        before=$(sl_snap "$SL_CFG")
        # shellcheck disable=SC2086
        sl_run "$sh" $flag $mode
        ck "$flag ${mode:-install} on $name writes nothing ($sh, rc=$SL_RC)" "$SL_ERR" eq "$(sl_snap "$SL_CFG")" "$before"
        if [ "$flag" = "--preview" ]; then
          ck "  --preview exits 0" "rc=$SL_RC $SL_ERR" eq "$SL_RC" 0
        fi
      done
    done
  done
}
DRY_SETTINGS=""; sl_dry none-absent
DRY_SETTINGS="$NOSL"; sl_dry none-keys
DRY_SETTINGS="$ORIG"; sl_dry other
DRY_SETTINGS="$NOSL"; sl_dry ours-plain install
DRY_SETTINGS="$ORIG"; sl_dry ours-compose --compose
sl_new dry-out
sl_settings "$ORIG"
sl_run bash -n --compose
ck "-n --compose prints the settings diff" "$SL_OUT" eq "$(has "$SL_OUT" "-    \"command\": \"printf" && has "$SL_OUT" "+    \"command\": \"$SL_CFG/gu-wtf/statusline-compose.sh\"" && echo y)" y
ck "  and every file it would write" "$SL_OUT" eq "$(has "$SL_OUT" "would write: $SL_CFG/gu-wtf/statusline.sh" && has "$SL_OUT" "would write: $SL_CFG/gu-wtf/previous-statusline.json" && has "$SL_OUT" "would write: $SL_CFG/gu-wtf/statusline-compose.sh" && has "$SL_OUT" "would back up: $SL_CFG/settings.json" && echo y)" y
sl_run bash -n
ck "-n on another line exits 3 like the real run" "rc=$SL_RC" eq "$SL_RC" 3
sl_run bash --preview
ck "--preview on another line describes the refusal, exit 0" "$SL_OUT" eq "$SL_RC:$(has "$SL_OUT" "--compose" && echo y)" "0:y"

# --- symlink invocation -------------------------------------------------------
ln -s "$SLI" "$SL/bin/statusline-install"
ln -s "$SL/bin/statusline-install" "$SL/bin/second-link"
sl_new symlink
SL_OUT=$(HOME="$SL_LOCKED" CLAUDE_CONFIG_DIR="$SL_CFG" "$SL/bin/second-link" 2>&1); SL_RC=$?
ck "run through two symlinks, install works" "rc=$SL_RC $SL_OUT" eq "$SL_RC" 0
ck "  and copies the files next to the real script" "" cmp -s "$SL_PLUG/scripts/statusline.sh" "$SL_CFG/gu-wtf/statusline.sh"
ck "  --status says ours, current" "$SL_OUT" sl_status_is ours current

# settings.json that is a symlink: the target is rewritten and the link stays.
sl_new settings-link
mkdir -p "$SL/dotfiles"; printf '%s\n' "$NOSL" > "$SL/dotfiles/settings.json"
ln -s "$SL/dotfiles/settings.json" "$SL_CFG/settings.json"
sl_run bash
ck "a symlinked settings.json stays a link" "" test -L "$SL_CFG/settings.json"
ck "  and its target gets the statusLine" "" eq "$(sl_json "$SL/dotfiles/settings.json" '"statusLine" in d')" True

# A config folder with a space and a quote: the command is shell-quoted.
SL_CFG="$SL/cfg with 'quote"; rm -rf "$SL_CFG"; mkdir -p "$SL_CFG"
sl_run bash
ck "a config folder with a space and a quote installs" "rc=$SL_RC $SL_ERR" eq "$SL_RC" 0
q=$(sl_json "$SL_CFG/settings.json" 'd["statusLine"]["command"]')
out=$(printf '{"a":1}' | sh -c "$q" 2>&1)
ck "  the command runs in a shell as written" "'$q' -> '$out'" eq "$out" "[ours:7]"
ck "  --status still says ours" "$SL_OUT" sl_status_is ours current

# --- config folder and python3 ------------------------------------------------
sl_new defaults
mkdir -p "$SL/userdir/.claude"
SL_OUT=$(env -u CLAUDE_CONFIG_DIR HOME="$SL/userdir" bash "$SLI" --status 2>&1); SL_RC=$?
ck "without CLAUDE_CONFIG_DIR the folder is \$HOME/.claude" "$SL_OUT" eq "$SL_RC:$(has "$SL_OUT" "settings: $SL/userdir/.claude/settings.json" && echo y)" "0:y"
SL_OUT=$(env CLAUDE_CONFIG_DIR= HOME="$SL/userdir" bash "$SLI" --status 2>&1); SL_RC=$?
ck "an empty CLAUDE_CONFIG_DIR also means \$HOME/.claude" "$SL_OUT" has "$SL_OUT" "settings: $SL/userdir/.claude/settings.json"
SL_OUT=$(env -u CLAUDE_CONFIG_DIR HOME="$SL_LOCKED" bash "$SLI" --status 2>&1); SL_RC=$?
ck "an unreadable \$HOME/.claude fails with exit 1, not silently" "rc=$SL_RC $SL_OUT" eq "$SL_RC:$(has "$SL_OUT" "statusline-install:" && echo y)" "1:y"
SL_OUT=$(cd "$SL" && HOME="$SL_LOCKED" CLAUDE_CONFIG_DIR=relative bash "$SLI" 2>&1); SL_RC=$?
ck "a relative CLAUDE_CONFIG_DIR is refused, exit 1" "rc=$SL_RC $SL_OUT" eq "$SL_RC:$([ -e "$SL/relative" ] && echo made)" "1:"
sl_new nopython
sl_settings "$NOSL"
before=$(sl_snap "$SL_CFG")
for mode in "" --status --compose --uninstall -n; do
  # shellcheck disable=SC2086
  SL_OUT=$(GU_WTF_PYTHON_CANDIDATES="" HOME="$SL_LOCKED" CLAUDE_CONFIG_DIR="$SL_CFG" bash "$SLI" $mode 2>&1); SL_RC=$?
  ck "no usable python3: '${mode:-install}' exits 1 with a clear message" "rc=$SL_RC $SL_OUT" eq "$SL_RC:$(has "$SL_OUT" "no usable python3" && echo y)" "1:y"
  ck "  and writes nothing" "" eq "$(sl_snap "$SL_CFG")" "$before"
done
sl_new nosource
mv "$SL_PLUG/scripts/statusline.sh" "$SL/moved"
sl_run bash
ck "a missing source statusline.sh exits 1 and writes nothing" "rc=$SL_RC $SL_ERR" eq "$SL_RC:$(ls -A "$SL_CFG")" "1:"
mv "$SL/moved" "$SL_PLUG/scripts/statusline.sh"
ck "the locked user folder was never written" "" eq "$(chmod 700 "$SL_LOCKED"; ls -A "$SL_LOCKED"; chmod 000 "$SL_LOCKED")" ""
chmod 700 "$SL_LOCKED"

echo "statusline skill"
SLK="$PLUGIN/skills/gu-claude-statusline"
SLF="$SLK/SKILL.md"
SLI="$PLUGIN/scripts/statusline-install.sh"
ck "statusline: SKILL.md exists" "$SLF" test -f "$SLF"
sl_get() { awk -v k="$1" 'NR==1{next} $0=="---"{exit} index($0,k": ")==1{print substr($0,length(k)+3);exit}' "$SLF"; }
ck "statusline: frontmatter name equals the directory" "'$(sl_get name)'" eq "$(sl_get name)" "gu-claude-statusline"
sl_desc=$(sl_get description)
ck "statusline: description is not empty" "" test -n "$sl_desc"
sl_wtu=$(sl_get when_to_use)
sl_total=$(( ${#sl_desc} + ${#sl_wtu} ))
ck "statusline: description under 1536 characters" "$sl_total" test "$sl_total" -lt 1536
ck "statusline: description names /gu-claude-statusline" "" has "$sl_desc" "/gu-claude-statusline"
ck "statusline: user-driven (disable-model-invocation: true)" "" eq "$(sl_get disable-model-invocation)" "true"
ck "statusline: has an argument-hint" "" test -n "$(sl_get argument-hint)"
for w in Compose Replace Keep "state none" "state ours" "state other"; do
  ck "statusline: names '$w'" "" grep -qiF "$w" "$SLF"
done
sl_scripts=$(grep -oE '\$\{CLAUDE_PLUGIN_ROOT\}/scripts/[A-Za-z0-9._-]+' "$SLF" | sed 's#.*/scripts/##' | sort -u)
ck "statusline: names at least one script" "" test -n "$sl_scripts"
for n in $sl_scripts; do
  ck "statusline: scripts/$n exists" "" test -f "$PLUGIN/scripts/$n"
done
ck "statusline: calls only statusline-install.sh" "$sl_scripts" eq "$sl_scripts" "statusline-install.sh"
sl_all=$(grep -c '\${CLAUDE_PLUGIN_ROOT}/scripts/' "$SLF")
sl_q=$(grep -oE '"\$\{CLAUDE_PLUGIN_ROOT\}/scripts/[A-Za-z0-9._-]+"' "$SLF" | wc -l | tr -d ' ')
ck "statusline: script paths double-quoted" "$sl_q of $sl_all lines" test "$sl_q" -ge "$sl_all"
sl_usage=$(bash "$SLI" --help 2>&1)
for fl in --status --preview --compose --replace --uninstall; do
  ck "statusline: names $fl" "" grep -qF -- "$fl" "$SLF"
  ck "statusline: installer usage text has $fl" "" has "$sl_usage" "$fl"
done
sl_flags=$(grep -oE '(^|[^A-Za-z-])--[a-z][a-z-]+' "$SLF" | sed 's/^[^-]*//' | sort -u | grep -vxE -- '--(status|preview|compose|replace|uninstall)' || true)
ck "statusline: names no installer flag outside the five" "$sl_flags" test -z "$sl_flags"
ck "statusline: no sed or hand edit of settings.json" "" grep -qF 'Never edit `settings.json` by hand or with `sed`' "$SLF"
ck "statusline: no legacy start phrase" "" test -z "$(grep -il 'move out' "$SLF" || true)"
ck "statusline: no elevated permission mode" "" test -z "$(grep -nE 'acceptEdits|bypassPermissions|(^|[^A-Za-z-])auto([^A-Za-z-]|$)' "$SLF" || true)"
ck "statusline: no mode guard paragraph (starts no session)" "" test -z "$(grep -n 'MODE GUARD' "$SLF" || true)"
ck "statusline: no personal path or email" "" test -z "$(grep -nE '/Users/|/home/[A-Za-z]|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z]{2,}' "$SLF" || true)"
for w in "next status line update" "trusted" disableAllHooks allowManagedHooksOnly "settings.json.bak"; do
  ck "statusline: tells the user about '$w'" "" grep -qiF "$w" "$SLF"
done
ck "statusline: tells the user how to undo" "" grep -qF -- '--uninstall' "$SLF"

echo "docs: status line"
SPREADME="$PLUGIN/README.md"
SGUIDE="$REPO/docs/wtf.md"
SRREADME="$REPO/README.md"
SDOCS3="$SPREADME $SGUIDE $SRREADME"

# --- the plugin README -------------------------------------------------------
ck "the plugin README has a Status line section" "" grep -q '^## Status line$' "$SPREADME"
miss=""
for w in 'statusline.sh' 'statusline-install.sh' '/gu-claude-statusline' 'setup.sh --statusline' 'setup.sh --uninstall --statusline' \
         'statusline_bar_width' 'previous-statusline.json' 'statusline-compose.sh' 'settings.json.bak.<timestamp>' \
         'CLAUDE_CONFIG_DIR' 'disableAllHooks' 'allowManagedHooksOnly' '300 ms' 'workspace trust' '5h limit'; do
  grep -qF -- "$w" "$SPREADME" || miss="$miss [$w]"
done
ck "the plugin README names the status line scripts, flag, files and facts" "missing:$miss" test -z "$miss"
ck "the plugin README shows the example line" "" grep -qF '[Opus] $1.23 | ctx ▓▓▓▓░░░░░░ 42% | 6m 25s | 5h limit 18%' "$SPREADME"
ck "the plugin README says Pro, Max and Ultra" "" sh -c 'grep -qF "Pro, Max and Ultra" "$1"' _ "$SPREADME"
ck "the plugin README says the cost is an estimate" "" grep -qi 'estimate' "$SPREADME"
ck "the plugin README says the status line is one python3 start per update" "" grep -qF 'one `python3` start per update' "$SPREADME"
ck "the plugin README says compose keeps the first line" "" grep -qi 'first line' "$SPREADME"
ck "the plugin README says uninstall restores the saved line" "" grep -qi 'puts the saved `statusLine` back' "$SPREADME"
ck "the plugin README has a skills row for gu-claude-statusline" "" grep -q '^| `gu-claude-statusline` |' "$SPREADME"
# The layout block describes skills/ on its last entry, which may wrap: read from there to the fence.
sl_layout=$(awk '/skills\/ +one SKILL.md/{f=1} f && /^```/{exit} f' "$SPREADME")
miss=""
for s in $SKILLS; do has "$sl_layout" "$s" || miss="$miss $s"; done
ck "the plugin README lists the six session skills in the layout" "missing:$miss" test -z "$miss"

# The status line flowchart: a second mermaid block that carries every node id of plan 3.15.
blocks=$(grep -c '^```mermaid$' "$SPREADME")
ck "the plugin README has two mermaid blocks" "$blocks" eq "$blocks" 2
sl_block=$(awk '/^```mermaid$/{n++; inb=1; next} /^```$/{inb=0} inb && n==2' "$SPREADME")
ck "the second mermaid block is the status line flowchart" "" sh -c 'printf "%s\n" "$1" | grep "^flowchart TD$" >/dev/null' _ "$sl_block"
miss=""
for id in A B C D E F G H I J K L; do
  printf '%s\n' "$sl_block" | grep -E "(^|[ >])${id}[\[{]|--> ${id}\$|--> ${id} " >/dev/null || miss="$miss $id"
done
ck "the status line flowchart has nodes A to L" "missing:$miss" test -z "$miss"
miss=""
for lbl in 'statusline-install.sh --status' 'install: copy files, set statusLine' 'current: say so, change nothing' \
           'stale: refresh the copied files' 'refuse: show it, point at /gu-claude-statusline' \
           'AskUserQuestion: compose, replace or keep' 'install with --compose' 'install with --replace' 'change nothing'; do
  printf '%s\n' "$sl_block" | grep -F -- "$lbl" >/dev/null || miss="$miss [$lbl]"
done
ck "the status line flowchart carries the plan's labels" "missing:$miss" test -z "$miss"
# Mermaid cannot be parsed here (no mmdc): every node label and edge label must be quoted, and no label is empty.
unq=$(printf '%s\n' "$sl_block" | sed -n '2,$p' | sed -e 's/"[^"]*"//g' | grep -E '\[[^]]|\{[^}]|\|[^|]+\|' || true)
ck "every label in the status line flowchart is quoted" "$unq" test -z "$unq"
ck "the status line flowchart has eleven edges" "" eq "$(printf '%s\n' "$sl_block" | grep -c -- '-->')" 11

# --- the guide ---------------------------------------------------------------
ck "the guide has a status line chapter" "" grep -q '^## The status line$' "$SGUIDE"
miss=""
for w in 'statusline-install.sh' '/gu-claude-statusline' 'setup.sh --statusline' 'CLAUDE_CONFIG_DIR' 'disableAllHooks' \
         'allowManagedHooksOnly' '300 ms' 'previous-statusline.json' 'first line'; do
  grep -qF -- "$w" "$SGUIDE" || miss="$miss [$w]"
done
ck "the guide's status line chapter names the script, entry points and facts" "missing:$miss" test -z "$miss"
ck "the guide has a mermaid block for the status line" "" sh -c '[ "$(grep -c "^\`\`\`mermaid$" "$1")" -ge 3 ]' _ "$SGUIDE"
for q in 'Why not `jq`' 'Why does `claude plugin install` not turn the status line on?' \
         'Why is there a copy of the scripts under the config folder?' 'What does compose do to a status line that prints several lines?'; do
  ck "the guide's FAQ has: $q" "" grep -qF -- "**$q" "$SGUIDE"
done
ck "the guide says compose keeps only the first line" "" grep -qF 'loses every line after the' "$SGUIDE"
ck "the guide says the docs list no way for a plugin to set statusLine" "" grep -qF 'lists no way for a' "$SGUIDE"
ck "the guide counts ten settings keys" "" grep -qF 'lists the ten keys' "$SGUIDE"

# --- the root README ---------------------------------------------------------
ck "the root README names /gu-claude-statusline" "" grep -qF '/gu-claude-statusline' "$SRREADME"
ck "the root README skills table has a gu-claude-statusline row" "" grep -q '^| `gu-claude-statusline` |' "$SRREADME"
ck "the root README mentions setup.sh --statusline" "" sh -c 'grep -qF -e "--statusline" "$1"' _ "$SRREADME"

# --- links, hygiene ----------------------------------------------------------
sl_bad_links() { # FILE: print each relative link (anchors dropped) that does not resolve
  local f="$1" dir link target
  dir=$(dirname "$f")
  grep -oE '\]\([^)]+\)' "$f" | sed -e 's/^](//' -e 's/)$//' | while IFS= read -r link; do
    case $link in http://*|https://*|mailto:*|\#*) continue ;; esac
    target=${link%%#*}
    [ -n "$target" ] || continue
    [ -e "$dir/$target" ] || printf '%s\n' "$link"
  done
}
for f in $SDOCS3; do
  b=$(sl_bad_links "$f" | tr '\n' ' ')
  ck "every relative link in ${f#"$REPO"/} resolves (status line)" "$b" test -z "$b"
done
# In-page anchors that the status line text adds must match a heading.
miss=""
for a in status-line uninstall-and-rollback; do
  h=$(printf '%s' "$a" | tr '-' ' ')
  grep -qiE "^#{2,3} $h\$" "$SPREADME" || miss="$miss $a"
done
ck "the plugin README's new in-page anchors match a heading" "missing:$miss" test -z "$miss"
ck "the guide's anchor #the-status-line matches a heading" "" grep -q '^## The status line$' "$SGUIDE"

for f in $SDOCS3; do
  n=$(grep -c '^```' "$f")
  ck "code fences pair up in ${f#"$REPO"/} (status line)" "$n fences" test $((n % 2)) -eq 0
done
banned=$(printf 'move%sout' ' ')
ck "no document holds the banned phrase (status line)" "" sh -c '! grep -qF "$1" "$2" "$3" "$4"' _ "$banned" $SDOCS3
ck "no document holds a personal path (status line)" "" sh -c '! grep -qE "/Users/[A-Za-z]|/home/[a-z]" "$@"' _ $SDOCS3
ck "no document holds an email address (status line)" "" sh -c '! grep -qE "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}" "$@"' _ $SDOCS3
# The old-spelling guard of tests/test-gu-docs.sh, applied to the three files.
sl_old=$(for f in $SDOCS3; do sed 's#/gu:gu-#/#g' "$f" | grep -nE '(^|[^A-Za-z0-9_/:.>)}~-])/gu:[a-z<{*]'; done | head -3 | tr '\n' ' ')
ck "no document uses the old /gu:<name> spelling" "$sl_old" test -z "$sl_old"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" = 0 ]
