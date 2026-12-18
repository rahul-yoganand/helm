#!/usr/bin/env bash
# Copy what is new on main into the open release.  Usage: ./sync-release.sh
#
# approve.sh does this by itself after an urgent fix; run it by hand when main changed some
# other way, or after that automatic copy reported a conflict. Safe to run at any time.
set -euo pipefail
source "$(dirname "$0")/_lib.sh"

[ -n "$RELEASE" ] || die "no release is open"
sync_release || die "$RELEASE was not updated"
echo "$RELEASE has everything that is on $MAIN_BRANCH."
