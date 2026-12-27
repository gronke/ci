#!/usr/bin/env bash
# Exercise sealed-node.sh and its npm and npx shims against a fake docker and a
# fake curl: an unpinned image and a failed pull are refused with their reason,
# a tarball that fails the integrity check never carries the cached name, a
# cached tarball that does not match is fetched anew, the stamp names the
# pinned npm only where there is one, and the shims append the tree's .bin to
# the image's own PATH.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

root="$RUNNER_TEMP/sealed-node"
rm -rf "$root"
mkdir -p "$root/bin" "$root/npm-src/package/bin" "$root/lock"
action="$GITHUB_WORKSPACE/.github/actions/node/sealed-node"
image="node:24-slim@sha256:0000000000000000000000000000000000000000000000000000000000000000"

# The npm tarball the fake curl serves, its integrity, and a lockfile directory.
echo "// npm" >"$root/npm-src/package/bin/npm-cli.js"
tar -czf "$root/npm.tgz" -C "$root/npm-src" package
good="sha512-$(openssl dgst -sha512 -binary "$root/npm.tgz" | base64 | tr -d '\n')"
printf '{}\n' >"$root/lock/package.json"
printf '{"lockfileVersion": 3}\n' >"$root/lock/package-lock.json"

# docker: DOCKER_HELD says whether the daemon holds the image, a pull fails in
# the daemon's words, an `npm ci` run creates node_modules in the directory
# mounted at /data, and every call is logged.
cat >"$root/bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$DOCKER_LOG"
case "$1 $2" in
  "image inspect")
    [ "${DOCKER_HELD:-true}" = true ] || exit 1
    case "$*" in *--format*) printf 'NODE_VERSION=24\nPATH=/opt/node/bin:/usr/bin\n' ;; esac
    ;;
  "pull -q")
    echo "Error response from daemon: manifest unknown" >&2
    exit 1
    ;;
  "run --rm")
    case " $* " in *" ci "*) ;; *) exit 0 ;; esac
    while [ $# -gt 1 ]; do
      case "$1 $2" in "-v "*:/data) mkdir -p "${2%:/data}/node_modules" ;; esac
      shift
    done
    ;;
esac
FAKE
# curl: writes the tarball to the path that follows -o.
cat >"$root/bin/curl" <<'FAKE'
#!/usr/bin/env bash
while [ $# -gt 1 ]; do
  case "$1" in -o) cp "$NPM_TGZ" "$2" ;; esac
  shift
done
FAKE
chmod +x "$root/bin/docker" "$root/bin/curl"
export PATH="$root/bin:$PATH" DOCKER_LOG="$root/docker.log" NPM_TGZ="$root/npm.tgz"

# setup <name> [NAME=value ...]: one run of the action's script with its cache
# under $root/<name>; what it prints lands in $root/out.
setup() {
  local temp="$root/$1"
  shift
  env RUNNER_TEMP="$temp" ACTION_PATH="$action" INPUT_IMAGE="$image" \
    GITHUB_ENV=/dev/null GITHUB_PATH=/dev/null GITHUB_OUTPUT=/dev/null "$@" \
    bash "$action/sealed-node.sh" >"$root/out" 2>&1
}
fail() {
  cat "$root/out"
  echo "::error::$1"
  exit 1
}

if setup unpinned INPUT_IMAGE="node:24-slim"; then fail "an image without a digest was accepted"; fi
grep -qF 'image must be pinned by digest' "$root/out" || fail "the unpinned image was refused for another reason"

if setup pull DOCKER_HELD=false; then fail "a failed pull was accepted"; fi
grep -qF 'manifest unknown' "$root/out" || fail "a failed pull did not show the daemon's reason"

if setup bad INPUT_NPM_VERSION=12.1.0 INPUT_NPM_INTEGRITY="sha512-bad"; then fail "a wrong npm-integrity was accepted"; fi
grep -qF 'expected sha512-bad' "$root/out" || fail "the wrong npm-integrity was refused for another reason"
[ -z "$(ls -A "$root/bad/node-ci")" ] || fail "a tarball that failed the check stayed in the cache directory"

mkdir -p "$root/corrupt/node-ci"
echo corrupt >"$root/corrupt/node-ci/npm-12.1.0.tgz"
setup corrupt INPUT_NPM_VERSION=12.1.0 INPUT_NPM_INTEGRITY="$good" || fail "a corrupt cached tarball was not fetched anew"
cmp -s "$root/npm.tgz" "$root/corrupt/node-ci/npm-12.1.0.tgz" || fail "the cached tarball is still the corrupt one"
test -f "$root/corrupt/node-ci/npm/bin/npm-cli.js" || fail "the fetched npm was not extracted"

lock="$(sha256sum "$root/lock/package-lock.json" | cut -d' ' -f1)"
setup tree INPUT_LOCKFILE_DIR="$root/lock" || fail "the lockfile tree was not installed"
stamp="$(cat "$root/tree/node-ci/tree/.node-ci")"
[ "$stamp" = "$lock $image" ] || fail "the stamp without npm-version is '$stamp', not the lockfile and the image alone"
setup pinned INPUT_LOCKFILE_DIR="$root/lock" INPUT_NPM_VERSION=12.1.0 INPUT_NPM_INTEGRITY="$good" ||
  fail "the lockfile tree was not installed with the pinned npm"
stamp="$(cat "$root/pinned/node-ci/tree/.node-ci")"
[ "$stamp" = "$lock $image 12.1.0" ] || fail "the stamp '$stamp' does not name the pinned npm"
grep -q -- "-v $root/pinned/node-ci/npm:/opt/npm:ro .*--entrypoint node $image /opt/npm/bin/npm-cli.js ci " "$root/docker.log" ||
  fail "npm ci did not run on the pinned npm"

# docker resolves the entrypoint through the container's PATH: the image's own
# value leads and the tree's .bin ends it.
tree="$root/pinned/node-ci/tree/node_modules"
for shim in npm npx; do
  : >"$root/docker.log"
  NODE_IMAGE="$image" SEALED_NODE_MODULES="$tree" NODE_PATH="$tree" "$action/bin/$shim" --version >"$root/out" 2>&1 ||
    fail "the $shim shim failed"
  grep -q -- "-e PATH=/opt/node/bin:/usr/bin:$tree/.bin -e NODE_PATH -v .* -v $tree:$tree:ro " "$root/docker.log" || {
    cat "$root/docker.log"
    fail "the $shim shim does not append the tree's .bin to the image's PATH"
  }
done
echo "✓ refusals name their reason, a corrupt cached tarball is fetched anew, the stamp names the pinned npm, the shims keep the image's PATH ahead of the tree's .bin"
