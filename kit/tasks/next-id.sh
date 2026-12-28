#!/usr/bin/env bash
# Print the next free task id.  Usage: ./next-id.sh
#
# Looks at every local and remote branch, not just the files here: two branches that each
# pick "the next number" from their own files end up with the same id.
set -euo pipefail
source "$(dirname "$0")/_lib.sh"

if has_origin; then git -C "$ROOT" fetch -q origin || echo "NOTE: origin not reachable; using known branches" >&2; fi
last="$( {
  all_task_files
  git -C "$ROOT" for-each-ref --format='%(refname)' refs/heads refs/remotes \
    | while read -r r; do git -C "$ROOT" ls-tree -r --name-only "$r" -- tasks 2>/dev/null || true; done
} | sed -nE 's#.*/T-0*([0-9]+)\.md$#\1#p' | sort -n | tail -1)"
printf 'T-%03d\n' "$(( ${last:-0} + 1 ))"
