# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: update [--ff|--default|--stash-pull|--to <branch>] [repo] [--rebase] [--recursive|-r <depth>] [--dry-run] [--no-fetch] [--force] - one safe update step (used by gu-update); refuses anything risky; the verbs also work positionally
# to          switch to <branch>, then fast-forward it. Uncommitted changes come along, as with
#             `gu br --switch` (whose refusals apply: locked, operation in progress, branch held
#             by a worktree, branch on several remotes). A branch that is only on a remote is
#             created tracking it. When <branch> exists nowhere, the repo's default branch is
#             used, but only with -f (or --force): without it that is REFUSED, so a typo cannot
#             move a repo. Never stashes: when incoming commits touch an edited file, the repo
#             stays on the new branch, not updated, with the edit untouched.
#             --dry-run prints `plan|<current>|<target>|exact|fallback|<dirty files>`.
#             Recovery: every switch prints `back: gu br --switch <previous> <repo>`, and running
#             the same command again only updates.
# ff          behind and not ahead: pull --ff-only, then sync moved submodules if they are clean.
#             A dirty tree is included when every local change already matches the incoming
#             commit. Those copies are cleared (not stashed) so the fast-forward can update
#             the rest; a failed pull puts them back. Real local edits are refused.
# default     on a feature branch: move local <default> to origin/<default> without checkout (fast-forward only)
# stash-pull  dirty and behind: stash -u (named), pull --ff-only (or --rebase), pop. Conflicts stop with the stash kept.
# recursive   how many levels of submodules to update after the pull. The depth is a count of
#             levels, not a yes/no: 0 none (the default, so a plain update is the superproject
#             only), 1 the repo's own submodules, 2 those plus theirs, -1 every level. Spellings:
#             `--recursive <depth>`, `-r <depth>`, `--recursive=<depth>`, `-r=<depth>`,
#             `--depth=<depth>`. A bare `--recursive`/`-r` is an error, not a guessed depth.
#             (CONVENTIONS.md lists the kit's short flags.)
#             Submodules left over - below the depth, dirty, unpushed, conflicted or uninitialized -
#             are never touched and are always named.
# Before touching files, checks every incoming path is writable from here; if not (sandbox), prints
# NEEDS_USER: <command> and changes nothing. Exit codes: 0 done, 2 refused, 4 needs user, 5 conflict.
# A submodule that cannot be updated is reported (SUBMODULE_FAILED:) without changing the exit code:
# the superproject fast-forward has already succeeded, so it is a line to read, not a failed pull.

writable_check() {  # $1 top, $2 target ref -> prints unwritable paths (max 5)
  # A gitlink is a directory here, not a file: an incoming submodule bump writes
  # inside it, so probe the directory. Opening it for append always fails, which
  # used to turn every submodule bump into a false NEEDS_USER.
  ( cd "$1" && git diff --name-only HEAD "$2" | perl -ne '
      chomp; my $p = $_;
      if (-d $p) {
        my $t = "$p/.gu-probe-$$";
        if (open(my $f, ">", $t)) { close $f; unlink $t } else { print "$p/\n" }
        next;
      }
      if (-e $p) { open(my $f, ">>", $p) or print "$p\n"; next }
      my $d = $p; do { $d =~ s{/[^/]*$}{} or $d = "." } until -d $d;
      next if $seen{$d}++;
      my $t = "$d/.gu-probe-$$";
      if (open(my $f, ">", $t)) { close $f; unlink $t } else { print "$d/\n" }' | head -5 )
}

sub_busy() {        # $1 submodule path -> 0 when it holds local work an update would destroy
  [ "$(n_dirty "$1")" != 0 ] && return 0
  [ "$(G "$1" rev-list --count HEAD --not --remotes --tags)" != 0 ]
}

# sync_subs_in / sync_submodules report through these; sync_submodules clears them first.
SUB_UPDATED="" SUB_BUSY="" SUB_SKIPPED="" SUB_FAILED="" SUB_UNINIT=""

# $1 repo whose own submodules are synced, $2 top (paths are reported relative to it),
# $3 levels still to update: 0 stop here, -1 no limit, N this level and N-1 more.
# One `git submodule update` per owning repo, parents before children, because a pathspec only
# matches gitlinks in the repo the command runs in: `git -C <top> submodule update -- sub/nested`
# matches nothing and silently does nothing. This walk supplies the recursion, so git never gets
# --recursive, which is what lets a level budget and the skips below hold at every depth.
sync_subs_in() {
  local repo="$1" top="$2" levels="$3" next l st rel abs sub
  [ "$levels" = 0 ] && return 0
  [ -f "$repo/.gitmodules" ] || return 0
  next=-1; [ "$levels" = -1 ] || next=$((levels - 1))
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    parsed="$(sub_status_split "$l")"
    st="${parsed%%|*}"
    rel="${parsed#*|}"
    [ -n "$rel" ] || continue
    abs="$repo/$rel"; sub="${abs#$top/}"
    case "$st" in
      -) SUB_UNINIT="$SUB_UNINIT $sub"; continue ;;   # never initialize here: /gu-gh-repo --submodules
      U) SUB_BUSY="$SUB_BUSY $sub"; continue ;;       # conflicted gitlink: the user resolves it
    esac
    if [ "$st" = + ]; then
      if sub_busy "$abs"; then SUB_BUSY="$SUB_BUSY $sub"; continue; fi
      # --quiet: git's "Submodule path ...: checked out ..." chatter would break the
      # one-record-per-line output convention; the lines below carry the result.
      if G "$repo" submodule update --quiet -- "$rel"; then SUB_UPDATED="$SUB_UPDATED $sub"
      else SUB_FAILED="$SUB_FAILED $sub"; continue    # don't descend into one that would not move
      fi
    fi
    sync_subs_in "$abs" "$top" "$next"
  done < <(G "$repo" submodule status)
  return 0
}

