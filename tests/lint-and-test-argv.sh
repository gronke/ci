#!/usr/bin/env bash
# Pin the cargo argv lint-and-test.sh builds for the sealed parameter set,
# OFFLINE=true, and native defaults using a recording cargo shim.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

cd "$GITHUB_WORKSPACE/fixtures/sample-crate" || exit 1
shim="$RUNNER_TEMP/cargo-shim"
mkdir -p "$shim"
cat > "$shim/cargo" <<'SHIM'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CARGO_ARGV"
SHIM
chmod +x "$shim/cargo"
script="$GITHUB_WORKSPACE/.github/actions/rust/lint-and-test/lint-and-test.sh"
export CARGO_ARGV="$RUNNER_TEMP/cargo-argv"

: > "$CARGO_ARGV"
PATH="$shim:$PATH" FMT=true CLIPPY=true TEST=true CLIPPY_ARGS=--all-targets \
  LOCKED=true OFFLINE=false FEATURES="" bash "$script"
printf '%s\n' 'fmt --all -- --check' \
  'clippy --workspace --all-targets --locked -- -D warnings' \
  'test --workspace --locked' | diff - "$CARGO_ARGV"
echo "✓ sealed parameter set: --all-targets and --locked on clippy, --locked on test"

: > "$CARGO_ARGV"
PATH="$shim:$PATH" FMT=true CLIPPY=true TEST=true CLIPPY_ARGS=--all-targets \
  LOCKED=true OFFLINE=true FEATURES=--all-features bash "$script"
printf '%s\n' 'fmt --all -- --check' \
  'clippy --workspace --all-targets --offline --locked --all-features -- -D warnings' \
  'test --workspace --offline --locked --all-features' | diff - "$CARGO_ARGV"
echo "✓ OFFLINE=true adds --offline in front of --locked"

: > "$CARGO_ARGV"
PATH="$shim:$PATH" FMT=true CLIPPY=true TEST=true CLIPPY_ARGS=--all-targets \
  FEATURES="" TEST_ARGS="" bash "$script"
printf '%s\n' 'fmt --all -- --check' \
  'clippy --workspace --all-targets -- -D warnings' \
  'test --workspace' | diff - "$CARGO_ARGV"
echo "✓ native defaults: no --locked, no --offline"
