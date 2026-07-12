#!/usr/bin/env bash
# Behavior tests for fm-spawn.sh batch dispatch (`id=repo` pairs).
#
# The parser/path-scoping cases exercise argument routing only: each spawn
# attempt fails fast at the missing-brief check, which is reached before any
# tmux/treehouse side effect, so those tests create no windows or worktrees.
# FM_SPAWN_NO_GUARD=1 keeps them off the live watcher guard / state.
#
# The worktree-resolution cases go further: they drive a real tmux-backend spawn
# with a fake `tmux` on PATH that scripts each pane's current path, reproducing
# the batch bug where the discovery poll latched a transient non-worktree cwd
# (e.g. ~/.oh-my-zsh, the nearest git repo the shell wandered into during
# startup) and recorded it as worktree=. They assert each task records a genuine
# pool worktree of its own project, never a stray repo.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPAWN="$ROOT/bin/fm-spawn.sh"
TMP_ROOT=$(fm_test_tmproot fm-spawn-batch)
export FM_BACKEND=tmux

# fm_fake_tmux <fakebin>: drop a fake `tmux` that scripts pane_current_path per
# window. Container/window/send subcommands are no-ops; `treehouse get` and the
# launch command are only ever sent as (ignored) keystrokes, so no real worktree
# is ever created. Per window <w>, poll N returns the contents of
# "$FM_FAKE_CWD_DIR/<w>.transient" for the first FM_FAKE_TRANSIENT_POLLS polls
# (default 1), then "$FM_FAKE_CWD_DIR/<w>.worktree" thereafter - modelling a pane
# that briefly reports a wrong cwd before treehouse get lands it in the worktree.
fm_fake_tmux() {
  local fakebin=$1
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
set -u
cmd=${1:-}; shift || true
case "$cmd" in
  has-session|new-session|new-window|send-keys|kill-window|select-window|set-option) exit 0 ;;
  list-windows) exit 0 ;;  # no pre-existing windows
  display-message)
    target= ; fmt=
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) target=${2:-}; shift 2 ;;
        -p) shift ;;
        *) fmt=$1; shift ;;
      esac
    done
    case "$fmt" in
      '#S') printf 'firstmate\n' ;;
      '#{pane_current_path}')
        win=${target#*:}
        count_file="$FM_FAKE_CWD_DIR/$win.count"
        n=0; [ -f "$count_file" ] && n=$(cat "$count_file")
        n=$((n + 1)); printf '%s' "$n" > "$count_file"
        if [ "$n" -le "${FM_FAKE_TRANSIENT_POLLS:-1}" ]; then
          cat "$FM_FAKE_CWD_DIR/$win.transient" 2>/dev/null || true
        else
          cat "$FM_FAKE_CWD_DIR/$win.worktree" 2>/dev/null || true
        fi
        ;;
    esac
    exit 0 ;;
  *) exit 0 ;;
esac
SH
  chmod +x "$fakebin/tmux"
}

# fm_spawn_env <home> <cwddir> <fakebin>: run fm-spawn.sh with the fake tmux and a
# clean, home-scoped environment. Extra args are passed through to fm-spawn.sh.
run_spawn_wt() {
  local home=$1 cwddir=$2 fakebin=$3
  shift 3
  # Run from a neutral cwd (the home, never a linked worktree whose .git is a
  # file) so incidental relative-path writes never depend on the caller's cwd.
  ( cd "$home" &&
    FM_ROOT_OVERRIDE='' \
      FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
      FM_HOME="$home" \
      FM_BACKEND=tmux FM_SPAWN_NO_GUARD=1 \
      FM_FAKE_CWD_DIR="$cwddir" \
      TMUX='' \
      PATH="$fakebin:$PATH" \
      "$SPAWN" "$@" 2>&1 )
}

# Clear ambient firstmate overrides so the behavior test owns its environment.
run_spawn() {
  FM_ROOT_OVERRIDE='' \
    FM_HOME='' \
    FM_STATE_OVERRIDE='' \
    FM_DATA_OVERRIDE='' \
    FM_PROJECTS_OVERRIDE='' \
    FM_CONFIG_OVERRIDE='' \
    FM_SPAWN_NO_GUARD=1 \
    "$SPAWN" "$@" 2>&1
}

