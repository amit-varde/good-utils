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

echo
echo "passed: $pass   failed: $fail"
[ "$fail" = 0 ]
