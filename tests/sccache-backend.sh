#!/usr/bin/env bash
# Exercise _lib/sccache-backend.sh across backends, precedence, configuration
# files, multi-level chains, endpoint probes, and malformed-value refusals.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

lib="$GITHUB_WORKSPACE/.github/actions/_lib/sccache-backend.sh"
# probe <namespace> [VAR=VALUE…]: the function in an
# environment holding exactly the given variables, with a HOME
# that holds no sccache configuration file.
# shellcheck disable=SC2016  # the inner script expands its own arguments
probe() {
  local ns="$1"; shift
  env -i PATH="$PATH" HOME="$RUNNER_TEMP/nohome" "$@" bash -c 'source "$0" && sccache_namespace_env "$1"' "$lib" "$ns"
}
# shellcheck disable=SC2016  # the inner script expands its own arguments
rw() {
  local write="$1"; shift
  env -i PATH="$PATH" HOME="$RUNNER_TEMP/nohome" "$@" bash -c 'source "$0" && sccache_rw_env "$1"' "$lib" "$write"
}
# shellcheck disable=SC2016  # the inner script expands its own arguments
backend() {
  env -i PATH="$PATH" HOME="$RUNNER_TEMP/nohome" "$@" bash -c 'source "$0" && sccache_backend' "$lib"
}
expect_backend() {
  local want="$1"; shift
  local got; got="$(backend "$@")"
  [ "$got" = "$want" ] || { echo "::error::backend $* printed '$got', expected '$want'"; exit 1; }
}
expect_rw() {
  local want="$1"; shift
  local got; got="$(rw "$@")"
  [ "$got" = "$want" ] || { echo "::error::rw $* printed '$got', expected '$want'"; exit 1; }
}
expect_rw 'SCCACHE_S3_RW_MODE=READ_ONLY' false SCCACHE_BUCKET=b
expect_rw 'SCCACHE_WEBDAV_RW_MODE=READ_ONLY' false SCCACHE_WEBDAV_ENDPOINT=http://h
expect_rw 'SCCACHE_REDIS_RW_MODE=READ_ONLY' false SCCACHE_REDIS_ENDPOINT=redis://h
expect_rw 'SCCACHE_COS_RW_MODE=READ_ONLY' false SCCACHE_COS_BUCKET=b
expect_rw 'SCCACHE_LOCAL_RW_MODE=READ_ONLY' false SCCACHE_DIR=/tmp/store
# A tuning variable alone configures no backend, and write: true exports nothing.
expect_rw '' false SCCACHE_CACHE_SIZE=2G
expect_rw '' true SCCACHE_BUCKET=b
# GCS defaults to READ_ONLY in sccache itself, so write true spells
# READ_WRITE out unless the host set a mode.
expect_rw 'SCCACHE_GCS_RW_MODE=READ_WRITE' true SCCACHE_GCS_BUCKET=b
expect_rw '' true SCCACHE_GCS_BUCKET=b SCCACHE_GCS_RW_MODE=READ_ONLY
# Azure needs its container and the connection string together, as
# in the pinned 0.17.0, which knows no Entra ID variables.
expect_rw '' false SCCACHE_AZURE_BLOB_CONTAINER=c
expect_rw '' false SCCACHE_AZURE_STORAGE_ACCOUNT=a SCCACHE_AZURE_ENDPOINT=e
expect_rw 'SCCACHE_AZURE_RW_MODE=READ_ONLY' false SCCACHE_AZURE_BLOB_CONTAINER=c SCCACHE_AZURE_CONNECTION_STRING=s
expect_rw '' false SCCACHE_AZURE_BLOB_CONTAINER=c SCCACHE_AZURE_STORAGE_ACCOUNT=a SCCACHE_AZURE_ENDPOINT=e
# A cache in sccache's configuration file, in any of the forms
# sccache parses, and a multi-level chain are backends the action
# leaves as configured; a file of other settings is none.
conf="$RUNNER_TEMP/sccache-conf"
rm -rf "$conf"
mkdir -p "$conf/xdg/sccache" "$conf/home/.config/sccache"
printf '[cache.s3]\nbucket = "b"\n' > "$conf/table.toml"
printf 'cache.disk.dir = "/tmp/d"\n' > "$conf/dotted.toml"
printf '{"cache": {"disk": {"dir": "/tmp/d"}}}\n' > "$conf/conf.json"
printf 'server_startup_timeout_ms = 30000\n# [cache.s3]\n[dist]\ncache_dir = "/tmp/d"\n' > "$conf/plain.toml"
cp "$conf/table.toml" "$conf/xdg/sccache/config"
cp "$conf/table.toml" "$conf/home/.config/sccache/config"
expect_backend 'file - - -' SCCACHE_CONF="$conf/table.toml" SCCACHE_BUCKET=b
expect_backend 'file - - -' SCCACHE_CONF="$conf/dotted.toml"
expect_backend 'file - - -' SCCACHE_CONF="$conf/conf.json"
expect_backend 'disk SCCACHE_DIR SCCACHE_LOCAL_RW_MODE -' SCCACHE_CONF="$conf/plain.toml" SCCACHE_DIR=/tmp/store
expect_backend 'file - - -' XDG_CONFIG_HOME="$conf/xdg"
expect_backend 'file - - -' HOME="$conf/home"
expect_backend 's3 SCCACHE_S3_KEY_PREFIX SCCACHE_S3_RW_MODE SCCACHE_ENDPOINT' SCCACHE_CONF= XDG_CONFIG_HOME="$conf/xdg" SCCACHE_BUCKET=b
expect_backend 'multilevel - - -' SCCACHE_MULTILEVEL_CHAIN=disk,s3 SCCACHE_DIR=/tmp/store SCCACHE_BUCKET=b
# Neither takes a namespace or a read-only mode from the action.
expect_rw '' true SCCACHE_CONF="$conf/table.toml"
for refused in "rw false SCCACHE_CONF=$conf/table.toml" "rw false SCCACHE_MULTILEVEL_CHAIN=disk" "probe a/b SCCACHE_CONF=$conf/table.toml"; do
  status=0
  # shellcheck disable=SC2086  # the case splits into its words on purpose
  $refused >/dev/null 2>&1 || status=$?
  [ "$status" = 2 ] || { echo "::error::'$refused' was not refused ($status)"; exit 1; }
