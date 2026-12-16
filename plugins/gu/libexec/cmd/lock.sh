# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: lock [repo...] [--all-repos] [--status] [--level git|files|full] [--recursive] [--reason TEXT] - lock repos against accidental changes
# git:   hooks (core.hooksPath -> <gitdir>/gu-lock/hooks) refuse every local ref change except
#        refs/remotes/* (reference-transaction; --no-verify can't skip it) and any push. Fetch works.
# files: tracked files + their dirs chmod a-w.   full: both.
# Every level also chmod -R go-rwx (mode-safe form of the `lock` alias, chmod -R 700).
#
# State lives in <gitdir>/gu-lock/ and `gu unlock` removes it:
#   state            level, reason, date, previous core.hooksPath, phase=applying|locked
#   modes-before     the group/other bits each path had, so unlock puts back those and no others
#   readonly-before  tracked paths the owner already could not write (levels files and full)
#   hooks/           copies of hooks/guard-hook.sh
#
# Failure and recovery: everything unlock needs is saved BEFORE the repo is changed, and
# `state` is moved into place in one step. A lock killed part way reads PARTIAL in
# `gu lock --status`; `gu lock` finishes it (without capturing again, so the saved
# originals survive) and `gu unlock` undoes it. A lock made by an older gu has no
# modes-before: unlock leaves group/other access removed and says how to grant it, because
# guessing would expose private files.
#
# Broken locks: an earlier gu wrote the state to <gitdir>/gu:lock while the hooks read
# <gitdir>/gu-lock, so the lock blocked nothing, and its unlock removed the folder but left
# core.hooksPath pointing into it. `gu lock` and `gu unlock` first undo such a lock from its
# own records (lock_repair), then carry on; `gu lock --status` reads it as PARTIAL. A repair
# killed part way can be run again. `gu lock` killed between the repair and the new lock
# leaves the repo unlocked, which `gu lock --status` shows.

LOCK_HOOKS="pre-commit prepare-commit-msg commit-msg pre-merge-commit pre-rebase pre-push pre-applypatch applypatch-msg reference-transaction"
SANDBOX_HINT="(sandbox? run it yourself: ! gu $GU_CMDLINE)"

