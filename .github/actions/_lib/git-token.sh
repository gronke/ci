#!/usr/bin/env bash
# Authenticate HTTPS git commands against the GitHub server with
# GIT_AUTH_TOKEN, in place of any http.<server>/.extraheader that
# actions/checkout persisted. The release actions set the variable where a
# `token` other than the workflow's own was passed; without it git runs as it
# is configured, so a credential given to actions/checkout stays in charge.
# Non-HTTP remotes (such as local bare repositories in tests) are unaffected.
# Source it, then call `git_with_token <git args...>`.
git_with_token() {
  if [ -z "${GIT_AUTH_TOKEN:-}" ]; then
    git "$@"
    return
  fi
  local server="${GITHUB_SERVER_URL:-https://github.com}"
  server="${server%/}"
  local n="${GIT_CONFIG_COUNT:-0}"
  local auth
  auth="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$GIT_AUTH_TOKEN" | base64 | tr -d '\n')"
  (
    export "GIT_CONFIG_COUNT=$((n + 2))"
    export "GIT_CONFIG_KEY_${n}=http.${server}/.extraheader"
    export "GIT_CONFIG_VALUE_${n}="
    export "GIT_CONFIG_KEY_$((n + 1))=http.${server}/.extraheader"
    export "GIT_CONFIG_VALUE_$((n + 1))=${auth}"
    exec git "$@"
  )
}
