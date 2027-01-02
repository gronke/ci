#!/usr/bin/env bash
# Record what the restore actually delivered, into the step summary and as
# notes for the timing report's Cache section. Inputs arrive as env vars from
# action.yml:
#   TARGET_DIR   restored target directory ("" when cache-target is off)
#   TARGET_HIT   actions/cache "cache-hit": "true" on an exact key match
#   TARGET_KEY   the exact key the restore asked for
#   TARGET_LOCAL "true" under local-target: nothing was restored
#   REGISTRY_DIRS newline-separated registry paths
#   REGISTRY_CACHED "false" when cache-registry skipped the entry
#
# The distinction this exists to make: a cache that restores but whose
# artifacts are not reusable reports success at every step, every suite still
# passes, and the job is simply minutes more expensive with nothing saying so.
# The size and the hit kind together are what separate "cold" from "warm but
# stale", which a build log alone cannot.
set -euo pipefail

# shellcheck source=../../_lib/timing.sh disable=SC1091
source "$GITHUB_ACTION_PATH/../../_lib/timing.sh"

# Portable directory byte count: GNU du supports -b; BSD/macOS du uses -sk.
_dir_bytes() {
  local b=""
  b="$(du -sb "$1" 2>/dev/null | cut -f1)" || true
  case "$b" in
    '' | *[!0-9]*)
      local kb=""
      kb="$(du -sk "$1" 2>/dev/null | awk '{print $1}')" || true
      case "$kb" in
        '' | *[!0-9]*) return 1 ;;
        *) b=$(( kb * 1024 )) ;;
      esac
      ;;
  esac
  printf '%s\n' "$b"
}

# An exact hit and a restore-key fallback are both "restored" to actions/cache
# but mean opposite things for a build: the fallback carries another
# generation's artifacts, which cargo may or may not accept.
if [ -n "$TARGET_DIR" ]; then
  # shellcheck disable=SC2153  # TARGET_HIT arrives from action.yml's env block
  if [ "${TARGET_LOCAL:-}" = "true" ]; then
    if [ "${TARGET_LOCAL_WARM:-}" = "true" ] || { [ -z "${TARGET_LOCAL_WARM:-}" ] && [ -d "$TARGET_DIR" ] && [ -n "$(ls -A "$TARGET_DIR" 2>/dev/null)" ]; }; then
      timing_note "cache.target" "local (kept on the runner)"
    else
      timing_note "cache.target" "local, cold"
    fi
  elif [ "$TARGET_HIT" = "true" ]; then
    timing_note "cache.target" "exact hit"
  elif [ -d "$TARGET_DIR" ]; then
    timing_note "cache.target" "restore-key fallback (another generation)"
  else
    timing_note "cache.target" "miss"
  fi
  # No key under local-target; reporting one would imply a lookup that never happened.
  [ "${TARGET_LOCAL:-}" = "true" ] || timing_note "cache.target.key" "$TARGET_KEY"
  if [ -d "$TARGET_DIR" ]; then
    bytes="$(_dir_bytes "$TARGET_DIR" 2>/dev/null || true)"
    if [ -n "$bytes" ]; then
      timing_note "cache.target.restored" "$(timing_bytes "$bytes")"
    fi
    # Handed to rust-cache-save as a fallback when pre-prune size is absent.
    echo "RUST_CI_TARGET_BYTES_IN=${bytes:-0}" >> "$GITHUB_ENV"
  fi
fi

if [ "${REGISTRY_CACHED:-true}" = "false" ]; then
  if [ "${REGISTRY_SKIP_REASON:-mirror}" = "input" ]; then
    timing_note "cache.registry" "skipped by input"
  else
    timing_note "cache.registry" "skipped (crates mirror in the job environment)"
  fi
fi
reg=0
while IFS= read -r d; do
  [ -n "$d" ] || continue
  [ -d "$d" ] || continue
  n="$(_dir_bytes "$d" 2>/dev/null || echo 0)"
  reg=$(( reg + ${n:-0} ))
done <<< "$REGISTRY_DIRS"
if [ "$reg" -gt 0 ]; then
  timing_note "cache.registry.restored" "$(timing_bytes "$reg")"
fi

timing_summary "Cache restore"

# An explicit success: a trailing `[ ... ] && cmd` whose test is false leaves the
# script's exit status at 1, which fails the step even under `set -e` (the -e
# exemption for AND-OR lists does not change the script's final status). That is
# exactly what happened when a job restored no registry directories, so nothing
# here may end on a conditional.
exit 0
