# Shared helpers for the task board. Sourced by the board scripts — not executable.
#
# Design notes:
# - A task is ONE file (tasks/phase-N/T-XXX.md) that never moves. Its `status:`
#   frontmatter field is the single source of truth and is edited in place.
# - Claim atomicity comes from git: creating branch task/<id> is an atomic ref
#   operation, so two concurrent claimers get exactly one winner.
# - Every claimed task gets its own worktree (.worktrees/<id>), so independent
#   tasks can be worked on in parallel without touching each other's files.

# Resolve the MAIN checkout even when a script is invoked from inside a task
# worktree (worktree's --git-common-dir points at <main-root>/.git).
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_common="$(git -C "$_here" rev-parse --path-format=absolute --git-common-dir)"
ROOT="$(dirname "$_common")"
TASKS_DIR="$ROOT/tasks"
WORKTREES="$ROOT/.worktrees"
APPROVALS="$_common/helm-approvals"   # one-time passes written by the record-approval hook
MAIN_BRANCH="$(git -C "$ROOT" branch --show-current)"
[ -n "$MAIN_BRANCH" ] || MAIN_BRANCH=main

die() { echo "ERROR: $*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# --- Releases ----------------------------------------------------------------
# releases.json (repo root, on main, written by `helm release` and the dashboard) names the
# open release. Features then branch from the release branch and their PRs go back into it;
# the board itself stays on main. No such file, or no open release: everything uses main.
RELEASE="" HELD=""
if [ -f "$ROOT/releases.json" ]; then
  _rel="$(python3 - "$ROOT" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
doc = json.loads((root / "releases.json").read_text())
cur = doc.get("current") or ""
print(cur)
print(doc["main"])
# Work the owner put in another release, or in Later: by feature id and by its task ids.
held = {k for k, v in doc.get("plan", {}).items() if cur and v != cur}
try:
    entries = json.loads((root / "features.json").read_text())["features"]
except (OSError, ValueError, KeyError):
    entries = []
print(" ".join(sorted(held | {t for e in entries if e["id"] in held for t in e.get("tasks", [])})))
PY
)" || die "cannot read releases.json (python3 is needed)"
  RELEASE="$(printf '%s\n' "$_rel" | sed -n 1p)"
  _main="$(printf '%s\n' "$_rel" | sed -n 2p)"
  HELD="$(printf '%s\n' "$_rel" | sed -n 3p)"
  if [ -n "$RELEASE" ] && [ "$MAIN_BRANCH" != "$_main" ]; then
    die "the main checkout is on '$MAIN_BRANCH' but the board lives on '$_main'. Run: git -C $ROOT switch $_main   (test the release in its own worktree: helm release status $ROOT)"
  fi
fi

# Branch a claimed task goes back into: its release (release: frontmatter, set by claim.sh),
# or main. Work claimed before the release was opened has no such field and stays on main.
task_base() { local r; r="$(fm "$1" release)"; case "$r" in ""|main) echo "$MAIN_BRANCH" ;; *) echo "$r" ;; esac; }

# Ref to compare and merge with. The release branch is only ever moved by merged PRs, so
# origin has the truth; refs are spelled out because a release's tag has the same name.
base_ref() {
  if [ "$1" = "$MAIN_BRANCH" ]; then echo "$1"
  elif has_origin; then echo "refs/remotes/origin/$1"
  else echo "refs/heads/$1"; fi
}

# Refresh the release branch from origin (no-op for main and without a remote).
fetch_base() {
  [ "$1" != "$MAIN_BRANCH" ] && has_origin || return 0
  git -C "$ROOT" fetch -q origin "+refs/heads/$1:refs/remotes/origin/$1" \
    || die "cannot fetch release branch $1 from origin"
}

# True when the owner put this task's feature in another release or in Later.
task_held() {
  local k
  for k in $HELD; do
    [ "$k" = "$(basename "$1" .md)" ] || [ "$k" = "$(task_feature "$1")" ] || continue
    return 0
  done
  return 1
}

# Worktree that has branch <b> checked out, or "".
worktree_of() {
  git -C "$ROOT" worktree list --porcelain \
    | awk -v b="branch refs/heads/$1" '/^worktree /{w=substr($0,10)} $0==b{print w; exit}'
}

