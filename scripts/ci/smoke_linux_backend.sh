#!/usr/bin/env bash
#
# Smoke-test a packaged Linux backend the way the Electron shell launches it.
#
#   scripts/ci/smoke_linux_backend.sh <resources/backend_dist directory>
#
# Starts the PyInstaller executable with a throwaway user-data directory and API
# token, then checks the health endpoint, the token guard, the bundled 3D
# structure viewer, and (when bundled) that MAFFT can align two sequences.
# Needs only bash and curl, so it runs inside minimal distribution containers.
# Nothing here contacts Ensembl, so a slow EBI server cannot fail it.

set -euo pipefail

backend_dist="${1:?usage: smoke_linux_backend.sh <resources/backend_dist directory>}"
backend="$backend_dist/ensembl_go_backend"
mafft_root="$backend_dist/mafft_bin"
port="${SMOKE_PORT:-8765}"
token="smoke-test-token"
base="http://127.0.0.1:$port"

work="$(mktemp -d)"
log_file="$work/backend.log"
pid=""

cleanup() {
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $1" >&2
  echo "--- backend log ---" >&2
  cat "$log_file" >&2 || true
  exit 1
}

pass() { echo "ok: $1"; }

command -v curl >/dev/null 2>&1 || { echo "curl is required" >&2; exit 1; }
[[ -x "$backend" ]] || { echo "Backend executable missing or not executable: $backend" >&2; exit 1; }

# Electron passes the same variables; the user-data directory keeps config and
# caches out of the real home directory.
(
  cd "$work"
  ENSEMBL_GO_USER_DATA_DIR="$work/user-data" \
  ENSEMBL_GO_API_TOKEN="$token" \
    exec "$backend" --host 127.0.0.1 --port "$port"
) >"$log_file" 2>&1 &
pid=$!

# A --onefile build unpacks itself before Python starts, so allow a slow start.
for _ in $(seq 1 120); do
  if curl -fsS "$base/api/health" >/dev/null 2>&1; then
    break
  fi
  kill -0 "$pid" 2>/dev/null || fail "backend exited during startup"
  sleep 1
done
curl -fsS "$base/api/health" >/dev/null 2>&1 || fail "no /api/health response after 120 seconds"
pass "backend started and /api/health answers"

status="$(curl -s -o /dev/null -w '%{http_code}' "$base/api/config")"
[[ "$status" == "401" ]] || fail "/api/config without the token returned $status, expected 401"
status="$(curl -s -o /dev/null -w '%{http_code}' -H "x-ensembl-go-token: $token" "$base/api/config")"
[[ "$status" == "200" ]] || fail "/api/config with the token returned $status, expected 200"
pass "API token guard works"

# The viewer runs in an iframe, which cannot send headers, so it takes the token
# as a query parameter instead. The Mol* bundle is the part a build can miss.
for asset in viewer pdbe-molstar-plugin.js; do
  case "$asset" in
    viewer) url="$base/structure/viewer?token=$token" ;;
    *) url="$base/structure/assets/$asset?token=$token" ;;
  esac
  status="$(curl -s -o /dev/null -w '%{http_code}' "$url")"
  [[ "$status" == "200" ]] || fail "structure viewer '$asset' returned $status; the bundled viewer is incomplete"
done
pass "bundled structure viewer and Mol* plugin are served"

if [[ -x "$mafft_root/bin/mafft" ]]; then
  printf '>a\nACGTACGTAC\n>b\nACGTTCGTAC\n' >"$work/pair.fa"
  if ! MAFFT_BINARIES="$mafft_root/libexec/mafft" "$mafft_root/bin/mafft" --quiet "$work/pair.fa" >"$work/aligned.fa" 2>"$work/mafft.err"; then
    cat "$work/mafft.err" >&2
    fail "bundled MAFFT failed to run"
  fi
  [[ "$(grep -c '^>' "$work/aligned.fa")" == "2" ]] || fail "bundled MAFFT produced no alignment"
  pass "bundled MAFFT aligns sequences"
else
  echo "note: MAFFT is not bundled in this package; skipped the MAFFT check"
fi

echo "Backend smoke test passed."