sync_submodules() { # $1 top, $2 depth: 0 none, N levels, -1 every level
  local top="$1" depth="$2" accounted st p sub
  SUB_UPDATED="" SUB_BUSY="" SUB_SKIPPED="" SUB_FAILED="" SUB_UNINIT=""
  [ -f "$top/.gitmodules" ] || return 0
  sync_subs_in "$top" "$top" "$depth"
  # Whatever is still off its parent's recorded commit was out of the depth asked
  # for (depth 0 included) or was deliberately skipped. Read after the walk: moving
  # a parent moves the commit its own submodules are measured against.
  accounted=" $SUB_UPDATED $SUB_BUSY $SUB_FAILED $SUB_UNINIT "
  while IFS='|' read -r st p; do
    [ "$st" = + ] || continue
    sub="${p#$top/}"
    case "$accounted" in *" $sub "*) continue ;; esac
    SUB_SKIPPED="$SUB_SKIPPED $sub"
  done < <(submodules "$top")
  [ -n "$SUB_UPDATED" ] && echo "submodules updated:$SUB_UPDATED"
  [ -n "$SUB_SKIPPED" ] && echo "submodules skipped:$SUB_SKIPPED (depth $depth; --recursive -1 for every level)"
  [ -n "$SUB_BUSY" ] && echo "SUBMODULE_NEEDS_DECISION:$SUB_BUSY (local changes or unpushed commits; left as is)"
  [ -n "$SUB_UNINIT" ] && echo "submodules uninitialized:$SUB_UNINIT (left as is; /gu-gh-repo --submodules)"
  [ -n "$SUB_FAILED" ] && echo "SUBMODULE_FAILED:$SUB_FAILED"
  return 0
}

# ---------- --to ----------

to_resolve() {      # $1 top, $2 wanted branch -> TO_BRANCH, TO_MATCH (exact|fallback); 1 no default, 2 ambiguous
  local top="$1" want="$2" r n=0 def
  TO_BRANCH="$want"; TO_MATCH=exact
  [ "$(branch "$top")" = "$want" ] && return 0
  G "$top" show-ref --verify --quiet "refs/heads/$want" && return 0
  for r in $(G "$top" remote); do
    G "$top" show-ref --verify --quiet "refs/remotes/$r/$want" && n=$((n + 1))
  done
  [ "$n" = 1 ] && return 0
  [ "$n" -gt 1 ] && return 2
  def=$(default_branch "$top")
  [ "$def" = "?" ] && return 1
  TO_BRANCH="$def"; TO_MATCH=fallback
}

# git itself refuses to overwrite a local edit, so nothing is stashed. Local files that
# already match the incoming commit are cleared first, as `--ff` does.
to_fast_forward() { # $1 top
  local top="$1"
  if ff_worktree_is_upstream "$top"; then
    ff_clear_upstream_copies "$top" || { ff_restore_upstream_copies "$top"; ff_drop_clear_lists; return 1; }
  fi
  if ! G "$top" -c merge.autoStash=false merge --ff-only --quiet '@{u}'; then
    ff_restore_upstream_copies "$top"; ff_drop_clear_lists
    return 1
  fi
  ff_drop_clear_lists
}