# Bring the owner's release worktree up to the release branch. Never forces anything.
refresh_release_worktree() {
  local wt; wt="$(worktree_of "$1")"
  [ -n "$wt" ] && has_origin || return 0
  git -C "$wt" merge -q --ff-only "$(base_ref "$1")" \
    || echo "NOTE: $wt was not updated (it has local changes). Update it before testing $1." >&2
}

# Merge <ref> into release <r> without touching any checkout: the merge is made in a
# temporary worktree. Usage: merge_into_release <r> <ref> <message>
merge_into_release() {
  local r="$1" ref="$2" msg="$3" base tmp sha wt
  fetch_base "$r"; base="$(base_ref "$r")"
  git -C "$ROOT" merge-base --is-ancestor "$ref" "$base" && return 0
  tmp="$(mktemp -d)/merge"
  git -C "$ROOT" worktree add -q --detach "$tmp" "$base" || return 1
  if ! git -C "$tmp" merge -q --no-ff -m "$msg" "$ref" >/dev/null; then
    echo "MERGE CONFLICT merging $ref into $r:" >&2
    git -C "$tmp" diff --name-only --diff-filter=U | sed 's/^/  /' >&2
    git -C "$ROOT" worktree remove --force "$tmp"
    echo "Merge $ref into $r by hand (on a branch with a PR into $r), then re-run." >&2
    return 1
  fi
  sha="$(git -C "$tmp" rev-parse HEAD)"
  git -C "$ROOT" worktree remove --force "$tmp"
  if has_origin; then
    git -C "$ROOT" push -q origin "$sha:refs/heads/$r" || return 1  # refused if it moved meanwhile
    fetch_base "$r"; refresh_release_worktree "$r"
  else
    wt="$(worktree_of "$r")"
    if [ -n "$wt" ]; then git -C "$wt" merge -q --ff-only "$sha" || return 1
    else git -C "$ROOT" branch -q -f "$r" "$sha"; fi
  fi
}

# Copy what is on main (an urgent fix) into the open release, so the release is tested with
# it and publishing cannot undo it.
sync_release() {
  [ -n "$RELEASE" ] || return 0
  local src="$MAIN_BRANCH"
  if has_origin; then
    git -C "$ROOT" fetch -q origin "+refs/heads/$MAIN_BRANCH:refs/remotes/origin/$MAIN_BRANCH" || return 1
    src="refs/remotes/origin/$MAIN_BRANCH"
  fi
  # Subshell: callers report a failure here and carry on, so a die must not end them.
  ( merge_into_release "$RELEASE" "$src" "Merge $MAIN_BRANCH into $RELEASE" )
}

# Read a frontmatter field: fm <file> <key>. Drops the template's trailing comments, which are
# set off by two or more spaces (so "Fix issue #3" stays whole).
fm() { grep -m1 "^$2:" "$1" 2>/dev/null | sed -E "s/[[:space:]]{2,}#.*$//; s/^$2:[[:space:]]*//" || true; }

# Portable in-place sed (works with both GNU and BSD sed).
sed_i() { local f="$1"; shift; local t; t="$(mktemp)"; sed "$@" "$f" >"$t" && mv "$t" "$f"; }

# Set the release: field, adding it under status: in task files that don't have one.
set_release() {
  sed_i "$1" -e '/^release:/d'
  local t; t="$(mktemp)"
  awk -v r="$2" '{print} /^status:/ && !d {if (r != "") print "release: " r; d=1}' "$1" >"$t" && mv "$t" "$1"
}

# Locate a task file by id, searching each phase dir recursively (a task lives
# in phase-N/<feature-slug>/; directly in phase-N/ is legacy-standalone only —
# every NEW task belongs to a feature folder).
find_task() { find "$TASKS_DIR"/phase-* -name "$1.md" 2>/dev/null | head -1 || true; }

# Every task file across every phase, one path per line, stable order.
all_task_files() { find "$TASKS_DIR"/phase-* -name 'T-*.md' 2>/dev/null | sort; }

# Claude model a task should run on (model: frontmatter). Tasks created before
# model routing existed have no field — default to sonnet, the standard tier.
task_model() { local m; m=$(fm "$1" model); echo "${m:-sonnet}"; }

