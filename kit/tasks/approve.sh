#!/usr/bin/env bash
# Finalize an approved task.  Usage: ./approve.sh <task-id> [--merge | --local]
#
# The approval is always the captain's. Claude may run this only after the captain replied
# "approve <task-id>": a hook records that as a one-time pass, checked below.
#
# --merge: merge the open PR on GitHub, then finalize. One step instead of two.
# GitHub mode (default when a remote exists): run AFTER you approved and merged
#   the PR on GitHub — this verifies the merge, fast-forwards main, and cleans up.
#   It REFUSES if the PR isn't merged yet: approval happens on GitHub, not here.
# Local mode (--local, or no remote): running this IS the approval — it merges
#   the task branch into main with --no-ff after you reviewed the diff.
set -euo pipefail
source "$(dirname "$0")/_lib.sh"

id="${1:?usage: approve.sh <task-id> [--local]}"
mode="${2:-}"

f="$(find_task "$id")"
[ -n "$f" ] || die "unknown task: $id"
[ "$(fm "$f" status)" = "in-review" ] || die "cannot approve: $id has status '$(fm "$f" status)' (expected in-review)"
feat="$(task_feature "$f")"
featdir="$(task_feature_dir "$f")"
branch="$(task_branch "$f")"
git -C "$ROOT" rev-parse --verify -q "$branch" >/dev/null || die "branch $branch not found"

base="$(task_base "$f")"

# Approving any task of a feature approves the feature's single PR — every
# in-review sibling flips to done together (they shipped in the same diff).
done_ids="$id"
if [ -n "$feat" ]; then
  done_ids="$(feature_ids_in "$featdir" in-review)"; done_ids="${done_ids% }"
fi

if [ "$mode" != "--local" ] && has_origin; then
  if [ "$mode" = "--merge" ]; then
    has_gh || die "--merge needs the gh CLI"
    state="$(cd "$ROOT" && gh pr view "$branch" --json state -q .state 2>/dev/null || true)"
    if [ "$state" = "OPEN" ]; then
      pr_base="$(cd "$ROOT" && gh pr view "$branch" --json baseRefName -q .baseRefName)"
      [ "$pr_base" = "$base" ] || die "the PR for $id goes into '$pr_base', not $base. Run submit.sh again to correct it."
      head="$(cd "$ROOT" && gh pr view "$branch" --json headRefOid -q .headRefOid)"
      require_approval "$id" "$head"
      # --match-head-commit: GitHub refuses if anything was pushed after the approval.
      (cd "$ROOT" && gh pr merge "$branch" --squash --match-head-commit "$head") \
        || die "GitHub did not merge the PR (conflict, failing checks or branch protection?)"
    elif [ "$state" != "MERGED" ]; then
      die "no open PR for $branch"
    fi
  fi
  git -C "$ROOT" fetch origin
  merged=no
  # Prefer the PR state (robust to squash/rebase merges), fall back to ancestry. The PR must
  # have been merged into THIS task's branch: merged somewhere else is not delivered.
  if has_gh; then
    case "$(gh pr view "$branch" --json state,baseRefName -q '.state + " " + .baseRefName' 2>/dev/null || true)" in
      "MERGED $base") merged=yes ;;
      "MERGED "*) die "the PR for $id was merged into another branch, not $base" ;;
    esac
  fi
  if [ "$merged" = no ] && git -C "$ROOT" merge-base --is-ancestor "$branch" "refs/remotes/origin/$base" 2>/dev/null; then
    merged=yes
  fi
  [ "$merged" = yes ] || die "PR for $id is NOT merged on origin/$base yet — approve & merge it on GitHub first"
  if [ "$base" = "$MAIN_BRANCH" ]; then sync_main; else fetch_base "$base"; refresh_release_worktree "$base"; fi
elif [ "$base" != "$MAIN_BRANCH" ]; then
  ! has_origin || die "--local does not work for release $base when there is a remote — merge the PR on GitHub"
  require_approval "$id" "$(git -C "$ROOT" rev-parse "$branch")"
  merge_into_release "$base" "$branch" "Merge $branch: $(fm "$f" title)" || die "not merged into $base"
else
  # Local approval gate: the human running this command is the approval.
  [ "$(git -C "$ROOT" branch --show-current)" = "$MAIN_BRANCH" ] || die "main checkout must be on $MAIN_BRANCH"
  require_approval "$id" "$(git -C "$ROOT" rev-parse "$branch")"
  git -C "$ROOT" merge --no-ff "$branch" -m "Merge $branch: $(fm "$f" title)"
fi

# Flip status → done, tear down the worktree/branch, snapshot the board.
rm -f "$APPROVALS/$id"
if [ "$base" != "$MAIN_BRANCH" ]; then
  finalize_done "$id" "$f" "$branch" "[board] $done_ids approved → in-release ($base)"
  echo "APPROVED $done_ids → in release $base. It reaches $MAIN_BRANCH when you publish the release."
  echo "Work for $base that depends on it is now unblocked (./next.sh)."
  exit 0
fi
finalize_done "$id" "$f" "$branch" "[board] $done_ids approved → done"
sync_release || echo "WARNING: $MAIN_BRANCH has this, release $RELEASE does not yet. Fix the problem above, then run $TASKS_DIR/sync-release.sh" >&2

echo "APPROVED $done_ids → done. Dependent tasks are now unblocked (./next.sh)."
