#!/usr/bin/env bash
# Exercise cut-release.sh's push and dispatch against local bare origins and a
# fake gh: a push the origin rejects with GH013 gets the ruleset hint, another
# failure does not, the pipeline is dispatched after a push with the workflow
# token, and not after a push with a token of its own.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

root="$RUNNER_TEMP/cut-release-push"
rm -rf "$root"
mkdir -p "$root/bin"
action="$GITHUB_WORKSPACE/.github/actions/cut-release"
cat >"$root/bin/gh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_LOG"
FAKE
chmod +x "$root/bin/gh"
fail() {
  cat "$root/out"
  echo "::error::$1"
  exit 1
}

# cut <name> <what the origin's pre-receive hook says, empty to accept> [NAME=value ...]:
# one cut of 0.1.0 from a fresh repository against a fresh origin.
cut() {
  local refusal="$2" origin="$root/$1/origin.git" work="$root/$1/work"
  shift 2
  git init -q --bare "$origin"
  if [ -n "$refusal" ]; then
    printf '#!/usr/bin/env bash\necho "%s" >&2\nexit 1\n' "$refusal" >"$origin/hooks/pre-receive"
    chmod +x "$origin/hooks/pre-receive"
  fi
  git init -q "$work"
  printf '# Changelog\n\n## [Unreleased]\n\n### Added\n\n- Entry.\n' >"$work/CHANGELOG.md"
  git -C "$work" add CHANGELOG.md
  git -C "$work" -c user.name=selftest -c user.email=selftest@invalid.example commit -qm fixture
  git -C "$work" remote add origin "$origin"
  : >"$root/gh.log"
  (cd "$work" && env PATH="$root/bin:$PATH" GH_LOG="$root/gh.log" GITHUB_ACTION_PATH="$action" \
    GITHUB_REPOSITORY="owner/repository" GH_TOKEN="workflow-token" INPUT_VERSION="0.1.0" INPUT_DATE="2026-02-02" \
    INPUT_MERGE_BACK="false" INPUT_PIPELINE_WORKFLOW="release.yml" "$@" \
    bash "$action/cut-release.sh") >"$root/out" 2>&1
}

if cut ruleset "GH013: Repository rule violations found for refs/heads/release/v0.1.0"; then fail "a rejected push was accepted"; fi
grep -qF 'release-branches' "$root/out" || fail "a GH013 rejection did not get the ruleset hint"

if cut other "the origin is closed today"; then fail "a rejected push was accepted"; fi
grep -qF '::error::pushing release/v0.1.0 failed' "$root/out" || fail "a failed push was not reported"
if grep -qF 'release-branches' "$root/out"; then fail "a failure without GH013 was reported as a ruleset rejection"; fi

cut workflow-token "" || fail "the cut failed against an accepting origin"
grep -qxF 'workflow run release.yml --repo owner/repository --ref release/v0.1.0' "$root/gh.log" ||
  fail "the pipeline was not dispatched after a push with the workflow token"

cut own-token "" GIT_AUTH_TOKEN="a-token-of-its-own" || fail "the cut failed with a token of its own"
if grep -q '^workflow run ' "$root/gh.log"; then fail "the pipeline was dispatched although the push triggers it"; fi
grep -qF 'not dispatching release.yml' "$root/out" || fail "the skipped dispatch was not reported"
echo "✓ GH013 gets the ruleset hint, another failure does not, the dispatch follows the workflow token alone"
