#!/usr/bin/env bash
# One-command local stack (M4 local ergonomics):
#   bin/dev.sh          start containers + app on :4010
#   bin/dev.sh stop     stop the app (containers keep running)
# Port 4010 because 4000 is squatted by the Firebase emulator on this machine.
set -euo pipefail
cd "$(dirname "$0")/.."

PORT="${PORT:-4010}"
APP_URL="http://localhost:${PORT}"

wait_http() { # url label
  for i in $(seq 1 60); do
    curl -sf -o /dev/null "$1" && { echo "✓ $2 up ($1)"; return 0; }
    sleep 1
  done
  echo "✗ $2 never came up: $1" >&2; return 1
}

if [ "${1:-}" = "stop" ]; then
  PID=$(lsof -t -nP -iTCP:$PORT -sTCP:LISTEN 2>/dev/null || true)
  if [ -n "$PID" ]; then
    # mix spawns a child beam — walk the process group
    pkill -P "$PID" 2>/dev/null || true
    kill "$PID" 2>/dev/null || true
    echo "stopped app (pid $PID)"
  else
    echo "app not running"
  fi
  exit 0
fi

echo "→ containers"
docker compose up -d --wait postgres s3 s3-init duckdb-1

echo "→ vendored assets"
(cd app && mix assets.vendor >/dev/null)

if curl -sf -o /dev/null "$APP_URL/v1/health"; then
  echo "✓ app already running ($APP_URL)"
else
  echo "→ app on :$PORT"
  (cd app && PORT=$PORT nohup mix phx.server > /tmp/phx_server.log 2>&1 &)
fi

wait_http "$APP_URL/v1/health" "app"
echo
echo "  API      $APP_URL/v1"
echo "  UI       $APP_URL/         (login with a dev token, e.g. admin)"
echo "  MCP      $APP_URL/v1/mcp"
echo "  logs     /tmp/phx_server.log"
