#!/usr/bin/env bash
# Fully-native dev stack — zero Docker (user directive: local-only now;
# docker compose / AWS / Kubernetes come later, the compose files stay).
#
#   bin/dev-native.sh start    bring up postgres + seaweedfs + duckdb-service + app
#   bin/dev-native.sh stop     stop everything (data/ survives)
#   bin/dev-native.sh status   what's running
#
# Ports are the SIDE-BY-SIDE family (55432/8334/6322/4012) so this stack
# can run while `docker compose up` owns the compose ports (5432/8333/6321/
# 4010). app/config/dev.exs reads PGPORT_DEV / DUCKDB_PORT_DEV /
# S3_ENDPOINT_DEV for exactly this. Everything lives under ./data/
# (gitignored): the pg cluster, weed volumes, pidfiles, logs.
#
# prerequisites: brew postgresql@17 + seaweedfs, rust toolchain (one-time:
# `brew install postgresql@17 seaweedfs` — the service binary is cargo-built
# here if missing).
set -euo pipefail
cd "$(dirname "$0")/.."

PG_PORT="${PG_PORT:-55432}"
WEED_S3_PORT="${WEED_S3_PORT:-8334}"
WEED_MASTER_PORT="${WEED_MASTER_PORT:-19333}"
WEED_VOLUME_PORT="${WEED_VOLUME_PORT:-18080}"
SERVICE_PORT="${SERVICE_PORT:-6322}"
APP_PORT="${APP_PORT:-4012}"

DATA="data"
PIDS="$DATA/pids"
LOGS="$DATA/logs"
mkdir -p "$DATA" "$PIDS" "$LOGS"

listening() { lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; }
pidfile_alive() {
  local pf="$1"
  [ -f "$pf" ] && kill -0 "$(cat "$pf")" 2>/dev/null
}
wait_http() { # url label
  for _ in $(seq 1 60); do
    curl -sf -o /dev/null "$1" && { echo "✓ $2 up ($1)"; return 0; }
    sleep 1
  done
  echo "✗ $2 never came up: $1 (see $LOGS)" >&2
  return 1
}

stop_one() { # pidfile label
  local pf="$1" label="$2"
  if pidfile_alive "$pf"; then
    kill "$(cat "$pf")" 2>/dev/null || true
    for _ in $(seq 1 10); do pidfile_alive "$pf" || break; sleep 1; done
    pidfile_alive "$pf" && kill -9 "$(cat "$pf")" 2>/dev/null || true
    echo "✓ $label stopped"
  else
    echo "- $label not running"
  fi
  rm -f "$pf"
}

start_postgres() {
  listening "$PG_PORT" && { echo "- postgres already on :$PG_PORT"; return 0; }
  if [ ! -d "$DATA/pg" ]; then
    initdb -U postgres -E UTF8 -D "$DATA/pg" >/dev/null
    # trust locally: dev-only cluster on a non-default port
    cat >>"$DATA/pg/pg_hba.conf" <<EOF
host all all 127.0.0.1/32 trust
host all all ::1/128 trust
EOF
  fi
  pg_ctl -D "$DATA/pg" -l "$LOGS/postgres.log" \
    -o "-p $PG_PORT -k $PWD/$DATA" start >/dev/null
  until pg_isready -h 127.0.0.1 -p "$PG_PORT" -q; do sleep 1; done
  psql -h 127.0.0.1 -p "$PG_PORT" -U postgres -tc \
    "SELECT 1 FROM pg_database WHERE datname='phoenix_lake_dev'" | grep -q 1 ||
    psql -h 127.0.0.1 -p "$PG_PORT" -U postgres -c "CREATE DATABASE phoenix_lake_dev" >/dev/null
  echo "✓ postgres up on :$PG_PORT (cluster $DATA/pg)"
}