tracked_paths() {   # $1 top -> NUL-separated tracked regular files, their dirs and top (no symlinks/gitlinks)
  ( cd "$1" && git ls-files -z | perl -0ne '
      chomp; next unless -f $_ && ! -l $_;
      print "$ENV{PWD}/$_\0";
      my $d = $_; while ($d =~ s{/[^/]+$}{}) { $dirs{$d}=1 }
      END { print "$ENV{PWD}/$_\0" for sort keys %dirs; print "$ENV{PWD}\0" }' )
}

lock_targets() {    # $1 top, $2 recursive -> top and (optionally) initialized submodules, one per line
  [ "$2" = 1 ] && init_submodules "$1"
  echo "$1"
}

save_modes() {      # $1 top -> NUL records "<octal group/other bits> <path below top>"
  perl -MFile::Find -e '
    my $top = shift;
    find({ no_chdir => 1, wanted => sub {
      my @s = lstat($File::Find::name) or return;
      return if -l _;
      my $go = $s[2] & 077 or return;
      printf "%o %s\0", $go, substr($File::Find::name, length $top);
    } }, $top);' "$1"
}

# Only ever adds bits, so locks on a repo and on its submodule can be undone in either order.
restore_modes() {   # $1 top, $2 file written by save_modes
  perl -e '
    my ($top, $file) = @ARGV;
    open my $f, "<", $file or die "cannot read $file: $!\n";
    local $/ = "\0";
    while (my $rec = <$f>) {
      chomp $rec;
      my ($go, $rel) = split / /, $rec, 2;
      my $path = $top . $rel;
      my @s = lstat($path) or next;
      next if -l _;
      chmod(($s[2] & 07777) | oct($go), $path);
    }' "$1" "$2"
}

lock_leftover() {   # $1 top -> 0 when an interrupted lock left traces but no `state`
  local ld
  ld="$(lock_dir "$1")"
  [ -f "$ld/state" ] && return 1
  [ -f "$ld/state.tmp" ] && return 0
  [ "$(G "$1" config --local --get core.hooksPath)" = "$ld/hooks" ]
}

lock_prepare() {    # $1 top, $2 level, $3 reason: save what unlock needs; the repo is not changed
  local top="$1" level="$2" reason="$3" ld prev prev_set=0 h
  ld="$(lock_dir "$top")"
  prev=$(G "$top" config --local --get core.hooksPath) && prev_set=1
  mkdir -p "$ld/hooks" 2>/dev/null || die "cannot write $ld $SANDBOX_HINT"
  for h in $LOCK_HOOKS; do
    cp "$GU_HOME/hooks/guard-hook.sh" "$ld/hooks/$h" && chmod +x "$ld/hooks/$h" || { rm -rf "$ld"; die "cannot write $ld/hooks $SANDBOX_HINT"; }
  done
  save_modes "$top" >"$ld/modes-before" || { rm -rf "$ld"; die "cannot record permissions in $ld $SANDBOX_HINT"; }
  if [ "$level" != git ]; then
    tracked_paths "$top" | perl -0ne 'chomp; print "$_\0" unless -w $_' >"$ld/readonly-before"
  fi
  printf 'level=%s\nreason=%s\ndate=%s\nprev_hooks_set=%s\nprev_hooks=%s\nphase=applying\n' \
    "$level" "$reason" "$(date '+%Y-%m-%d %H:%M')" "$prev_set" "$prev" >"$ld/state.tmp" \
    && mv "$ld/state.tmp" "$ld/state" || { rm -rf "$ld"; die "cannot write $ld/state $SANDBOX_HINT"; }
}

lock_apply() {      # $1 top, $2 level, $3 fresh (1 = nothing changed yet). Safe to repeat.
  local top="$1" level="$2" fresh="$3" gd ld
  gd=$(commondir "$top"); ld="$(lock_dir "$top")"
  if [ "$level" != files ] && ! G "$top" config --local core.hooksPath "$ld/hooks"; then
    # The first change. On a fresh lock there is nothing to undo, so leave no state behind.
    [ "$fresh" = 1 ] && rm -rf "$ld"
    die "cannot write $gd/config $SANDBOX_HINT"
  fi
  chmod -R go-rwx "$top" 2>/dev/null
  if [ "$level" != git ]; then
    tracked_paths "$top" | xargs -0 chmod a-w 2>/dev/null
  fi
  sed 's/^phase=applying$/phase=locked/' "$ld/state" >"$ld/state.tmp" && mv "$ld/state.tmp" "$ld/state" \
    || die "cannot write $ld/state $SANDBOX_HINT"
}

lock_one() {        # $1 top, $2 level, $3 reason, $4 level_set (1: --level was given)
  local top="$1" level="$2" reason="$3" level_set="$4" ld fresh=1 old
  if lock_broken "$top"; then
    # Keep the level and reason the broken lock was asked for, unless new ones were given.
    old="$(broken_dir "$top")/state"
    if [ -f "$old" ]; then
      [ "$level_set" = 1 ] || level=$(sed -n 's/^level=//p' "$old")
      [ -n "$reason" ] || reason=$(sed -n 's/^reason=//p' "$old")
      case "$level" in git|files|full) ;; *) level=git ;; esac
    fi
    echo "note: cleaning up a broken lock of $top, which blocked nothing"
    lock_repair "$top"
  fi
  ld="$(lock_dir "$top")"
  if [ -f "$ld/state" ]; then
    if [ "$(lock_field "$top" phase)" != applying ]; then
      echo "already locked: $top ($(lock_level "$top"))"; return 0
    fi
    level=$(lock_level "$top"); fresh=0
    echo "note: finishing an interrupted lock of $top at level $level"
  else
    lock_leftover "$top" && unlock_one "$top"
    [ "$(n_dirty "$top")" != 0 ] && echo "note: $top has uncommitted changes; they stay (read-only with files/full)"
    lock_prepare "$top" "$level" "$reason"
  fi
  lock_apply "$top" "$level" "$fresh"
  echo "locked ($level): $top"
}

hooks_restore() {   # $1 top, $2 the earlier core.hooksPath ('' = unset it)
  local cur
  cur=$(G "$1" config --local --get core.hooksPath)
  if [ -n "$2" ]; then G "$1" config --local core.hooksPath "$2"; else G "$1" config --local --unset core.hooksPath; fi
  [ "$(G "$1" config --local --get core.hooksPath)" != "$cur" ] || die "cannot write $(commondir "$1")/config $SANDBOX_HINT"
}

hooks_lost_note() { # $1 top
  echo "note: the earlier core.hooksPath of $1 was not kept. If the repo had its own, set it again: git -C $1 config core.hooksPath <dir>"
}

# Restores everything the lock folder records, then removes the folder. Safe to repeat.
unlock_undo() {     # $1 top, $2 lock folder, $3 its state file
  local top="$1" ld="$2" st="$3" gd level cur prev
  gd=$(commondir "$top")
  level=$(sed -n 's/^level=//p' "$st" 2>/dev/null)
  # Touch core.hooksPath only while it points at this folder's copy: otherwise we never set it,
  # or the user has since changed it.
  cur=$(G "$top" config --local --get core.hooksPath)
  case "$cur" in
    */"${ld##*/}"/hooks)
      prev=$(sed -n 's/^prev_hooks=//p' "$st" 2>/dev/null)
      case "$prev" in
        */gu:lock/hooks) hooks_lost_note "$top"; prev="" ;;
        */gu-lock/hooks)
          # Put it back only when a broken lock was laid over a real one, which stays.
          if [ "$ld" != "$(lock_dir "$top")" ] && [ -f "$gd/gu-lock/state" ]; then prev="$gd/gu-lock/hooks"; else prev=""; fi ;;
      esac
      hooks_restore "$top" "$prev" ;;
  esac
  if [ "$level" != git ] && [ -f "$ld/readonly-before" ]; then
    tracked_paths "$top" | perl -0ne '
        BEGIN { open my $f, "<", shift @ARGV or die; local $/="\0"; while (<$f>) { chomp; $ro{$_}=1 } }
        chomp; print "$_\0" unless $ro{$_}' "$ld/readonly-before" | xargs -0 chmod u+w 2>/dev/null
  fi
  if [ -f "$ld/modes-before" ]; then
    restore_modes "$top" "$ld/modes-before" || die "cannot restore permissions from $ld/modes-before $SANDBOX_HINT"
  else
    echo "note: original permissions unknown, so group/other access stays removed. To grant group/other read: chmod -R go+rX $top (this also exposes private files)"
  fi
  rm -rf "$ld"
}

