#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-gu-wtf.sh
# DESCRIPTION: The gu-wtf plugin (plugins/gu-wtf): the naming rule, the hooks,
#   the state script, the manifests, the skills and spawn. One section per part,
#   each added with the part it covers. No network: every repository it makes is
#   a throwaway under one temp directory.
# USAGE:       tests/test-gu-wtf.sh
# EXIT:        0 every check passed, 1 at least one failed
# STATE:       creates one temp directory and removes it on exit
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN="$REPO/plugins/gu-wtf"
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
ck "plugin.json is named gu-wtf" "$(json_value "$PJ" name)" eq "$(json_value "$PJ" name)" "gu-wtf"
for field in version description license; do
  ck "plugin.json has a $field" "" test -n "$(json_value "$PJ" "$field")"
done
ck "the marketplace lists gu-wtf from ./plugins/gu-wtf" "" has "$(tr -d '\n ' < "$MJ")" '"name":"gu-wtf","source":"./plugins/gu-wtf"'
ck "the marketplace still lists gu" "" has "$(tr -d '\n ' < "$MJ")" '"name":"gu","source":"./plugins/gu"'
gu_version=$(tr -d '[:space:]' < "$REPO/plugins/gu/VERSION")
ck "gu-wtf is in lock-step with gu (plugin.json version equals plugins/gu/VERSION)" "gu-wtf $(json_value "$PJ" version), gu $gu_version" eq "$(json_value "$PJ" version)" "$gu_version"
if command -v claude >/dev/null 2>&1; then
  # --strict would also fail on the one warning bin/ always raises (claude.ai refuses a
  # plugin with files in bin/; Claude Code loads it, and the gu plugin has the same bin/).
  # So: validate without --strict, and allow exactly that one warning and no other.
  out=$(cd "$REPO" && claude plugin validate plugins/gu-wtf 2>&1); rc=$?
  ck "claude plugin validate passes for plugins/gu-wtf" "$(printf '%s' "$out" | tail -3)" eq "$rc" 0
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
  ck "$l resolves inside plugins/gu-wtf" "$real" has "$real" "/plugins/gu-wtf/"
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
cf="$T/conf"; mkdir -p "$cf/home" "$cf/data"
# cenv: a clean environment, so the user's own settings never leak into a check.
cenv() { env -u GU_WTF_CONFIG -u CLAUDE_PLUGIN_DATA -u WORK "$@"; }
conf_out() { # ENV... -- ARGS...: stdout of wtf-conf.sh; sets conf_rc
  local envs=()
  while [ "$1" != "--" ]; do envs+=("$1"); shift; done
  shift
  conf_rc=0
  conf_o=$(cenv HOME="$cf/home" ${envs[@]+"${envs[@]}"} bash "$CONF" "$@" 2>"$cf/stderr") || conf_rc=$?
  conf_e=$(cat "$cf/stderr")
}

