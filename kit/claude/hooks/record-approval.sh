#!/usr/bin/env bash
# UserPromptSubmit hook: turns the captain's own message "approve T-123" into a one-time pass
# that tasks/approve.sh needs before it merges for Claude. The pass is pinned to the commit
# under review, so work added afterwards is not covered. Any other message is ignored: the
# whole message must be the approval, so "should I approve T-123?" does nothing.
set -euo pipefail
command -v python3 >/dev/null 2>&1 || exit 0
ids="$(python3 -c '
import json, re, sys
p = json.load(sys.stdin).get("prompt", "").strip()
if re.fullmatch(r"(?i)approved?\s+T-\d+((\s*,\s*|\s+and\s+|\s+)T-\d+)*\s*[.!]*", p):
    print(" ".join(dict.fromkeys(x.upper() for x in re.findall(r"(?i)T-\d+", p))))
' 2>/dev/null || true)"
[ -n "$ids" ] || exit 0
source "${CLAUDE_PROJECT_DIR:-.}/tasks/_lib.sh"

ok=""; bad=""
for id in $ids; do
  f="$(find_task "$id")"
  if [ -n "$f" ] && [ "$(fm "$f" status)" = "in-review" ] \
     && sha="$(git -C "$ROOT" rev-parse --verify -q "$(task_branch "$f")")"; then
    mkdir -p "$APPROVALS"
    printf '%s %s\n' "$sha" "$(date +%s)" > "$APPROVALS/$id"
    ok="$ok$id "
  else
    bad="$bad$id "
  fi
done
[ -z "$ok" ] || echo "The captain approved: ${ok}. For each, run tasks/approve.sh <id> --merge now, then report the result in one line."
[ -z "$bad" ] || echo "Not waiting for review, so nothing was approved: ${bad}. Tell the captain."
exit 0