update_to() {       # $1 top, $2 wanted branch, $3 depth, $4 dry run, $5 fetch, $6 extra flags for hints
  local top="$1" want="$2" depth="$3" dry="$4" fetch="$5" rflag="$6"
  local name cur where fetched=1 st=0 out rc=0 up ab behind ahead bad before
  name=$(repo_label "$top")
  if [ "$fetch" = 1 ]; then
    GIT_TERMINAL_PROMPT=0 G "$top" fetch --all --prune --quiet || fetched=0
  fi
  to_resolve "$top" "$want" || st=$?
  case "$st" in
    1) echo "REFUSED: no branch $want, and $name has no default branch"; exit 2 ;;
    2) echo "REFUSED: $want is on more than one remote"
       echo "next: git -C $top switch --track <remote>/$want"; exit 2 ;;
  esac
  # With stale refs, "no such branch" may only mean "not fetched yet".
  if [ "$TO_MATCH" = fallback ] && [ "$fetched" = 0 ]; then
    echo "REFUSED: fetch failed, so cannot tell whether $want exists"; exit 2
  fi
  [ "$fetched" = 1 ] || warn "fetch failed for $name (network/sandbox?) - it may not be up to date"
  cur=$(branch "$top")
  if [ "$TO_BRANCH" != "$cur" ] && where=$(wt_checked_out "$(wt_main "$top")" "$TO_BRANCH"); then
    echo "REFUSED: $TO_BRANCH is checked out at $where"; exit 2
  fi
  if [ "$dry" = 1 ]; then
    echo "plan|$cur|$TO_BRANCH|$TO_MATCH|$(n_dirty "$top")"
    return 0
  fi
  if [ "$TO_MATCH" = fallback ]; then
    if ! gu_force; then
      echo "REFUSED: no branch $want here or on any remote"
      echo "next: check the spelling, or: gu update --to $want $name -f  (uses the default branch, $TO_BRANCH)"
      exit 2
    fi
    echo "note: $name has no branch $want; using its default branch, $TO_BRANCH"
  fi
  if [ "$TO_BRANCH" != "$cur" ]; then
    out=$(GU_COLOR=never bash "$GU_ROOT/bin/gu" br switch "$TO_BRANCH" --repo "$top" 2>&1) || rc=$?
    printf '%s\n' "$out"
    [ "$rc" = 0 ] || exit "$rc"
    case "$cur" in DETACHED@*) ;; *) echo "back: gu br --switch $cur $name" ;; esac
  fi
  up=$(upstream "$top")
  [ "$up" = - ] && { echo "not updated: $TO_BRANCH has no upstream"; exit 2; }
  ab=$(behind_ahead "$top" '@{u}' HEAD); behind=${ab%/*}; ahead=${ab#*/}
  if [ "$behind" = 0 ]; then
    echo "current: $name $TO_BRANCH$([ "$ahead" = 0 ] || echo " ($ahead unpushed)")"
  elif [ "$ahead" != 0 ]; then
    echo "not updated: $TO_BRANCH has diverged (behind $behind, ahead $ahead)"; exit 2
  else
    bad=$(writable_check "$top" '@{u}')
    if [ -n "$bad" ]; then
      echo "NEEDS_USER: can't write here (sandbox):"; printf '  %s\n' $bad
      echo "run: ! gu update --to $want $name$rflag"
      exit 4
    fi
    before=$(G "$top" rev-parse --short HEAD)
    if ! to_fast_forward "$top"; then
      echo "not updated: incoming commits touch files you have edited; your edits are untouched"
      exit 2
    fi
    echo "updated: $name $TO_BRANCH $before..$(G "$top" rev-parse --short HEAD)"
  fi
  sync_submodules "$top" "$depth"
}

