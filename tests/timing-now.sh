#!/usr/bin/env bash
# Exercise the millisecond clock of the timing actions, timing_now_ms and the
# sampler's own copy: against a fake date that answers like uutils 0.9 to 0.12
# (a width on %N loses the fraction's leading zeros) and one that answers like
# BSD (no %N at all), and against the date of this machine, whose milliseconds
# must never run backwards.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

root="$RUNNER_TEMP/timing-now"
rm -rf "$root"
mkdir -p "$root/uutils" "$root/bsd"
actions="$GITHUB_WORKSPACE/.github/actions"
# shellcheck source=../.github/actions/_lib/timing.sh disable=SC1091
source "$actions/_lib/timing.sh"
fail() {
  echo "::error::$1"
  exit 1
}

# 41.031 s past the minute, as three dates print it.
cat >"$root/uutils/date" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
  +%s) echo 1798914581 ;;
  +%s.%N) echo 1798914581.031000000 ;;
  +%s%N) echo 1798914581031000000 ;;
  +%s%3N) echo 1798914581310 ;;
  *) exit 1 ;;
esac
FAKE
cat >"$root/bsd/date" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
  +%s) echo 1798914581 ;;
  +%s.%N) echo 1798914581.N ;;
  +%s%N) echo 1798914581N ;;
  +%s%3N) echo 17989145813N ;;
  *) exit 1 ;;
esac
FAKE
chmod +x "$root/uutils/date" "$root/bsd/date"

got="$(PATH="$root/uutils:$PATH" timing_now_ms)"
[ "$got" = 1798914581031 ] || fail "with a date that loses leading zeros under a width, 41.031 s reads as $got"
got="$(PATH="$root/bsd:$PATH" timing_now_ms)"
[ "$got" = 1798914581000 ] || fail "with a date without nanoseconds, the clock is $got and not whole seconds"

# The sampler keeps its own copy of the clock; its first column is the tick.
samples="$root/samples.tsv"
PATH="$root/uutils:$PATH" bash "$actions/timing-start/sampler.sh" "$samples" 0.1 "$root/sampler.pid" &
sampler=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [ -s "$samples" ] && break
  sleep 0.1
done
kill "$sampler" 2>/dev/null || true
wait "$sampler" 2>/dev/null || true
[ "$(head -n 1 "$samples" | cut -f1)" = 1798914581031 ] || fail "the sampler's tick reads $(head -n 1 "$samples" | cut -f1)"

# This machine's date, for a little over a second: thirteen digits, never backwards.
last=0
until=$(($(date +%s) + 2))
while [ "$(date +%s)" -lt "$until" ]; do
  now="$(timing_now_ms)"
  [ "${#now}" -eq 13 ] || fail "timing_now_ms answered $now"
  [ "$now" -ge "$last" ] || fail "timing_now_ms ran backwards, from $last to $now"
  last="$now"
done
echo "✓ milliseconds come from the full nanoseconds, whole seconds where there are none, and the clock does not run backwards"