# --- Feature grouping --------------------------------------------------------
# Feature grouping is STRUCTURAL, not a frontmatter tag: a task placed at
# tasks/phase-N/<feature-slug>/T-XXX.md belongs to feature <feature-slug>; a
# task placed directly at tasks/phase-N/T-XXX.md is standalone (legacy only —
# new tasks always live in a feature folder). Tasks in the
# same feature folder are ONE unit of review: up to 3 crew agents
# (firstmate-coordinated) work them in a shared worktree on branch
# feat/<slug> and they ship together as ONE PR.

# Directory holding a feature's task files, or "" if the task is standalone
# (i.e. its parent directory IS a phase-N/ folder, not a feature subfolder).
task_feature_dir() {
  local dir; dir="$(cd "$(dirname "$1")" && pwd)"
  case "$(basename "$dir")" in
    phase-*) echo "" ;;
    *) echo "$dir" ;;
  esac
}

# Feature slug (= folder name) for a task, or "" if standalone.
task_feature() {
  local dir; dir="$(task_feature_dir "$1")"
  [ -n "$dir" ] && basename "$dir" || echo ""
}

# Branch a task's work lives on: feat/<slug> for feature tasks, task/<id> otherwise.
task_branch() {
  local s; s="$(task_feature "$1")"
  if [ -n "$s" ]; then echo "feat/$s"; else echo "task/$(basename "$1" .md)"; fi
}

# Worktree a task is worked in: shared .worktrees/feat-<slug> for feature tasks.
task_wt() {
  local s; s="$(task_feature "$1")"
  if [ -n "$s" ]; then echo "$WORKTREES/feat-$s"; else echo "$WORKTREES/$(basename "$1" .md)"; fi
}

# All task files in a feature's folder (any status), one path per line.
# Usage: feature_files <feature-dir>  (from task_feature_dir; "" -> nothing).
feature_files() {
  local dir="$1"
  [ -n "$dir" ] || return 0
  find "$dir" -maxdepth 1 -name 'T-*.md' 2>/dev/null | sort
}

# Distinct agents currently working a feature (owners of claimed, not-done
# tasks), one per line. Used to enforce the per-feature crew cap in claim.sh.
feature_owners() {
  local dir="$1" sf
  for sf in $(feature_files "$dir"); do
    case "$(fm "$sf" status)" in backlog|in-release|done) continue ;; esac
    fm "$sf" owner
  done | sort -u | grep -v '^$' || true
}

# Space-separated ids of a feature's tasks currently in <status>.
feature_ids_in() {
  local dir="$1" st="$2" sf
  for sf in $(feature_files "$dir"); do
    [ "$(fm "$sf" status)" = "$st" ] && printf '%s ' "$(basename "$sf" .md)"
  done
  return 0
}

# All depends_on tasks must have status: done — EXCEPT deps inside the same
# feature: those are worked in the shared feature worktree under the
# firstmate's sequencing, so an in-progress same-feature dep does not block
# claiming the next task (it must at least be claimed, i.e. not backlog —
# the firstmate spawns dependent tasks only after their deps are implemented).
# A dep that is merged into release R also counts, for work going into R.
# Usage: deps_done <file> [release the work goes into; default: the open one]
deps_done() {
  local deps d df myfeat rel="${2-$RELEASE}"
  myfeat="$(task_feature "$1")"
  deps=$(fm "$1" depends_on | tr -d '[]' | tr ',' ' ')
  for d in $deps; do
    d=$(echo "$d" | xargs); [ -z "$d" ] && continue
    df=$(find_task "$d"); [ -n "$df" ] || return 1
    case "$(fm "$df" status)" in
      done) continue ;;
      in-release) [ "$(fm "$df" release)" = "$rel" ] && continue; return 1 ;;
    esac
    if [ -n "$myfeat" ] && [ "$(task_feature "$df")" = "$myfeat" ] \
       && [ "$(fm "$df" status)" != "backlog" ]; then
      continue
    fi
    return 1
  done
  return 0
}

has_origin() { git -C "$ROOT" remote get-url origin >/dev/null 2>&1; }
has_gh() { command -v gh >/dev/null 2>&1; }

