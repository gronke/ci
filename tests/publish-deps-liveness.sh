#!/usr/bin/env bash
# Exercise the dependency liveness gate of publish-dry-run's prep.sh against a
# fake cargo and a fake curl that logs every crates.io URL it is asked for:
# a path dependency is probed at its requirement's minimum with a leading ^, ~
# or = removed, a dev-dependency without a version is not probed, and one with
# a version is.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

root="$RUNNER_TEMP/publish-deps-liveness"
rm -rf "$root"
mkdir -p "$root/bin" "$root/work" "$root/crate/demo-0.1.0"
printf '[package]\nname = "demo"\nversion = "0.1.0"\n' >"$root/crate/demo-0.1.0/Cargo.toml"

# cargo: metadata names one package with five path dependencies, `package`
# leaves the .crate the prep unpacks, everything else succeeds quietly.
cat >"$root/bin/cargo" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
  metadata)
    cat <<'JSON'
{"packages":[{"name":"demo","version":"0.1.0","publish":null,"dependencies":[
  {"name":"caret","req":"^1.2.3","kind":null,"path":"/ws/caret"},
  {"name":"tilde","req":"~0.3.1","kind":null,"path":"/ws/tilde"},
  {"name":"exact","req":"=2.0.0","kind":"build","path":"/ws/exact"},
  {"name":"dev-only","req":"*","kind":"dev","path":"/ws/dev-only"},
  {"name":"dev-versioned","req":"^0.4.0","kind":"dev","path":"/ws/dev-versioned"},
  {"name":"registry","req":"^9.9.9","kind":null,"path":null}]}]}
JSON
    ;;
  package)
    case " $* " in
      *" --list "*) ;;
      *)
        mkdir -p target/package
        tar -czf target/package/demo-0.1.0.crate -C "$CRATE_SRC" demo-0.1.0
        ;;
    esac
    ;;
esac
FAKE
# curl: logs the URL, its last argument; every dependency is on crates.io and
# the crate itself is not yet.
cat >"$root/bin/curl" <<'FAKE'
#!/usr/bin/env bash
for arg in "$@"; do url="$arg"; done
printf '%s\n' "$url" >>"$CURL_LOG"
case "$url" in */crates/demo/*) printf '404' ;; *) printf '200' ;; esac
FAKE
chmod +x "$root/bin/cargo" "$root/bin/curl"

cd "$root/work"
env PATH="$root/bin:$PATH" CURL_LOG="$root/urls" CRATE_SRC="$root/crate" \
  INPUT_REQUIRE_DEPS_PUBLISHED=true INPUT_EXPECTED_VERSION=0.1.0 GITHUB_REF="" \
  bash "$GITHUB_WORKSPACE/.github/actions/rust/publish-dry-run/prep.sh" >"$root/out" 2>&1 || {
  cat "$root/out"
  echo "::error::prep.sh failed"
  exit 1
}
# The probe of the crate itself follows the gate and is left out of the comparison.
api="https://crates.io/api/v1/crates"
expected="$api/caret/1.2.3
$api/tilde/0.3.1
$api/exact/2.0.0
$api/dev-versioned/0.4.0"
[ "$(grep -v "^$api/demo/" "$root/urls")" = "$expected" ] || {
  cat "$root/urls"
  echo "::error::the liveness gate did not probe each versioned path dependency at its minimum version"
  exit 1
}
echo "✓ ^, ~ and = requirements probe their minimum, a dev-dependency is probed only where it carries a version"