# Every pair in a batch is dispatched even though the first one fails; the loop
# must not stop early. This is the load-bearing batch guarantee, kept explicit.
test_batch_dispatches_every_pair() {
  local out status
  out=$(run_spawn nope-batch-a-z1=projects/none-a nope-batch-b-z2=projects/none-b)
  status=$?
  [ "$status" -ne 0 ] || fail "batch with missing briefs should exit non-zero"
  printf '%s\n' "$out" | grep -F 'batch: FAILED to spawn nope-batch-a-z1 (projects/none-a)' >/dev/null \
    || fail "first pair was not dispatched/reported"
  printf '%s\n' "$out" | grep -F 'batch: FAILED to spawn nope-batch-b-z2 (projects/none-b)' >/dev/null \
    || fail "second pair was not dispatched/reported (loop stopped early?)"
  pass "batch dispatch re-execs and reports every id=repo pair"
}

# Boundary cases for batch detection. Each row:
#   <label>|<batch yes/no>|<expect substring>|<args>
# batch=yes -> a 'batch:' line must appear; batch=no -> it must not.
test_batch_mode_boundaries() {
  local label batch expect args out status
  while IFS='|' read -r label batch expect args; do
    [ -n "$label" ] || continue
    # shellcheck disable=SC2086  # args is an intentional word-split arg list
    out=$(run_spawn $args)
    status=$?
    [ "$status" -ne 0 ] || fail "$label: expected non-zero exit"
    if [ -n "$expect" ]; then
      printf '%s\n' "$out" | grep -F "$expect" >/dev/null || fail "$label: missing '$expect'"
    fi
    case "$batch" in
      yes) printf '%s\n' "$out" | grep -F 'batch:' >/dev/null || fail "$label: did not enter batch dispatch" ;;
      no)  printf '%s\n' "$out" | grep -F 'batch:' >/dev/null && fail "$label: wrongly entered batch dispatch" ;;
    esac
  done <<'ROWS'
single id=repo pair routes through batch|yes|batch: FAILED to spawn nope-batch-solo-z3 (projects/none-solo)|nope-batch-solo-z3=projects/none-solo
non-pair arg in batch is rejected|yes|batch dispatch expects every argument as id=repo; got 'bogus-no-equals'|nope-batch-mix-z5=projects/none-mix bogus-no-equals
plain '<id> <repo>' is single-task|no||nope-single-z4 projects/none-single
id part containing '/' is not a pair|no||weird/id-z6=projects/none projects/none
ROWS
  pass "batch detection: single pair batches, non-pair rejected, single-task and slash-id stay single"
}

# A projects/ path is resolved through the firstmate home, never the caller cwd,
# before the missing-brief check. One row per home-scoping override.
test_projects_path_scoping() {
  local label use_override id home projects out status expected
  while IFS='|' read -r label use_override id; do
    [ -n "$label" ] || continue
    home="$TMP_ROOT/$id home"
    projects="$TMP_ROOT/$id projects"
    mkdir -p "$home/data" "$projects/alpha"
    if [ "$use_override" = yes ]; then
      out=$(FM_ROOT_OVERRIDE='' FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
        FM_HOME="$home" FM_PROJECTS_OVERRIDE="$projects" FM_SPAWN_NO_GUARD=1 \
        "$SPAWN" "$id" projects/alpha codex 2>&1)
    else
      mkdir -p "$home/projects/alpha"
      out=$(FM_ROOT_OVERRIDE='' FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
        FM_HOME="$home" FM_SPAWN_NO_GUARD=1 \
        "$SPAWN" "$id" projects/alpha codex 2>&1)
    fi
    status=$?
    [ "$status" -ne 0 ] || fail "$label: spawn with missing brief should fail"
    expected="error: no brief at $home/data/$id/brief.md"
    printf '%s\n' "$out" | grep -F "$expected" >/dev/null \
      || fail "$label: projects/alpha was not resolved through the home before the brief check"
    printf '%s\n' "$out" | grep -F 'cd: projects/alpha' >/dev/null \
      && fail "$label: spawn resolved projects/alpha from the caller cwd"
  done <<'ROWS'
FM_HOME scopes projects/|no|nope-home-z7
FM_PROJECTS_OVERRIDE scopes projects/|yes|nope-override-z8
ROWS
  pass "projects/ paths are scoped through the firstmate home for single-task spawn"
}

