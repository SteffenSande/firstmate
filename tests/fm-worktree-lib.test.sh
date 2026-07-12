#!/usr/bin/env bash
# Focused unit tests for bin/fm-worktree-lib.sh, the shared predicate that both
# fm-spawn.sh's worktree-discovery poll and its isolation guard use to decide
# whether a resolved directory is a genuine pool worktree of the target project.
#
# The load-bearing case is the isolation-guard hardening: an unrelated git repo
# (the ~/.oh-my-zsh case) must be rejected, not merely "the primary checkout"
# rejected as the old distinct-from-primary check did.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=bin/fm-worktree-lib.sh
. "$ROOT/bin/fm-worktree-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-worktree-lib)

# A real linked worktree of the project is a pool member; the project checkout
# itself, an unrelated repo, a plain subdirectory, and a non-repo dir are not.
test_is_pool_member_predicate() {
  local proj poolwt unrelated subdir plain
  proj="$TMP_ROOT/proj"
  poolwt="$TMP_ROOT/pool-wt"
  unrelated="$TMP_ROOT/omz"    # stands in for ~/.oh-my-zsh
  subdir="$proj/sub/dir"
  plain="$TMP_ROOT/plain"
  fm_git_worktree "$proj" "$poolwt" pool-branch
  fm_git_init_commit "$unrelated"
  mkdir -p "$subdir" "$plain"

  fm_worktree_is_pool_member "$poolwt" "$proj" \
    || fail "a genuine linked worktree of the project was rejected"

  # The headline hardening: an unrelated repo must be refused.
  ! fm_worktree_is_pool_member "$unrelated" "$proj" \
    || fail "an unrelated git repo was accepted as a pool worktree (~/.oh-my-zsh hole)"

  ! fm_worktree_is_pool_member "$proj" "$proj" \
    || fail "the primary project checkout was accepted as its own worktree"

  ! fm_worktree_is_pool_member "$subdir" "$proj" \
    || fail "a plain subdirectory of the project was accepted as a worktree"

  ! fm_worktree_is_pool_member "$plain" "$proj" \
    || fail "a non-repo directory was accepted as a worktree"

  ! fm_worktree_is_pool_member "$TMP_ROOT/does-not-exist" "$proj" \
    || fail "a non-existent path was accepted as a worktree"

  pass "fm_worktree_is_pool_member accepts a real pool worktree and rejects strays"
}

# The predicate is symlink-safe: a project referenced through a symlinked prefix
# still matches its physical worktree.
test_is_pool_member_symlink_safe() {
  local realproj poolwt link
  realproj="$TMP_ROOT/real proj"     # a space, to catch unquoted-path regressions
  poolwt="$TMP_ROOT/sym-pool-wt"
  link="$TMP_ROOT/proj-link"
  fm_git_worktree "$realproj" "$poolwt" sym-branch
  ln -s "$realproj" "$link"

  fm_worktree_is_pool_member "$poolwt" "$link" \
    || fail "a worktree was rejected when the project was referenced via a symlink"
  pass "fm_worktree_is_pool_member is symlink-safe and space-safe"
}

# common-dir helper: a genuine worktree and its project resolve to the same
# absolute common dir; an unrelated repo does not; a non-repo yields nothing.
test_common_dir() {
  local proj poolwt unrelated proj_c wt_c unrel_c
  proj="$TMP_ROOT/cd-proj"
  poolwt="$TMP_ROOT/cd-pool-wt"
  unrelated="$TMP_ROOT/cd-omz"
  fm_git_worktree "$proj" "$poolwt" cd-branch
  fm_git_init_commit "$unrelated"

  proj_c=$(fm_worktree_common_dir "$proj") || fail "common dir of project failed"
  wt_c=$(fm_worktree_common_dir "$poolwt") || fail "common dir of worktree failed"
  [ "$proj_c" = "$wt_c" ] || fail "worktree common dir ($wt_c) != project common dir ($proj_c)"
  case "$proj_c" in
    /*) : ;;
    *) fail "common dir is not absolute: $proj_c" ;;
  esac

  unrel_c=$(fm_worktree_common_dir "$unrelated") || fail "common dir of unrelated repo failed"
  [ "$unrel_c" != "$proj_c" ] || fail "unrelated repo shares the project common dir"

  fm_worktree_common_dir "$TMP_ROOT" >/dev/null \
    && fail "a non-repo directory returned a common dir"
  pass "fm_worktree_common_dir resolves an absolute shared object store per repo"
}

test_is_pool_member_predicate
test_is_pool_member_symlink_safe
test_common_dir