# Portable cross-process mutex: `mkdir` is atomic on every POSIX filesystem,
# so "the lock" is just "which process's mkdir won". Deliberately not `flock`
# — macOS ships no flock(1), and this needs zero extra dependencies.
_board_lock() {
  local lockdir="$ROOT/.git/board.lock" tries=0
  until mkdir "$lockdir" 2>/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -le 100 ] || die "board lock held >10s (stale $lockdir from a crashed session?) — if no claim/submit/approve/reject is running, remove it: rmdir $lockdir"
    sleep 0.1
  done
}
_board_unlock() { rmdir "$ROOT/.git/board.lock" 2>/dev/null || true; }

# Durably record a board status change: commit the tasks/ edit on the MAIN
# checkout.  Usage: board_commit "<message>"
#
# WHY this must commit (not just leave a working-tree edit): status: lives in
# the task file. If a claim/submit only `sed`s the file without committing, the
# change is an uncommitted local edit — any `git reset`, `git checkout .`, or
# `git stash` in the main checkout silently reverts it, un-claiming the task so
# another session re-claims it. Committing makes the status the single durable
# source of truth every session reads. Only tasks/ is staged, so unrelated
# working-tree changes are never swept into the board commit.
#
# WHY the lock: claim/submit/approve/reject run concurrently by design (that's
# the whole point of parallel crew). Two concurrent `git commit` calls race on
# .git/index.lock — one loses. The old code masked that with a trailing
# `|| true`, which silently discarded the status edit while the caller still
# printed success. Serializing here (not a bigger redesign) keeps the fix
# small: only mkdir/rmdir are added, everything else behaves identically.
board_commit() {
  _board_lock
  trap _board_unlock EXIT
  git -C "$ROOT" add "$TASKS_DIR"
  if ! git -C "$ROOT" diff --cached --quiet -- "$TASKS_DIR"; then
    git -C "$ROOT" commit -q -m "$1" || die "board commit failed: $1"
  fi
  _board_unlock
  trap - EXIT
}

# Bring a merged PR into the local MAIN_BRANCH. Board commits are local and usually not pushed,
# so main has often diverged from origin and a fast-forward would fail; merge instead.
sync_main() {
  git -C "$ROOT" fetch -q origin || die "could not reach origin"
  git -C "$ROOT" merge -q --ff-only "origin/$MAIN_BRANCH" 2>/dev/null && return 0
  git -C "$ROOT" merge -q --no-edit "origin/$MAIN_BRANCH" >/dev/null 2>&1 && return 0
  # The PR carries an older copy of the task files. The local board is the current one, so keep
  # it when that is all that conflicts. Anything else needs a person.
  local clashes
  clashes="$(git -C "$ROOT" diff --name-only --diff-filter=U)"
  if [ -n "$clashes" ] && ! printf '%s\n' "$clashes" | grep -qv '^tasks/' \
     && git -C "$ROOT" checkout -q --ours -- tasks/ 2>/dev/null \
     && git -C "$ROOT" add tasks/ && git -C "$ROOT" commit -q --no-edit; then
    return 0
  fi
  git -C "$ROOT" merge --abort 2>/dev/null || true
  die "the PR is merged on GitHub, but local $MAIN_BRANCH could not take it in. Nothing was changed locally. Fix this, then re-run: ${clashes:-uncommitted changes in the main checkout}"
}

# Approval check for merges run by Claude (Claude Code sets CLAUDECODE). A person running the
# script in a terminal or from the dashboard is the approval and needs no pass.
# Usage: require_approval <id> <commit>
require_approval() {
  [ -n "${CLAUDECODE:-}" ] || return 0
  local pass="$APPROVALS/$1" sha at
  [ -f "$pass" ] || die "no approval from the captain for $1. Ask them to reply exactly: approve $1"
  read -r sha at < "$pass"
  [ $(( $(date +%s) - at )) -le 3600 ] || { rm -f "$pass"; die "the approval for $1 is over an hour old. Ask the captain again."; }
  [ "$sha" = "$2" ] || { rm -f "$pass"; die "$1 changed after the captain approved it. Show them the new changes and ask again."; }
}

# --- Finalize + auto-merge helpers -----------------------------------------
# Shared by approve.sh (captain) and auto-approve.sh (firstmate, low-risk only).

