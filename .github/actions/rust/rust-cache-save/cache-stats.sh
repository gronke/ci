#!/usr/bin/env bash
# Record what the prune removed, into the step summary and as notes for the
# timing report's Cache section. Inputs arrive as env vars from action.yml:
#   TARGET_DIR                        pruned target directory
#   RUST_CI_TARGET_BYTES_BEFORE_PRUNE size right before the prune, from prune-target.sh
#   RUST_CI_TARGET_BYTES_IN           size after the restore, from rust-cache; the
#                                     fallback, and a lower bound once a build grew the tree
#
# The prune ratio is the number that says whether the saved cache is mostly
# dependency artifacts (its purpose) or mostly workspace-member objects that
# every consumer then restores and immediately overwrites.
set -euo pipefail

# shellcheck source=../../_lib/timing.sh disable=SC1091
source "$GITHUB_ACTION_PATH/../../_lib/timing.sh"

[ -d "$TARGET_DIR" ] || exit 0

after="$(du -sb "$TARGET_DIR" 2>/dev/null | cut -f1 || true)"
case "$after" in
  '' | *[!0-9]*)
    after_kb="$(du -sk "$TARGET_DIR" 2>/dev/null | awk '{print $1}' || true)"
    case "$after_kb" in '' | *[!0-9]*) exit 0 ;; *) after=$(( after_kb * 1024 )) ;; esac
    ;;
esac
[ -n "$after" ] || exit 0
timing_note "cache.target.pruned" "$(timing_bytes "$after")"

before="${RUST_CI_TARGET_BYTES_BEFORE_PRUNE:-${RUST_CI_TARGET_BYTES_IN:-0}}"
case "$before" in '' | *[!0-9]*) before=0 ;; esac
if [ "$before" -gt 0 ] && [ "$after" -le "$before" ]; then
  timing_note "cache.target.prune_removed" \
    "$(timing_bytes "$(( before - after ))") of $(timing_bytes "$before") ($(( 100 - after * 100 / before ))%)"
fi

timing_summary "Cache save"

# See the note in rust-cache/cache-stats.sh: never end on a conditional.
exit 0
