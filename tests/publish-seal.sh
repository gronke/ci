#!/usr/bin/env bash
# Exercise publish-draft-release's tree seal against a fake gh CLI: same tree
# passes, different tree is refused, rc10 outranks rc2, and a missing marker is
# refused.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

R="$RUNNER_TEMP/seal"
rm -rf "$R" "$RUNNER_TEMP/sealbin" "$RUNNER_TEMP/seal.out" "$RUNNER_TEMP/seal.log"
mkdir -p "$R" "$RUNNER_TEMP/sealbin"
g() { git -C "$R" -c user.name=selftest -c user.email=selftest@invalid.example "$@"; }
g init -q -b main
echo one > "$R/file"
g add file
g commit -qm one
g tag -a -m "candidate 1" v9.9.0-rc1
g tag v9.9.0-rc2
g commit -q --allow-empty -m "rebase-merged merge-back: the same tree"
SAME="$(g rev-parse HEAD)"
echo two > "$R/file"
g commit -qam two
OTHER="$(g rev-parse HEAD)"

cat > "$RUNNER_TEMP/sealbin/gh" <<'FAKE'
#!/usr/bin/env bash
# Answers publish-draft-release's API reads from the repository in the cwd;
# the --jq selectors are implied by which endpoint is asked.
all="$*"
case "$all" in
  *"git/matching-refs/tags/"*) p="${all##*git/matching-refs/tags/}"; p="${p%% *}"; git for-each-ref --format='%(refname)' "refs/tags/${p}*" ;;
  *"git/ref/tags/"*) t="${all##*git/ref/tags/}"; t="${t%% *}"; git rev-parse "refs/tags/$t" ;;
  *"git/tags/"*) s="${all##*git/tags/}"; s="${s%% *}"; [ "$(git cat-file -t "$s")" = tag ] || exit 1; git rev-parse "$s^{commit}" ;;
  *"commits/"*) s="${all##*commits/}"; s="${s%% *}"; git rev-parse "$s^{tree}" ;;
  *) echo "fake gh: unexpected call: $all" >&2; exit 1 ;;
esac
FAKE
chmod +x "$RUNNER_TEMP/sealbin/gh"

cd "$R" || exit 1
export PATH="$RUNNER_TEMP/sealbin:$PATH" GITHUB_OUTPUT="$RUNNER_TEMP/seal.out" GITHUB_REPOSITORY=selftest/seal
seal() {
  INPUT_VERSION="$1" INPUT_TAG_SHA="$2" INPUT_SEAL_ONLY=true \
    GITHUB_ACTION_PATH="$GITHUB_WORKSPACE/.github/actions/publish-draft-release" \
    bash "$GITHUB_WORKSPACE/.github/actions/publish-draft-release/publish-draft-release.sh" > "$RUNNER_TEMP/seal.log" 2>&1
}

seal 9.9.0 "$SAME" || { cat "$RUNNER_TEMP/seal.log"; echo "::error::the seal refused a commit with the marker's tree"; exit 1; }
grep -q '^marker=v9.9.0-rc2$' "$GITHUB_OUTPUT" || { echo "::error::the newest marker was not rc2: $(cat "$GITHUB_OUTPUT")"; exit 1; }
if seal 9.9.0 "$OTHER"; then echo "::error::the seal accepted a different tree"; exit 1; fi
grep -q 'does not carry the content' "$RUNNER_TEMP/seal.log" || { cat "$RUNNER_TEMP/seal.log"; exit 1; }
g tag -a -m "candidate 10" v9.9.0-rc10 "$OTHER"
if seal 9.9.0 "$SAME"; then echo "::error::rc10 did not outrank rc2"; exit 1; fi
seal 9.9.0 "$OTHER" || { cat "$RUNNER_TEMP/seal.log"; echo "::error::the seal refused the rc10 commit"; exit 1; }
if seal 8.8.8 "$OTHER"; then echo "::error::a version without markers was sealed"; exit 1; fi
grep -q 'no candidate marker' "$RUNNER_TEMP/seal.log" || { cat "$RUNNER_TEMP/seal.log"; exit 1; }
echo "✓ same tree sealed against rc2, other tree refused, rc10 outranks rc2, missing marker refused"