main() {
  gu_subcmd "" "ff default stash-pull" "$@"
  set -- ${GU_SUBARGS[@]+"${GU_SUBARGS[@]}"}
  local action="$GU_SUB" rebase=0 depth=0 rflag="" repo="" a top b def before bad up
  local to="" dry=0 fetch=1 force=0
  # The depth can be negative, so it is read as the NEXT argument rather than by
  # pattern: a `for a in "$@"` loop would see -1 as an unknown option.
  while [ $# -gt 0 ]; do
    a="$1"
    case "$a" in
      --rebase) rebase=1 ;;
      --recursive|-r)
        [ $# -ge 2 ] || die "update: $a needs a depth (0 none, N levels, -1 every level)"
        depth="$2"; shift ;;
      --recursive=*|-r=*|--depth=*) depth="${a#*=}" ;;
      --to)
        [ -n "${2:-}" ] || die "update: --to needs a branch"
        to="$2"; shift ;;
      --to=*) to="${a#*=}"; [ -n "$to" ] || die "update: --to needs a branch" ;;
      --dry-run) dry=1 ;;
      --no-fetch) fetch=0 ;;
      --force) force=1 ;;
      -*) die "update: unknown option $a" ;;
      *) repo="$a" ;;
    esac
    shift
  done
  [ "$depth" = -1 ] || case "$depth" in
    ''|*[!0-9]*) die "update: depth is 0 (none), a level count, or -1 (every level), not '$depth'" ;;
  esac
  [ "$depth" = 0 ] || rflag=" --recursive $depth"
  [ "$rebase" = 1 ] && rflag="$rflag --rebase"
  if [ -n "$to" ]; then
    [ -z "$action" ] || die "update: --to switches and fast-forwards by itself; drop --$action"
    [ "$rebase" = 0 ] || die "update: --to only fast-forwards; drop --rebase"
    case "$to" in -*) die "update: --to needs a branch, not '$to'" ;; esac
    [ "$force" = 1 ] && { GU_FORCE=1; export GU_FORCE; }
  else
    [ "$dry$fetch$force" = 010 ] || die "update: --dry-run, --no-fetch and --force go with --to"
    [ -n "$action" ] || die "usage: gu update --ff|--default|--stash-pull|--to <branch> [repo] [--rebase] [--recursive|-r <depth>]"
  fi
  top=$(resolve_repo "$repo")
  [ -n "$(lock_level "$top")" ] && { echo "REFUSED: locked ($(lock_level "$top")) - /gu-git-unlock first"; exit 2; }
  [ "$(op_in_progress "$top")" != - ] && { echo "REFUSED: $(op_in_progress "$top") in progress"; exit 2; }
  if [ -n "$to" ]; then
    update_to "$top" "$to" "$depth" "$dry" "$fetch" "$rflag"
    return
  fi
  b=$(branch "$top"); before=$(G "$top" rev-parse --short HEAD)

  case "$action" in
    ff|stash-pull)
      up=$(upstream "$top"); [ "$up" = - ] && { echo "REFUSED: $b has no upstream"; exit 2; }
      if [ "$action" = ff ]; then
        [ "$(behind_ahead "$top" '@{u}' HEAD | cut -d/ -f2)" = 0 ] || { echo "REFUSED: has local commits (diverged)"; exit 2; }
        ff_worktree_is_upstream "$top" || { echo "REFUSED: uncommitted changes (use stash-pull)"; exit 2; }
      fi
      bad=$(writable_check "$top" '@{u}')
      if [ -n "$bad" ]; then
        echo "NEEDS_USER: can't write here (sandbox):"; printf '  %s\n' $bad
        # One spelling for both verbs: git has no "N levels" flag, so re-running this
        # command outside the sandbox is the only thing that keeps the depth honest.
        echo "run: ! gu update --$action $(repo_label "$top")$rflag"
        exit 4
      fi
      if [ "$action" = stash-pull ]; then
        local msg; msg="gu-update $(date +%F) $b"
        G "$top" stash push -u -m "$msg" >/dev/null || { echo "REFUSED: stash failed"; exit 2; }
        echo "stashed: $msg"
        if [ "$rebase" = 1 ]; then G "$top" pull --rebase --quiet; else G "$top" pull --ff-only --quiet; fi \
          || { echo "CONFLICT: pull failed; stash kept ($msg). git -C $top status"; exit 5; }
        if ! G "$top" stash pop --quiet; then
          echo "CONFLICT: stash pop conflicted; stash kept ($msg). Files:"; G "$top" diff --name-only --diff-filter=U | sed 's/^/  /'
          exit 5
        fi
        echo "restored local changes"
      else
        ff_clear_upstream_copies "$top" || {
          ff_restore_upstream_copies "$top"; ff_drop_clear_lists
          echo "REFUSED: could not clear files that already match the incoming commit"; exit 2; }
        [ -n "$FF_CLEAR_MSG" ] && echo "$FF_CLEAR_MSG"
        if ! G "$top" pull --ff-only --quiet; then
          ff_restore_upstream_copies "$top"; ff_drop_clear_lists
          echo "CONFLICT: pull --ff-only failed"; exit 5
        fi
        ff_drop_clear_lists
      fi
      echo "updated: $(repo_label "$top") $b $before..$(G "$top" rev-parse --short HEAD)"
      sync_submodules "$top" "$depth" ;;
    default)
      def=$(default_branch "$top")
      [ "$b" = "$def" ] && { echo "REFUSED: $def is checked out (use ff)"; exit 2; }
      before=$(G "$top" rev-parse --short "$def")
      G "$top" fetch --quiet origin "$def:$def" || { echo "REFUSED: $def has local commits (not a fast-forward)"; exit 2; }
      echo "updated: $(repo_label "$top") $def $before..$(G "$top" rev-parse --short "$def") (not checked out)" ;;
    *) die "update: unknown action $action" ;;
  esac
}