# Shipped defaults, under each shell.
for sh in $BASHES; do
  for kv in work_root=$cf/home/work worktrees_dir=.claude/worktrees default_remote=origin \
            fetch_timeout_seconds=10 'app_branch_suffix_regex=[0-9a-f]{6}' max_fan_out=4; do
    k=${kv%%=*}; want=${kv#*=}
    out=$(cenv HOME="$cf/home" "$sh" "$CONF" get "$k" 2>&1); rc=$?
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
ck "the shipped config has exactly the seven keys" "" eq "$(grep -c '^[a-z_]*:' "$shipped_cfg")" 7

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
ck "a leading ~/ becomes \$HOME/" "'$conf_o'" eq "$conf_o" "$cf/home/projects"
printf 'work_root: "~/quoted"\n' > "$cf/tilde2.yaml"
conf_out GU_WTF_CONFIG="$cf/tilde2.yaml" -- get work_root
ck "a quoted leading ~/ is expanded too" "'$conf_o'" eq "$conf_o" "$cf/home/quoted"
printf 'work_root: ~\n' > "$cf/tilde3.yaml"
conf_out GU_WTF_CONFIG="$cf/tilde3.yaml" -- get work_root
ck "a lone ~ becomes \$HOME" "'$conf_o'" eq "$conf_o" "$cf/home"
printf 'work_root: a~/b\n' > "$cf/tilde4.yaml"
conf_out GU_WTF_CONFIG="$cf/tilde4.yaml" -- get work_root
ck "a ~ that is not leading is left alone" "'$conf_o'" eq "$conf_o" "a~/b"
conf_out WORK="$cf/elsewhere" -- work-root
ck "work-root prints \$WORK when it is set" "'$conf_o'" eq "$conf_o" "$cf/elsewhere"
conf_out WORK= -- work-root
ck "an empty WORK falls back to the config" "'$conf_o'" eq "$conf_o" "$cf/home/work"
conf_out -- work-root
ck "work-root without WORK prints work_root with ~ expanded" "'$conf_o'" eq "$conf_o" "$cf/home/work"
conf_out GU_WTF_CONFIG="$cf/tilde.yaml" -- work-root
ck "work-root follows the override file" "'$conf_o'" eq "$conf_o" "$cf/home/projects"
out=$(cenv HOME= bash "$CONF" get work_root 2>&1); rc=$?
ck "~ with HOME unset fails with a wtf: line (exit 1)" "rc=$rc '$out'" eq "$rc:${out%%:*}" "1:wtf"

# A bad file is reported by check, a good chain passes.
conf_out GU_WTF_CONFIG="$cf/over.yaml" CLAUDE_PLUGIN_DATA="$cf/data" -- check
ck "check passes on a good chain (override only, no data file)" "rc=$conf_rc $conf_e" eq "$conf_rc" 0

# No temp file is needed: bash 3.2 writes here-documents to $TMPDIR, so the reader
# must not use any (a sandboxed hook may have no writable temp directory).
for sh in $BASHES; do
  out=$(cenv HOME="$cf/home" TMPDIR=/nonexistent/none "$sh" "$CONF" get max_fan_out 2>&1); rc=$?
  ck "works with an unusable TMPDIR ($sh)" "rc=$rc '$out'" eq "$rc:$out" "0:4"
  out=$(cenv HOME="$cf/home" TMPDIR=/nonexistent/none GU_WTF_CONFIG="$cf/list.yaml" "$sh" "$CONF" list home_markers 2>&1); rc=$?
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
    out=$(cenv HOME="$cf/home" "$sh" "$cf/links/$l" get work_root 2>&1); rc=$?
    ck "symlink $l finds the config beside the real script ($sh)" "rc=$rc '$out'" eq "$rc:$out" "0:/copied"
  done
done
out=$(cd "$cf/links" && cenv HOME="$cf/home" bash abs-link files 2>&1)
ck "symlink invocation from its own folder: files lists the copied config" "$out" eq "$out" "$(cd -P "$cf/plug/config" && pwd)/wtf.yaml"
out=$(cd "$cf/links" && cenv HOME="$cf/home" bash abs-link --help 2>&1)
ck "usage names the invoked link" "$out" has "$out" "usage: abs-link get KEY"

# Sourcing: no output, no shell option changed, functions defined, nothing leaked as an option.
for sh in $BASHES; do
  out=$(cenv HOME="$cf/home" "$sh" -c '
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
  want=$(printf 'opts-same\nsrc_rc=0\nhas-wtf_conf_files\nhas-wtf_conf_get\nhas-wtf_conf_list\nhas-wtf_work_root\n10\nrepos.yaml\n%s\nwtf: unknown config key: nope\nnope_rc=1\n1' "$cf/home/work")
  ck "sourcing changes no option and the functions work ($sh)" "$out" eq "$out" "$want"
  out=$(cenv HOME="$cf/home" "$sh" -c '. "'"$CONF"'"' 2>&1)
  ck "sourcing prints nothing ($sh)" "'$out'" eq "$out" ""
  out=$(cenv HOME="$cf/home" "$sh" -c 'set -eu; . "'"$CONF"'"; wtf_conf_get max_fan_out; echo "$-" | tr -d "\n"' 2>&1)
  ck "sourcing under set -eu works and leaves them set ($sh)" "$out" has "$out" "4"
done
out=$(cenv HOME="$cf/home" bash -c '. "'"$CONF"'"; WORK=/w wtf_work_root')
ck "wtf_work_root honours WORK when sourced" "'$out'" eq "$out" "/w"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" = 0 ]
