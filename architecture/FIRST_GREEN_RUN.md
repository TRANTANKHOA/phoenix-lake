# Feature: M1 — First green test run

_Created 2026-12-01_

### Overview

Make all 39 integration tests in `tests/test_api.py` pass against a local
`docker-compose up` stack, then stop CI from skipping them. This completes the
critical path of `architecture/IMPLEMENTATION_HIERARCHY.md` (Phase 1 → 2 → 3 →
4, plus the Oban slice of Phase 5 that async query/ingest tests demand) and
flips the 37 `test-first` specs to `verified`.

The contract is already fixed from three directions — `docs/openapi.yaml`, the
39 anchored tests, and `specs/spec.yml` — so this milestone is pure
implementation. No new API surface is designed here.

**Definition of done**

1. `docker-compose up -d` then `python3 tests/test_api.py` → 39/39 green
2. CI `API Tests` job executes (the `curl -sf … || exit 0` skip guard removed)
3. Spec Gate green; all phase-2/phase-4 specs flipped `test-first → verified`;
   the 3 auth drafts stay `draft` (auth is M2)
4. `mix test` green in `app/`

### Architecture Decisions

- **Single DuckDB replica for M1.** Async job state (cancel, poll) lives in the
  DuckDB service's in-process registry; with the nginx round-robin LB a cancel
  could land on the wrong replica. `duckdb-2` and `duckdb-lb` move behind a
  `scale` compose profile; the app talks to `duckdb-1` directly. Horizontal
  read scaling (Phase 8 / `07-scaling-boundaries.md`) revisits this with
  Postgres-backed job state.
- **Compose port conflict fixed by moving the DuckDB service to HTTP :6321.**
  `postgres` and `duckdb-lb` both publish 5432 today — the stack cannot start.
  The DuckDB service speaks HTTP (Axum), not the Postgres wire protocol, so
  5432 was never right for it; `DUCKDB_PORT` in the app env follows.
- **Auth deferred to M2.** The test suite sends no tokens, so M1 runs the API
  unauthenticated on the private compose network (DuckDB trusts the control
  plane — per `AUTH_MODULE.md` that trust is the design anyway). SPEC-038..040
  remain `draft`.
- **Oban from the start, no in-memory job shortcuts.** The async, cancel and
  retry tests (API-021..025, API-031..037) need durable jobs; an in-memory
  registry would just be thrown away at M2.
- **Sync/async threshold enforced Phoenix-side.** Tests force the async path
  with `timeout_ms: 1`; the query controller forwards to DuckDB with that
  budget and converts overrun into an Oban job + 202.
- **Oban state → API status vocabulary mapping.** Oban's
  available/executing/completed/discarded/cancelled map to the contract's
  queued/running/succeed/failed/cancelled (+ `retrying` on retry enqueue),
  defined in one place in the job context.

### Implementation Tasks

#### Task 1: Compose repair + MinIO bootstrap
- **File**: `docker-compose.yml`, `nginx-duckdb.conf` (new, profile-gated), `duckdb-service/Dockerfile` (placeholder until Task 5)
- **Description**: make `docker-compose up` startable and provision storage.
- **Details**:
  - Move `duckdb-2` + `duckdb-lb` behind `profiles: ["scale"]`; delete the
    second 5432 publish
  - App env: `DUCKDB_HOST: duckdb-1`, `DUCKDB_PORT: 6321`; add
    `depends_on: minio: service_healthy`
  - MinIO images are gone from Docker Hub (Oct 2025) — S3 is now SeaweedFS
    4.56 (`server -s3`, gateway :8333) with an `s3-init` one-shot
    (aws-cli 2.42.2) creating bucket `phoenix-lake` + `staging/` prefix
  - `nginx-duckdb.conf`: simple upstream over the two duckdb services (used
    only under the `scale` profile)
- **Status**: complete
- **Depends on**: none

#### Task 2: Ecto migrations + app metadata schema
- **File**: `app/priv/repo/migrations/*`, `app/priv/repo/seeds.exs`
- **Description**: Postgres schema for metadata + Oban.
- **Details**:
  - `databases`, `tables`, `columns` metadata tables (names match the CRUD
    contract in `docs/openapi.yaml`)
  - Oban jobs table via `Oban.Migrations`
  - Seed the three DuckLake catalog rows (landing, refining, reporting)
  - DuckLake catalog ATTACH happens in the DuckDB service boot (Task 5), not
    here
- **Status**: complete
- **Depends on**: none

#### Task 3: Phoenix core `lib/`
- **File**: `app/lib/phoenix_lake/{application.ex, repo.ex}`, `app/lib/phoenix_lake_web/{endpoint.ex, router.ex, telemetry.ex, controllers/health_controller.ex, controllers/fallback_controller.ex}`
- **Description**: the missing application — endpoint, `/v1` JSON pipeline,
  health, error shaping.
- **Details**:
  - Router: `/v1` scope with `accepts: ["json"]`; health route first
  - Error JSON: 400 for malformed JSON (API-038), 404 for unknown route
    (API-039), matching openapi error shapes
  - Application supervisor: Repo + Oban (queues `interactive`, `ingest`;
    `transform`/`maintenance` can wait)
  - Makes `mix test` compile; greens `health_controller_test.exs`
- **Status**: complete
- **Depends on**: 2

