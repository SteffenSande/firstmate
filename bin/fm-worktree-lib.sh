#!/usr/bin/env bash
# fm-worktree-lib.sh - the single predicate for deciding whether a spawn landed in
# a genuine pool worktree of the target project.
#
# Both of fm-spawn.sh's defenses use it, so the rule is stated once here (the
# one-owner contract):
#   1. the worktree-discovery poll, to decide when the pane's cwd is really the
#      task's worktree rather than a transient directory the shell wandered into
#      (e.g. ~/.oh-my-zsh during zsh startup), and
#   2. the validate_spawn_worktree guard, the backstop that refuses to launch when
#      the resolved worktree is anything other than a real pool worktree.
#
# The load-bearing test is the git common dir (the shared object store): every
# linked worktree of a repo resolves to the same common dir, while an unrelated
# repo resolves to its own. A "distinct from the project checkout" test alone is
# too weak - it lets ANY other git repo through, which is how ~/.oh-my-zsh was
# once recorded as a worktree= and had a turn-end hook installed into it.

# fm_worktree_common_dir <dir>: print <dir>'s git common dir as an absolute
# physical path, or print nothing and return non-zero when <dir> is not inside a
# git repo. cd into <dir> first so git's possibly-relative --git-common-dir output
# (older git prints ".git"; the -C form can print a path relative to <dir>)
# resolves correctly regardless of git version.
fm_worktree_common_dir() {  # <dir>
  ( cd "$1" 2>/dev/null || exit 1
    cdir=$(git rev-parse --git-common-dir 2>/dev/null) || exit 1
    [ -n "$cdir" ] || exit 1
    cd "$cdir" 2>/dev/null || exit 1
    pwd -P )
}

# fm_worktree_is_pool_member <candidate> <project>: succeed only when <candidate>
# is a genuine worktree of <project>'s repo AND is distinct from <project> itself.
# Rejects: a non-existent/unreadable path, a non-repo directory, a plain
# subdirectory of a repo (its own top-level is elsewhere), the project checkout
# itself, and any repo with a different object store (an unrelated repo the pane
# transiently reported). A treehouse pool worktree and an Orca-managed git
# worktree both share the project's object store, so both pass.
fm_worktree_is_pool_member() {  # <candidate> <project>
  local cand=$1 proj=$2 cand_real proj_real cand_top cand_top_real cand_common proj_common
  cand_real=$(cd "$cand" 2>/dev/null && pwd -P) || return 1
  proj_real=$(cd "$proj" 2>/dev/null && pwd -P) || return 1
  # The candidate must be a worktree root, not a subdirectory of one.
  cand_top=$(git -C "$cand" rev-parse --show-toplevel 2>/dev/null) || return 1
  cand_top_real=$(cd "$cand_top" 2>/dev/null && pwd -P) || return 1
  [ "$cand_real" = "$cand_top_real" ] || return 1
  # Distinct from the primary project checkout (never tangle the primary).
  [ "$cand_real" != "$proj_real" ] || return 1
  # Same repo: shared object store.
  cand_common=$(fm_worktree_common_dir "$cand") || return 1
  proj_common=$(fm_worktree_common_dir "$proj") || return 1
  [ "$cand_common" = "$proj_common" ] || return 1
}
