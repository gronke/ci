#!/usr/bin/env bash
# Exercise _lib/git-token.sh: without GIT_AUTH_TOKEN git runs as it is
# configured, and with it the header actions/checkout persisted is replaced,
# in the configuration git resolves and in the request an HTTP server receives.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

root="$RUNNER_TEMP/git-token"
rm -rf "$root"
mkdir -p "$root"
lib="$GITHUB_WORKSPACE/.github/actions/_lib/git-token.sh"
# shellcheck source=../.github/actions/_lib/git-token.sh disable=SC1091
source "$lib"
fail() {
  echo "::error::$1"
  exit 1
}

key="http.https://github.com/.extraheader"
persisted="AUTHORIZATION: basic $(printf 'x-access-token:persisted' | base64 | tr -d '\n')"
passed="AUTHORIZATION: basic $(printf 'x-access-token:passed' | base64 | tr -d '\n')"
git init -q "$root/repo"
git -C "$root/repo" config "$key" "$persisted"

got="$(GIT_AUTH_TOKEN="" GITHUB_SERVER_URL="https://github.com" git_with_token -C "$root/repo" config --get-all "$key")"
[ "$got" = "$persisted" ] || fail "without a token the persisted header is not what git resolves: $got"

# The persisted value, the empty value that resets the list, and the new one.
got="$(GIT_AUTH_TOKEN="passed" GITHUB_SERVER_URL="https://github.com" git_with_token -C "$root/repo" config --get-all "$key")"
[ "$got" = "$persisted"$'\n\n'"$passed" ] || fail "with a token the persisted header is not reset and replaced: $got"

# On the wire: the server sees one Authorization header, the token's.
python3 - "$lib" <<'PY' || fail "an HTTP server did not receive the passed token alone"
import base64, http.server, os, subprocess, sys, tempfile, threading

seen = []


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        seen.append(self.headers.get_all("Authorization"))
        self.send_response(401)
        self.end_headers()

    def log_message(self, *args):
        pass


server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f"http://127.0.0.1:{server.server_address[1]}"
basic = lambda token: "basic " + base64.b64encode(f"x-access-token:{token}".encode()).decode()
with tempfile.TemporaryDirectory() as repo:
    subprocess.run(["git", "init", "-q", repo], check=True)
    subprocess.run(["git", "-C", repo, "remote", "add", "origin", f"{url}/owner/repository.git"], check=True)
    subprocess.run(["git", "-C", repo, "config", f"http.{url}/.extraheader", f"AUTHORIZATION: {basic('persisted')}"], check=True)
    env = dict(os.environ, GIT_AUTH_TOKEN="passed", GITHUB_SERVER_URL=url, GIT_TERMINAL_PROMPT="0")
    subprocess.run(["bash", "-c", 'source "$1"; git_with_token -C "$2" ls-remote origin', "_", sys.argv[1], repo],
                   env=env, capture_output=True)
server.shutdown()
if seen != [[basic("passed")]]:
    sys.exit(f"expected the passed token alone, got {seen}")
PY
echo "✓ without a token git keeps its own credential, with one the persisted header is replaced in the configuration and on the wire"