#### Task 4: Metadata CRUD (databases, tables)
- **File**: `app/lib/phoenix_lake/catalog.ex` (context), `app/lib/phoenix_lake/schemas/*.ex`, `app/lib/phoenix_lake_web/controllers/{database_controller,table_controller}.ex`
- **Description**: full CRUD for databases and tables against Postgres
  metadata.
- **Details**:
  - Validation → 400: missing name (API-007), missing columns (API-019)
  - Unknown id → 404: API-005, API-010, API-015, API-018
  - Echo rules per contract: created resource echoes name/database/columns
  - Greens controller tests + API-003..019, API-038, API-039
- **Status**: complete
- **Depends on**: 3

#### Task 5: DuckDB service v0
- **File**: `duckdb-service/{Cargo.toml, Dockerfile, src/main.rs, src/query.rs, src/jobs.rs, src/catalog.rs}`
- **Description**: minimal Rust/Axum compute service — the longest pole.
- **Details**:
  - `POST /query` — execute SQL, return `{columns, rows, row_count}` honoring
    a timeout budget; `SELECT 1` and `generate_series` must work against the
    landing attachment
  - `POST /jobs` / `GET /jobs/:id` / `POST /jobs/:id/cancel` — in-process
    registry (single replica, per decisions)
  - Boot: ATTACH DuckLake catalogs (landing/refining/reporting) on Postgres +
    MinIO endpoint (http, path-style)
  - Memory/thread limits from env (compose already sets them)
  - Update Task 1's placeholder Dockerfile (multi-stage rust build)
- **Status**: complete
- **Depends on**: 1, 2

#### Task 6: Query + job endpoints (Oban wiring)
- **File**: `app/lib/phoenix_lake_web/controllers/{query_controller,job_controller}.ex`, `app/lib/phoenix_lake/workers/query_worker.ex`, `app/lib/phoenix_lake/duckdb_client.ex`
- **Description**: wire the API layer to the data plane.
- **Details**:
  - Sync path: forward with `timeout_ms`; overrun → enqueue Oban job, return
    202 + `job_id` (API-021)
  - `GET /query/:job_id` poll → terminal `succeed` + `result` (API-023);
    unknown id → 404 (API-025)
  - Cancel (API-024), `/job` listing + status/queue filters (API-031..033),
    get (API-034), unknown 404 (API-035), cancel (API-036), retry (API-037)
  - Status mapping module (Oban → queued/running/succeed/failed/cancelled/
    retrying) in one place
- **Status**: complete
- **Depends on**: 5

#### Task 7: Ingest pipeline
- **File**: `app/lib/phoenix_lake_web/controllers/ingest_controller.ex`, `app/lib/phoenix_lake/workers/ingest_worker.ex`, `app/lib/phoenix_lake/s3.ex`
- **Description**: Parquet upload → staging → landing.
- **Details**:
  - Multipart to MinIO `staging/`, 202 + `job_id` (API-026); missing file →
    400/422 (API-027)
  - Worker: read Parquet from staging, register into the landing catalog
    table, report row counts
  - Status poll (API-028), cancel (API-029), unknown 404 (API-030)
- **Status**: complete
- **Depends on**: 5, 6

#### Task 8: CI unskip + verified flip + doc sync
- **File**: `.github/workflows/api-tests.yml`, `specs/spec.yml`, `README.md`
- **Description**: close the loop.
- **Details**:
  - api-tests.yml: build + start the compose stack (app + duckdb-service),
    remove the `exit 0` skip guard
  - Flip spec statuses per green aspect (`test-first → verified`), re-render
    `specs/spec.html` in the same commit (Spec Gate enforces freshness)
  - README: add `specs/` + `scripts/` to the project structure table
- **Status**: complete
- **Depends on**: 4, 6, 7

### Checkpoints

| After | Command | Tests green |
|---|---|---|
| Task 4 | `python3 tests/test_api.py -k "health or database or table or Errors"` — plus `pytest -k invalid_json/unknown_path` | 21/39 |
| Task 6 | `-k "query or job"` | 34/39 |
| Task 7 | `-k ingest` | 39/39 |
| Task 8 | full suite in CI | done |


### Testing Strategy

- The contract suites already exist — no new tests authored in M1:
  `tests/test_api.py` (39 anchored, spec-linked), `app/test/*_controller_test.exs`
  (5 files), `validate_openapi.py`
- Per task: `cd app && mix test` after each Phoenix task; compose-up +
  `-k <group>` slice at each checkpoint
- Spec Gate (`specs.yml` workflow) before every push; it fails on uncovered
  test ids and stale `spec.html`
- Order risk to watch: DuckDB service (Task 5) is the longest pole — start it
  in parallel with Tasks 2–4 if sequencing allows

### Integration Points

- `docs/openapi.yaml` is the response-shape contract — implementation reads
  from it, never invents shapes; `validate_openapi.py` guards it
- `specs/spec.yml` phase badges (2/4) track IMPLEMENTATION_HIERARCHY progress;
  Task 8's status flip is the dashboard going green
- `architecture/ducklake-control-plane/03-duckdb-service.md` and
  `06-data-flows.md` govern the service's internal design; deviate only with
  a note back into those docs
- Phase 6–8 (LiveView UI, dbt, hardening) are explicitly out of scope for M1