# Mark a task finished, tear down its worktree + branch, and snapshot the board: `done` when
# it went into main, `in-release` when it went into a release that is not published yet.
# Assumes the branch has already been merged into the task's base by the caller.
# Feature-aware: for a feature task, EVERY in-review sibling shipped in the same
# PR, so all of them flip to done together and the shared worktree goes with them.
# Usage: finalize_done <id> <task-file> <branch> <board-message>
finalize_done() {
  local id="$1" f="$2" branch="$3" msg="$4" wt sf featdir st=done
  [ "$(task_base "$f")" = "$MAIN_BRANCH" ] || st=in-release
  wt="$(task_wt "$f")"
  featdir="$(task_feature_dir "$f")"
  local files="$f"
  if [ -n "$featdir" ]; then
    files=""
    for sf in $(feature_files "$featdir"); do
      [ "$(fm "$sf" status)" = "in-review" ] && files="$files $sf"
    done
  fi
  for sf in $files; do
    sed_i "$sf" \
      -e "s/^status:.*/status: $st/" \
      -e "s/^approved_at:.*/approved_at: $(now)/"
  done
  # Force-delete is safe: the work is merged. Cleanup failures never fail the finalize.
  git -C "$ROOT" worktree remove "$wt" 2>/dev/null || git -C "$ROOT" worktree remove --force "$wt" 2>/dev/null || true
  git -C "$ROOT" branch -D "$branch" >/dev/null 2>&1 || true
  has_origin && git -C "$ROOT" push origin --delete "$branch" 2>/dev/null || true
  board_commit "$msg"
}

# Read a value from .helm-kit.json. Looks under the inlined `preset` block first,
# then the manifest root. Prints "true"/"false" for booleans, newline-joined items
# for lists, the raw value otherwise, or nothing if absent. Usage:
#   helm_kit_get <section> <key>   e.g. helm_kit_get auto_merge enabled
helm_kit_get() {
  local manifest="$ROOT/.helm-kit.json"
  [ -f "$manifest" ] || return 0
  command -v python3 >/dev/null 2>&1 || return 0
  python3 - "$manifest" "$1" "$2" <<'PY' 2>/dev/null || true
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
sec, key = sys.argv[2], sys.argv[3]
node = None
for base in (d.get("preset", {}), d):
    if isinstance(base, dict) and isinstance(base.get(sec), dict) and key in base[sec]:
        node = base[sec][key]
        break
if node is None:
    sys.exit(0)
if isinstance(node, bool):
    print("true" if node else "false")
elif isinstance(node, list):
    print("\n".join(str(x) for x in node))
else:
    print(node)
PY
}

# True if <file> matches <glob>. A glob ending in "/" is a directory prefix;
# otherwise it matches the exact path or any path beginning with it.
_glob_match() {
  local f="$1" g="$2"
  case "$g" in
    */) case "$f" in "$g"*) return 0 ;; esac ;;
    *)  [ "$f" = "$g" ] && return 0; case "$f" in "$g"*) return 0 ;; esac ;;
  esac
  return 1
}

# Print any files in the diff (merge-base(base,branch)..branch) that fall in a
# NEVER-auto-merge deny-list. Empty output => the diff is clear to auto-merge.
# Two lists: the universal CONTROL PLANE (hardcoded here so it cannot be softened
# per-project) and the project's high-blast-radius globs from .helm-kit.json's
# auto_merge.deny_globs. Usage: denied_paths <branch> [base ref]
denied_paths() {
  local branch="$1" into="${2:-$MAIN_BRANCH}" base files f g
  base="$(git -C "$ROOT" merge-base "$into" "$branch" 2>/dev/null || echo "$into")"
  files="$(git -C "$ROOT" diff --name-only "$base".."$branch" 2>/dev/null || true)"
  [ -n "$files" ] || return 0
  # Control plane: the workflow's own machinery. Editing any of it — the scripts,
  # the reviewer/firstmate/crew instructions, the hooks, the kit manifest — always
  # goes to the captain, so Claude can never rewrite the rules via an auto-merge.
  local control="tasks/
.claude/
CLAUDE.md
AGENTS.md
.helm-kit.json
releases.json"
  local project; project="$(helm_kit_get auto_merge deny_globs)"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    while IFS= read -r g; do
      [ -n "$g" ] || continue
      _glob_match "$f" "$g" && { echo "$f"; break; }
    done <<EOF
$control
$project
EOF
  done <<EOF
$files
EOF
  return 0  # the trailing `read` hits EOF (status 1); callers use `set -e`, so normalize.
}