start_weed() {
  listening "$WEED_S3_PORT" && { echo "- seaweedfs already on :$WEED_S3_PORT"; return 0; }
  mkdir -p "$DATA/weed"
  # weed has no global -port: each plane takes its own flag. Batch D:
  # the gateway RUNS WITH AUTH (deploy/s3.config.json) — unsigned
  # requests are denied, everything signs via SigV4.
  nohup weed server -s3 -dir="$DATA/weed" -volume.max=0 \
    -master.volumeSizeLimitMB=1024 \
    -s3.config="$PWD/deploy/s3.config.json" \
    -s3.port="$WEED_S3_PORT" -master.port="$WEED_MASTER_PORT" \
    -volume.port="$WEED_VOLUME_PORT" \
    >"$LOGS/weed.log" 2>&1 &
  echo $! >"$PIDS/weed.pid"
  wait_http "http://localhost:$WEED_MASTER_PORT/cluster/status" seaweedfs
  # bucket + staging prefix (compose's s3-init equivalent); unsigned requests
  # are accepted, creation is idempotent
  printf 's3.bucket.create -name phoenix-lake\n' |
    weed shell -master="localhost:$WEED_MASTER_PORT" 2>&1 | grep -q "already exists" ||
    true
  echo "✓ s3 bucket phoenix-lake ready (SigV4 required)"

  # dev-trust keys shared with the service + app (deploy/s3.config.json);
  # exported so the later launches inherit them
  export S3_ACCESS_KEY="${S3_ACCESS_KEY:-minioadmin}"
  export S3_SECRET_KEY="${S3_SECRET_KEY:-minioadmin}"
}

start_service() {
  listening "$SERVICE_PORT" && { echo "- duckdb-service already on :$SERVICE_PORT"; return 0; }
  local bin="duckdb-service/target/release/duckdb-service"
  if [ ! -x "$bin" ]; then
    echo "• building $bin (first run takes a few minutes)"
    cargo build --release --manifest-path duckdb-service/Cargo.toml
  fi
  DUCKDB_HTTP_PORT="$SERVICE_PORT" \
  DUCKDB_MEMORY_LIMIT="${DUCKDB_MEMORY_LIMIT:-2GB}" \
  DUCKDB_THREADS="${DUCKDB_THREADS:-4}" \
  POSTGRES_PORT="$PG_PORT" \
  S3_ENDPOINT="http://localhost:$WEED_S3_PORT" \
    nohup "$bin" >"$LOGS/duckdb-service.log" 2>&1 &
  echo $! >"$PIDS/duckdb-service.pid"
  wait_http "http://localhost:$SERVICE_PORT/health" duckdb-service
}

start_app() {
  listening "$APP_PORT" && { echo "- app already on :$APP_PORT"; return 0; }
  (
    cd app
    # migrate + seed (both idempotent) before boot — a fresh cluster
    # needs the dev identities for authenticated calls
    PGPORT_DEV="$PG_PORT" mix ecto.migrate >/dev/null
    PGPORT_DEV="$PG_PORT" mix ecto.seed >/dev/null 2>&1 ||       PGPORT_DEV="$PG_PORT" mix run priv/repo/seeds.exs >/dev/null
    PGPORT_DEV="$PG_PORT" DUCKDB_PORT_DEV="$SERVICE_PORT" \
    S3_ENDPOINT_DEV="http://localhost:$WEED_S3_PORT" PORT="$APP_PORT" \
      nohup mix phx.server >"../$LOGS/app.log" 2>&1 &
    echo $! >"../$PIDS/app.pid"
  )
  wait_http "http://localhost:$APP_PORT/v1/health" "phoenix app"
}

cmd="${1:-start}"
case "$cmd" in
  start)
    start_postgres
    start_weed
    start_service
    start_app
    echo ""
    echo "native stack up: BASE_URL=http://localhost:$APP_PORT/v1"
    echo "logs in $LOGS, stop with: bin/dev-native.sh stop"
    ;;
  stop)
    stop_one "$PIDS/app.pid" "phoenix app"
    stop_one "$PIDS/duckdb-service.pid" "duckdb-service"
    stop_one "$PIDS/weed.pid" "seaweedfs"
    pg_ctl -D "$DATA/pg" -l "$LOGS/postgres.log" -m fast stop >/dev/null 2>&1 \
      && echo "✓ postgres stopped" || echo "- postgres not running"
    ;;
  status)
    for spec in "postgres:$PG_PORT" "seaweedfs:$WEED_S3_PORT" "duckdb-service:$SERVICE_PORT" "app:$APP_PORT"; do
      name="${spec%%:*}" port="${spec##*:}"
      listening "$port" && echo "✓ $name on :$port" || echo "✗ $name down"
    done
    ;;
  *)
    echo "usage: bin/dev-native.sh {start|stop|status}" >&2
    exit 1
    ;;
esac