# The discovery poll must not latch a transient cwd that merely differs from the
# project. A pane that briefly reports an unrelated git repo (the ~/.oh-my-zsh
# case) before treehouse get moves it must be skipped; only the genuine pool
# worktree gets recorded. This is the single-task core of the batch bug.
test_poll_skips_transient_wrong_worktree() {
  local base home cwddir fakebin proj poolwt unrelated id meta out
  base="$TMP_ROOT/poll-skip"
  home="$base/home"
  cwddir="$base/cwd"
  fakebin=$(fm_fakebin "$base")
  mkdir -p "$home/data" "$home/state" "$cwddir"
  fm_fake_tmux "$fakebin"

  proj="$base/proj"
  poolwt="$base/pool-wt"
  unrelated="$base/omz"       # stands in for ~/.oh-my-zsh
  fm_git_worktree "$proj" "$poolwt" pool-branch
  fm_git_init_commit "$unrelated"

  id="poll-skip-p1"
  mkdir -p "$home/data/$id"
  printf 'do the thing\n' > "$home/data/$id/brief.md"
  printf '%s' "$unrelated" > "$cwddir/fm-$id.transient"
  printf '%s' "$poolwt" > "$cwddir/fm-$id.worktree"

  out=$(run_spawn_wt "$home" "$cwddir" "$fakebin" "$id" "$proj" --harness claude)
  meta="$home/state/$id.meta"
  assert_present "$meta" "spawn should have written meta: $out"
  assert_grep "worktree=$poolwt" "$meta" \
    "poll latched a wrong worktree instead of the pool worktree: $(cat "$meta" 2>/dev/null)"
  assert_no_grep "worktree=$unrelated" "$meta" \
    "poll recorded the transient unrelated repo as the worktree"
  assert_absent "$unrelated/.claude" \
    "spawn installed the turn-end hook into the unrelated repo (~/.oh-my-zsh symptom)"
  pass "discovery poll skips a transient non-pool cwd and records the real pool worktree"
}

# A real two-pair batch: each pair's pane briefly reports an unrelated repo, then
# its own project's pool worktree. Every task must record its own pool worktree,
# never the stray repo and never the other task's worktree.
test_batch_records_own_pool_worktree() {
  local base home cwddir fakebin unrelated i id proj poolwt out meta
  base="$TMP_ROOT/batch-wt"
  home="$base/home"
  cwddir="$base/cwd"
  fakebin=$(fm_fakebin "$base")
  mkdir -p "$home/data" "$home/state" "$cwddir"
  fm_fake_tmux "$fakebin"

  unrelated="$base/omz"
  fm_git_init_commit "$unrelated"

  local -a ids=() projs=() poolwts=()
  for i in 1 2; do
    id="batch-wt-b$i"
    proj="$base/proj$i"
    poolwt="$base/pool-wt$i"
    fm_git_worktree "$proj" "$poolwt" "pool-branch-$i"
    mkdir -p "$home/data/$id"
    printf 'task %s\n' "$i" > "$home/data/$id/brief.md"
    printf '%s' "$unrelated" > "$cwddir/fm-$id.transient"
    printf '%s' "$poolwt" > "$cwddir/fm-$id.worktree"
    ids+=("$id"); projs+=("$proj"); poolwts+=("$poolwt")
  done

  out=$(run_spawn_wt "$home" "$cwddir" "$fakebin" \
    "${ids[0]}=${projs[0]}" "${ids[1]}=${projs[1]}" --harness claude)

  for i in 0 1; do
    meta="$home/state/${ids[$i]}.meta"
    assert_present "$meta" "batch task ${ids[$i]} wrote no meta: $out"
    assert_grep "worktree=${poolwts[$i]}" "$meta" \
      "batch task ${ids[$i]} recorded the wrong worktree: $(cat "$meta" 2>/dev/null)"
    assert_no_grep "worktree=$unrelated" "$meta" \
      "batch task ${ids[$i]} recorded the transient unrelated repo as its worktree"
  done
  # No cross-contamination between the two tasks' worktrees.
  assert_no_grep "worktree=${poolwts[1]}" "$home/state/${ids[0]}.meta" \
    "batch task ${ids[0]} recorded the other task's worktree"
  assert_absent "$unrelated/.claude" \
    "batch spawn installed a turn-end hook into the unrelated repo"
  pass "batch dispatch records each task's own pool worktree, never a stray repo"
}

test_batch_dispatches_every_pair
test_batch_mode_boundaries
test_projects_path_scoping
test_poll_skips_transient_wrong_worktree
test_batch_records_own_pool_worktree