broken_dir()  { echo "$(commondir "$1")/gu:lock"; }   # only ever read and removed, never created

lock_broken() {     # $1 top -> 0 when a broken (gu:lock) lock left something behind
  [ -d "$(broken_dir "$1")" ] && return 0
  case "$(G "$1" config --local --get core.hooksPath)" in */gu:lock/hooks) return 0 ;; esac
  return 1
}

lock_repair() {     # $1 top. Undo a broken lock; a real gu-lock lock under it stays. Safe to repeat.
  local top="$1" gd bad st good=""
  gd=$(commondir "$top"); bad=$(broken_dir "$top")
  st="$bad/state"; [ -f "$st" ] || st="$bad/state.tmp"
  if [ -f "$st" ]; then
    unlock_undo "$top" "$bad" "$st"
  else
    rm -rf "$bad"     # no state: the lock stopped before it changed the repo
  fi
  [ -d "$bad" ] && die "cannot remove $bad $SANDBOX_HINT"
  case "$(G "$top" config --local --get core.hooksPath)" in
    */gu:lock/hooks)
      # The broken unlock removed the folder, and with it the only record of the earlier value.
      [ -f "$gd/gu-lock/state" ] && [ "$(lock_level "$top")" != files ] && good="$gd/gu-lock/hooks"
      hooks_restore "$top" "$good"
      [ -n "$good" ] || hooks_lost_note "$top" ;;
  esac
}

unlock_one() {      # $1 top. Safe to repeat: state is removed only after everything is restored.
  local top="$1" ld st repaired=0
  if lock_broken "$top"; then
    echo "note: cleaning up a broken lock of $top, which blocked nothing"
    lock_repair "$top"
    repaired=1
  fi
  ld="$(lock_dir "$top")"; st="$ld/state"
  if [ ! -f "$st" ]; then
    if lock_leftover "$top"; then
      echo "note: undoing an interrupted lock of $top"
      st="$ld/state.tmp"
    else
      if [ "$repaired" = 1 ]; then echo "unlocked: $top"; else echo "not locked: $top"; fi
      return 0
    fi
  fi
  unlock_undo "$top" "$ld" "$st"
  echo "unlocked: $top"
}

lock_status() {     # [repo...] [--all-repos]: which repos and submodules are locked (also `gu locks`)
  local r t lv word
  repos_from_args "$@"
  echo "repo|state|level|since|reason"
  for r in "${REPOS[@]}"; do
    for t in "$r" $(init_submodules "$r"); do
      lv=$(lock_level "$t")
      if lock_broken "$t"; then
        echo "$(repo_label "$t")|PARTIAL|-|-|broken lock that blocks nothing; gu lock redoes it, gu unlock removes it"
      elif [ -n "$lv" ]; then
        word=LOCKED
        [ "$(lock_field "$t" phase)" = applying ] && word=PARTIAL
        echo "$(repo_label "$t")|$word|$lv|$(lock_field "$t" date)|$(lock_field "$t" reason)"
      elif lock_leftover "$t"; then
        echo "$(repo_label "$t")|PARTIAL|-|-|interrupted lock; gu unlock undoes it"
      elif [ "$t" = "$r" ]; then
        echo "$(repo_label "$t")|unlocked|-|-|-"
      fi
    done
  done
}

lock_main() {       # $1 lock|unlock, rest: args
  local action="$1" level=git level_set=0 recursive=0 reason="" status=0 scope="" repos=() r t; shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --level) level="$2"; level_set=1; shift ;; --level=*) level="${1#*=}"; level_set=1 ;;
      --recursive|-r) recursive=1 ;;
      --reason) reason="$2"; shift ;; --reason=*) reason="${1#*=}" ;;
      --status) status=1 ;;
      --all-repos) scope=--all-repos ;;
      -*) die "$action: unknown option $1" ;;
      *) repos+=("$1") ;;
    esac; shift
  done
  case "$level" in git|files|full) ;; *) die "level must be git, files or full" ;; esac
  if [ "$status" -eq 1 ]; then
    lock_status ${scope:+"$scope"} ${repos[@]+"${repos[@]}"}
    return 0
  fi
  # No repo means the one you are in; the skill confirms it by name before locking.
  repos_from_args ${scope:+"$scope"} ${repos[@]+"${repos[@]}"}
  for r in "${REPOS[@]}"; do
    for t in $(lock_targets "$r" "$recursive"); do
      if [ "$action" = lock ]; then lock_one "$t" "$level" "$reason" "$level_set"; else unlock_one "$t"; fi
    done
  done
}

main() { lock_main lock "$@"; }
