#!/usr/bin/env bash
# FIRSTMATE path — auto-merge a LOW-RISK task after the reviewer gate passed.
# Usage: ./auto-approve.sh <task-id> <risk> [--local]
#
# This is the ONLY automated merge path, and it is deliberately hard to abuse:
#   1. It is OFF unless `auto_merge.enabled: true` in .helm-kit.json — the captain's
#      kill switch. Flip it off and every task reverts to manual approve.sh.
#   2. It refuses any risk tier other than `low`.
#   3. It INDEPENDENTLY re-scans the diff against the never-auto-merge deny-lists
#      (control-plane files + the project's high-blast-radius globs) and refuses on any
#      hit — no matter what the reviewer or firstmate claimed. The script, not the model,
#      is the final authority, so Claude cannot talk its way to a protected merge.
#   4. It takes in the latest main (or the release the work goes into) and runs the project's own check (.claude/skills/verify/run)
#      itself. No check, or a failing one, means no auto-merge. An agent's word is not enough.
# On any refusal it exits non-zero and tells the firstmate to route the task to the captain.
set -euo pipefail
source "$(dirname "$0")/_lib.sh"

id="${1:?usage: auto-approve.sh <task-id> <risk> [--local]}"
risk="${2:-}"
mode="${3:-}"

# Soft refusal: not an error in the task, just "not eligible for auto-merge — a human
# must approve it". Exit 2 so the firstmate can distinguish this from a hard failure.
defer() { echo "AUTO-MERGE DECLINED for $id: $* — route to the captain (approve.sh)." >&2; exit 2; }

[ "$(helm_kit_get auto_merge enabled)" = "true" ] || defer "auto-merge is disabled (auto_merge.enabled is not true in .helm-kit.json)"
[ "$risk" = "low" ] || defer "risk tier '${risk:-unset}' is not 'low'"

f="$(find_task "$id")"
[ -n "$f" ] || die "unknown task: $id"
[ "$(fm "$f" status)" = "in-review" ] || die "cannot auto-approve: $id has status '$(fm "$f" status)' (expected in-review)"
feat="$(task_feature "$f")"
featdir="$(task_feature_dir "$f")"
branch="$(task_branch "$f")"
git -C "$ROOT" rev-parse --verify -q "$branch" >/dev/null || die "branch $branch not found"

# A feature merges as one PR: every in-review sibling finalizes together.
done_ids="$id"
if [ -n "$feat" ]; then
  done_ids="$(feature_ids_in "$featdir" in-review)"; done_ids="${done_ids% }"
fi

# The hard guard: never auto-merge a diff that touches the control plane or a
# high-blast-radius path, regardless of the risk tier passed in.
base="$(task_base "$f")"
if [ "$base" != "$MAIN_BRANCH" ]; then
  [ "$base" = "$RELEASE" ] || defer "$base is not the open release"
  ! task_held "$f" || defer "the captain moved this out of $RELEASE"
  fetch_base "$base"
fi
denied="$(denied_paths "$branch" "$(base_ref "$base")")"
if [ -n "$denied" ]; then
  defer "diff touches protected paths (control-plane or high-blast-radius):
$(printf '%s\n' "$denied" | sed 's/^/      /')"
fi

# Prove it: run the project's check on exactly what will be merged. The check itself lives in
# .claude/, which is protected above, so the branch cannot have weakened it.
wt="$(task_wt "$f")"
check="$wt/.claude/skills/verify/run"
[ -d "$wt" ] || defer "its worktree is gone"
[ -x "$check" ] || defer "this project has no automatic check yet (.claude/skills/verify/run)"
clean() { [ -z "$(git -C "$wt" status --porcelain)" ]; }
clean || defer "the worktree has uncommitted changes"
if ! git -C "$wt" merge -q --no-edit "$(base_ref "$base")"; then
  git -C "$wt" merge --abort 2>/dev/null || true
  defer "it conflicts with $base"
fi
head="$(git -C "$wt" rev-parse HEAD)"
echo "Running the project's check on ${head:0:9}..."
(cd "$wt" && perl -e 'alarm shift; exec @ARGV or die' 1800 "$check") || defer "the project's check failed"
[ "$(git -C "$wt" rev-parse HEAD)" = "$head" ] && clean || defer "the check changed files in the worktree"

# Merge. GitHub mode merges the PR via gh; local mode merges the branch directly.
if [ "$mode" != "--local" ] && has_origin; then
  has_gh || defer "no gh CLI available to merge the PR — approve it manually"
  pr_base="$(cd "$ROOT" && gh pr view "$branch" --json baseRefName -q .baseRefName 2>/dev/null || true)"
  [ "$pr_base" = "$base" ] || defer "its PR goes into '${pr_base:-unknown}', not $base"
  git -C "$wt" push -q origin "$branch" || defer "could not push $branch"
  # A project with GitHub CI must be green too. Runs still in progress go to the captain.
  ci="$(cd "$ROOT" && gh pr view "$branch" --json statusCheckRollup \
    -q '[.statusCheckRollup[] | (.conclusion // .state // "PENDING")] | map(select(. != "SUCCESS" and . != "NEUTRAL" and . != "SKIPPED")) | length')" \
    || defer "could not read GitHub checks"
  [ "$ci" = "0" ] || defer "GitHub checks are failing or not finished"
  ( cd "$ROOT" && gh pr merge "$branch" --squash --match-head-commit "$head" ) || defer "gh pr merge failed (branch protection? no open PR?) — approve manually"
  if [ "$base" = "$MAIN_BRANCH" ]; then sync_main; else fetch_base "$base"; refresh_release_worktree "$base"; fi
elif [ "$base" != "$MAIN_BRANCH" ]; then
  ! has_origin || defer "--local does not work for release $base when there is a remote"
  merge_into_release "$base" "$branch" "Merge $branch: $(fm "$f" title)" || defer "could not merge into $base"
else
  [ "$(git -C "$ROOT" branch --show-current)" = "$MAIN_BRANCH" ] || die "main checkout must be on $MAIN_BRANCH"
  git -C "$ROOT" merge --no-ff "$branch" -m "Merge $branch: $(fm "$f" title)"
fi

# Supervision trail: one committed line per auto-merge so the captain can audit
# everything that merged without them. Lives under tasks/ so board_commit snapshots it.
merge_sha="$(git -C "$ROOT" rev-parse --short "$(base_ref "$base")")"
printf '%s\t%s\trisk=%s\t%s\t%s\n' "$(now)" "$done_ids" "$risk" "$merge_sha" "$(fm "$f" title)" >> "$TASKS_DIR/auto-merge.log"

# Flip status → done, tear down the worktree/branch, snapshot the board (+ the log).
to=done; [ "$base" = "$MAIN_BRANCH" ] || to="in-release ($base)"
finalize_done "$id" "$f" "$branch" "[board] $done_ids auto-merged (risk=$risk) → $to"
if [ "$base" = "$MAIN_BRANCH" ]; then
  sync_release || echo "WARNING: release $RELEASE does not have this yet — run $TASKS_DIR/sync-release.sh" >&2
fi

echo "AUTO-MERGED $done_ids → $to (risk=$risk). Logged to tasks/auto-merge.log."
echo "Dependent tasks may now be unblocked (./next.sh)."
