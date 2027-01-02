#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Stefan Grönke <stefan@gronke.net>
# SPDX-License-Identifier: MIT
# The action's one step: pull the image unless the daemon holds it, fetch the pinned npm, install
# the lockfile tree with it, export the variables and put the shims on PATH. A restored cache under
# $RUNNER_TEMP/node-ci is reused: the npm tarball is hashed again and fetched anew where it does
# not match, the tree is kept while its stamp names the same lockfile, image and pinned npm.
set -euo pipefail
# shellcheck source=../../_lib/retry-transient.sh disable=SC1091
source "${ACTION_PATH:?}/../../_lib/retry-transient.sh"
: "${INPUT_IMAGE:?image is required}"
case "$INPUT_IMAGE" in
  *@sha256:*) ;;
  *) echo "::error::image must be pinned by digest (name@sha256:...): $INPUT_IMAGE"; exit 1 ;;
esac
work="${RUNNER_TEMP:?}/node-ci"
mkdir -p "$work"
if ! docker image inspect "$INPUT_IMAGE" >/dev/null 2>&1; then
  retry_transient docker pull -q "$INPUT_IMAGE"
fi
echo "NODE_IMAGE=$INPUT_IMAGE" >> "$GITHUB_ENV"

npm_dir=""
if [ -n "${INPUT_NPM_VERSION:-}" ]; then
  : "${INPUT_NPM_INTEGRITY:?npm-integrity is required with npm-version}"
  if [[ ! "$INPUT_NPM_VERSION" =~ ^[0-9A-Za-z.+-]+$ ]]; then
    echo "::error::invalid npm-version: $INPUT_NPM_VERSION"
    exit 1
  fi
  tgz="$work/npm-$INPUT_NPM_VERSION.tgz"
  integrity() { printf 'sha512-%s' "$(openssl dgst -sha512 -binary "$1" | base64 | tr -d '\n')"; }
  # A restored tarball that does not match is fetched anew: a failure here would leave the cache
  # entry as it is, and every later run would restore the same file.
  if [ -f "$tgz" ] && [ "$(integrity "$tgz")" != "$INPUT_NPM_INTEGRITY" ]; then
    echo "::warning::npm $INPUT_NPM_VERSION: the cached tarball does not match npm-integrity; fetching it again"
    rm -f "$tgz"
  fi
  if [ ! -f "$tgz" ]; then
    # Hashed under another name and moved on a match, so a tarball that fails the check never
    # carries the cached name.
    tmp_tgz="$tgz.tmp.$$"
    trap 'rm -f "$tmp_tgz"' EXIT
    retry_transient curl -fsSL --retry 3 "https://registry.npmjs.org/npm/-/npm-$INPUT_NPM_VERSION.tgz" -o "$tmp_tgz"
    got="$(integrity "$tmp_tgz")"
    if [ "$got" != "$INPUT_NPM_INTEGRITY" ]; then
      echo "::error::npm $INPUT_NPM_VERSION: integrity $got, expected $INPUT_NPM_INTEGRITY"
      exit 1
    fi
    mv "$tmp_tgz" "$tgz"
    trap - EXIT
  fi
  npm_dir="$work/npm"
  rm -rf "$npm_dir" && mkdir -p "$npm_dir" && tar -xzf "$tgz" -C "$npm_dir" --strip-components=1
  echo "SEALED_NPM=$npm_dir" >> "$GITHUB_ENV"
fi

node_modules=""
if [ -n "${INPUT_LOCKFILE_DIR:-}" ]; then
  tree="$work/tree"
  stamp="$(sha256sum "$INPUT_LOCKFILE_DIR/package-lock.json" | cut -d' ' -f1) $INPUT_IMAGE${INPUT_NPM_VERSION:+ $INPUT_NPM_VERSION}"
  if [ ! -f "$tree/.node-ci" ] || [ "$(cat "$tree/.node-ci")" != "$stamp" ]; then
    rm -rf "$tree" && mkdir -p "$tree"
    cp "$INPUT_LOCKFILE_DIR/package.json" "$INPUT_LOCKFILE_DIR/package-lock.json" "$tree/"
    ci_mounts=(-v "$tree:/data")
    if [ -n "$npm_dir" ]; then
      ci_mounts+=(-v "$npm_dir:/opt/npm:ro")
      ci_cmd=(--entrypoint node "$INPUT_IMAGE" /opt/npm/bin/npm-cli.js)
    else
      ci_cmd=(--entrypoint npm "$INPUT_IMAGE")
    fi
    # The one container run with the network on; the lockfile's sha512 checks every tarball and
    # no script runs.
    docker run --rm --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges \
      --read-only --tmpfs /tmp:exec \
      -e HOME=/tmp -e npm_config_cache=/tmp/npm -e npm_config_update_notifier=false \
      "${ci_mounts[@]}" -w /data "${ci_cmd[@]}" ci --ignore-scripts --no-audit --no-fund
    printf '%s' "$stamp" > "$tree/.node-ci"
  fi
  node_modules="$tree/node_modules"
  { echo "SEALED_NODE_MODULES=$node_modules"; echo "NODE_PATH=$node_modules"; } >> "$GITHUB_ENV"
fi

bin="$(cd "${ACTION_PATH:?}/bin" && pwd)"
echo "$bin" >> "$GITHUB_PATH"
{ echo "node-modules=$node_modules"; echo "npm-dir=$npm_dir"; } >> "$GITHUB_OUTPUT"
echo "sealed node: $INPUT_IMAGE${npm_dir:+, npm $INPUT_NPM_VERSION}${node_modules:+, tree from $INPUT_LOCKFILE_DIR}"
