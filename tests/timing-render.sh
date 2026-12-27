#!/usr/bin/env bash
# Exercise timing-start and timing-report without a job: an invalid
# sample-interval starts no sampler, a stage sampled at 0% CPU keeps its cells,
# an invalid columns value falls back to the input's default width, and a pipe
# is escaped in a stage name (read from a fake Actions API), in a cache note
# and in a summary row.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

root="$RUNNER_TEMP/timing-render"
rm -rf "$root"
mkdir -p "$root/bin"
actions="$GITHUB_WORKSPACE/.github/actions"
fail() {
  echo "::error::$1"
  exit 1
}

GITHUB_ACTION_PATH="$actions/timing-start" RUNNER_TEMP="$root/start" SAMPLE_INTERVAL="-1" GITHUB_OUTPUT=/dev/null \
  bash "$actions/timing-start/timing-start.sh" >"$root/start.log"
[ ! -e "$root/start/rust-ci-timing/sampler.pid" ] || fail "an invalid sample-interval started a sampler"
grep -qF 'invalid interval' "$root/start/rust-ci-timing/notes.tsv" || fail "the invalid sample-interval was not noted"

# The totals form: one stage from the job's start, with one sample at 0% CPU.
state="$root/totals/rust-ci-timing"
mkdir -p "$state"
printf '1000\t0\t1024\t4096\t0\n' >"$state/samples.tsv"
printf 'started\t0\nrunner.cores\t4\ncache.target.key\tlinux|x86\n' >"$state/notes.tsv"
GITHUB_ACTION_PATH="$actions/timing-report" RUNNER_TEMP="$root/totals" TITLE="Test" ORDER="chronological" COLUMNS="0" \
  GITHUB_TOKEN="" GITHUB_JOB="job" GITHUB_STEP_SUMMARY="$root/totals.md" GITHUB_OUTPUT=/dev/null \
  bash "$actions/timing-report/timing-report.sh" >/dev/null
grep -qF '| 0% (0.0 of 4) | 0% |' "$state/report.md" || fail "a stage sampled at 0% CPU rendered blank cells"
# shellcheck disable=SC2016  # the backticks are Markdown, not a subshell
grep -qF '| `cache.target.key` | linux\|x86 |' "$state/report.md" || fail "a pipe in a cache note was not escaped"
shape="$(cut -f6 "$state/stages.tsv")"
[ "${#shape}" -eq 12 ] || fail "columns 0 gave a shape of ${#shape} buckets, not the default 12"

# The API form: the stage names come from the job's steps.
cat >"$root/bin/curl" <<'FAKE'
#!/usr/bin/env bash
cat <<'JSON'
{"jobs":[{"status":"in_progress","runner_name":"runner","started_at":"2026-01-01T00:00:00Z","steps":[
  {"number":1,"name":"build | test","started_at":"2026-01-01T00:00:00Z","completed_at":"2026-01-01T00:00:10Z"}]}]}
JSON
FAKE
chmod +x "$root/bin/curl"
mkdir -p "$root/api"
PATH="$root/bin:$PATH" GITHUB_ACTION_PATH="$actions/timing-report" RUNNER_TEMP="$root/api" TITLE="Test" ORDER="duration" \
  COLUMNS="12" GITHUB_TOKEN="token" GITHUB_RUN_ID=1 GITHUB_REPOSITORY="owner/repository" RUNNER_NAME="runner" \
  GITHUB_STEP_SUMMARY="$root/api.md" GITHUB_OUTPUT=/dev/null \
  bash "$actions/timing-report/timing-report.sh" >/dev/null
grep -qF '| build \| test | 10s | 100% |' "$root/api/rust-ci-timing/report.md" || {
  cat "$root/api/rust-ci-timing/report.md"
  fail "a pipe in a stage name was not escaped"
}

(
  # shellcheck source=../.github/actions/_lib/timing.sh disable=SC1091
  source "$actions/_lib/timing.sh"
  export RUNNER_TEMP="$root/notes" GITHUB_STEP_SUMMARY="$root/notes.md"
  timing_note "cache.k|ey" "va|lue"
  timing_summary "Notes"
)
# shellcheck disable=SC2016  # the backticks are Markdown, not a subshell
grep -qF '| `cache.k\|ey` | va\|lue |' "$root/notes.md" || fail "a pipe in a summary row was not escaped"
echo "✓ an invalid interval starts no sampler, 0% CPU keeps its cells, columns falls back to 12, pipes are escaped in stage names, cache notes and summary rows"