done
# The kinds of the cache locations a started server reports.
expect_kind() {
  local want="$1" location="$2" got
  # shellcheck disable=SC2016  # the inner script expands its own arguments
  got=$(bash -c 'source "$0" && sccache_location_kind "$1"' "$lib" "$location")
  [ "$got" = "$want" ] || { echo "::error::location '$location' gave '$got', expected '$want'"; exit 1; }
}
expect_kind disk 'Local disk: '
expect_kind s3 's3, name: b, prefix: /sccache/'
expect_kind azure 'azblob, name: c, prefix: /'
expect_kind multilevel 'Multi-level (2 levels)'
expect_kind '' ''
status=0
rw maybe SCCACHE_BUCKET=b >/dev/null 2>&1 || status=$?
[ "$status" = 2 ] || { echo "::error::write 'maybe' was accepted ($status)"; exit 1; }
# The endpoint probe: a closed port is no answer, a missing scheme is not probed.
# shellcheck disable=SC2016  # the inner script expands its own arguments
if bash -c 'source "$0" && sccache_endpoint_answers http://127.0.0.1:9' "$lib"; then
  echo "::error::a closed port counted as an answer"; exit 1
fi
# shellcheck disable=SC2016  # the inner script expands its own arguments
bash -c 'source "$0" && sccache_endpoint_answers 10.0.0.1:9982' "$lib" \
  || { echo "::error::an endpoint without a scheme was probed"; exit 1; }
expect() {
  local want="$1"; shift
  local got; got="$(probe "$@")"
  [ "$got" = "$want" ] || { echo "::error::probe $* printed '$got', expected '$want'"; exit 1; }
}
expect 'SCCACHE_S3_KEY_PREFIX=sccache/release/linux-amd64' release/linux-amd64 SCCACHE_BUCKET=b SCCACHE_S3_KEY_PREFIX=sccache
expect 'SCCACHE_S3_KEY_PREFIX=release/linux-amd64' release/linux-amd64 SCCACHE_BUCKET=b
expect 'SCCACHE_S3_KEY_PREFIX=sccache/release/linux-amd64' release/linux-amd64 SCCACHE_BUCKET=b SCCACHE_S3_KEY_PREFIX=sccache/
expect 'SCCACHE_WEBDAV_KEY_PREFIX=ci/release/linux-amd64' release/linux-amd64 SCCACHE_WEBDAV_ENDPOINT=http://h SCCACHE_WEBDAV_KEY_PREFIX=ci
# S3 outranks WebDAV, as in sccache's own fallback order.
expect 'SCCACHE_S3_KEY_PREFIX=release/linux-amd64' release/linux-amd64 SCCACHE_BUCKET=b SCCACHE_WEBDAV_ENDPOINT=http://h
expect 'SCCACHE_DIR=/tmp/store/release/linux-amd64' release/linux-amd64 SCCACHE_DIR=/tmp/store/
expect 'SCCACHE_COS_KEY_PREFIX=release/linux-amd64' release/linux-amd64 SCCACHE_COS_BUCKET=b
expect '' release/linux-amd64
expect '' '' SCCACHE_BUCKET=b
for bad in '../x' 'a//b' 'a b' 'a?b' '/a' 'a/'; do
  status=0
  probe "$bad" SCCACHE_BUCKET=b >/dev/null 2>&1 || status=$?
  [ "$status" = 2 ] || { echo "::error::namespace '$bad' was accepted ($status)"; exit 1; }
done
echo "✓ the namespace and the read-only mode follow the configured backend in sccache's precedence; configuration files and chains stay as configured; malformed values are refused"
