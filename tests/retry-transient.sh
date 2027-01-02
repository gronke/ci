#!/usr/bin/env bash
# Exercise _lib/retry-transient.sh: registry and crates.io network timeouts
# retry, genuine build errors fail once keeping their exit status, the caller's
# pipefail is neither needed nor touched, and non-numeric bounds fail fast.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

# shellcheck source=../.github/actions/_lib/retry-transient.sh disable=SC1091
source "$GITHUB_WORKSPACE/.github/actions/_lib/retry-transient.sh"
export RETRY_DELAY=0 RETRY_ATTEMPTS=3
count="$RUNNER_TEMP/retry-count"
# shellcheck disable=SC2317,SC2329  # invoked indirectly via retry_transient helpers
bump() {
  local n
  read -r n < "$count"
  n=$((n + 1))
  echo "$n" > "$count"
  printf '%s' "$n"
}
# shellcheck disable=SC2317,SC2329  # invoked indirectly via retry_transient
flaky() {
  if [ "$(bump)" -ge 3 ]; then echo "#5 DONE"; return 0; fi
  echo 'failed to do request: Head "https://registry-1.docker.io/v2/library/rust/manifests/1.95": dial tcp 52.5.201.0:443: i/o timeout'
  return 1
}
# shellcheck disable=SC2317,SC2329  # invoked indirectly via retry_transient
genuine() { bump >/dev/null; echo "Dockerfile:5 RUN rustup component add clippy: exit code 1"; return 7; }
# shellcheck disable=SC2317,SC2329  # invoked indirectly via retry_transient
cargo_flaky() {
  if [ "$(bump)" -ge 2 ]; then echo "resolved"; return 0; fi
  echo 'warning: spurious network error (1 tries remaining): [28] Timeout was reached (Failed to connect to index.crates.io port 443)'
  return 101
}

echo 0 > "$count"
retry_transient flaky >/dev/null
[ "$(cat "$count")" = "3" ] || { echo "::error::a registry timeout was not retried"; exit 1; }

# A crates.io timeout (cargo/curl text), not only a Docker registry error, must retry.
echo 0 > "$count"
retry_transient cargo_flaky >/dev/null
[ "$(cat "$count")" = "2" ] || { echo "::error::a crates.io network timeout was not retried"; exit 1; }

echo 0 > "$count"
status=0
retry_transient genuine >/dev/null || status=$?
[ "$(cat "$count")" = "1" ] || { echo "::error::a genuine build failure was retried"; exit 1; }
[ "$status" = "7" ] || { echo "::error::a genuine build failure lost its exit status ($status)"; exit 1; }

# The helper reads failure off a pipeline without relying on pipefail:
# a caller without it must still be told the truth, and keeps its own
# options.
set +o pipefail
status=0
retry_transient genuine >/dev/null || status=$?
[ "$status" = "7" ] || { echo "::error::a failure was swallowed for a caller without pipefail ($status)"; exit 1; }
case "$(set +o)" in
  *"set -o pipefail"*) echo "::error::pipefail leaked into the caller"; exit 1 ;;
esac
set -o pipefail

# A bound that is not a number must fail loudly rather than spin until
# the workflow timeout.
status=0
# shellcheck disable=SC2016  # the inner script expands its own positional parameter
RETRY_ATTEMPTS=abc timeout 10 bash -c 'source "$1"
  always() { echo "i/o timeout"; return 1; }
  retry_transient always' _ "$GITHUB_WORKSPACE/.github/actions/_lib/retry-transient.sh" >/dev/null 2>&1 || status=$?
[ "$status" = "2" ] || { echo "::error::a non-numeric RETRY_ATTEMPTS did not fail fast ($status)"; exit 1; }
echo "✓ registry timeouts retry; build errors fail once keeping their status; the contract enforces itself"
