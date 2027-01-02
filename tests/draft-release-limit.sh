#!/usr/bin/env bash
# Exercise draft-release's 125,000-byte release-notes.md limit: oversized notes
# must fail before invoking gh or pushing a candidate marker tag.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

R="$RUNNER_TEMP/draft-lim"
rm -rf "$R" "$RUNNER_TEMP/draft-lim-origin.git" "$RUNNER_TEMP/draft-lim-bin" "$RUNNER_TEMP/draft-lim.out" "$RUNNER_TEMP/draft-lim.log"
mkdir -p "$R" "$RUNNER_TEMP/draft-lim-bin"
git init -q --bare "$RUNNER_TEMP/draft-lim-origin.git"
{
  printf '# Changelog\n\n## [9.9.0] - 2026-01-01\n\n### Added\n\n'
  awk 'BEGIN { for (i = 1; i <= 1500; i++) printf "- Entry %04d: %080d.\n", i, 0 }'
} > "$R/CHANGELOG.md"
g() { git -C "$R" -c user.name=selftest -c user.email=selftest@invalid.example "$@"; }
g init -q -b release/v9.9.0
g remote add origin "$RUNNER_TEMP/draft-lim-origin.git"
g add CHANGELOG.md
g commit -qm fixture
cat > "$RUNNER_TEMP/draft-lim-bin/gh" <<'FAKE'
#!/usr/bin/env bash
echo "fake gh should not have been called: $*" >&2
exit 99
FAKE
chmod +x "$RUNNER_TEMP/draft-lim-bin/gh"
action="$GITHUB_WORKSPACE/.github/actions/draft-release"
if (cd "$R" && env PATH="$RUNNER_TEMP/draft-lim-bin:$PATH" GITHUB_OUTPUT="$RUNNER_TEMP/draft-lim.out" \
  GITHUB_ACTION_PATH="$action" GITHUB_REPOSITORY=selftest/draft GITHUB_SHA="$(git rev-parse HEAD)" \
  INPUT_VERSION=9.9.0 INPUT_GIT_USER_NAME=selftest INPUT_GIT_USER_EMAIL=selftest@invalid.example \
  bash "$action/draft-release.sh") > "$RUNNER_TEMP/draft-lim.log" 2>&1; then
  cat "$RUNNER_TEMP/draft-lim.log"
  echo "::error::draft-release passed on release-notes.md above 125,000 bytes"
  exit 1
fi
grep -qF "::error::release-notes.md is " "$RUNNER_TEMP/draft-lim.log" \
  || { cat "$RUNNER_TEMP/draft-lim.log"; echo "::error::draft-release did not report the oversized release body"; exit 1; }
if grep -qF "fake gh should not have been called" "$RUNNER_TEMP/draft-lim.log"; then
  cat "$RUNNER_TEMP/draft-lim.log"
  echo "::error::draft-release called gh before rejecting the oversized body"
  exit 1
fi
[ -z "$(git --git-dir="$RUNNER_TEMP/draft-lim-origin.git" tag -l)" ] \
  || { echo "::error::draft-release pushed a marker tag despite rejecting the body"; exit 1; }
echo "✓ draft-release refused an oversized release body before calling gh or pushing a marker"
