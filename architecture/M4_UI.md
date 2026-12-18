# Feature: M4 — UI (LiveView dashboard)

_Created 2026-12-17. Source of truth: architecture/UI_DESIGN.md._

### Overview

The browser surface: session auth + the six LiveViews (Dashboard, Query,
Datasets, Table, Jobs, Ingest) per UI_DESIGN.md. Local-first — everything
runs on the dev stack (:4010 + compose), no deploy step.

**Definition of done**

1. Login (API-token based, session cookie) gates every page; logout works
2. Dashboard with stats + health + active jobs; Query builder with sync +
   async poll results; Datasets browser + Table detail (schema, stats,
   recent ingestions); Job monitor with cancel/retry; Ingest upload with
   live status
3. Grant-gated actions (viewer read-only; ingest for editors+)
4. mix tests for the auth flow + key LiveViews; specs updated; CI green

### Scope cuts (v1, honest)

- IdP/OAuth login (needs real credentials) — token login instead
- Snapshot time-travel (needs DuckLake catalog queries) — deferred
- CSV/Parquet export — deferred
- PubSub live push — 2-5s polling (follow-up to wire topics)

### Implementation Tasks

#### Task 1: P1 hardening + local ergonomics
- read_only persisted on the job row (migration; worker + retry read it)
- cross-database guard on REST /v1/query for non-admin callers
- bin/dev.sh: containers + app :4010 + health waits, one command

#### Task 2: Session auth
- LoginLive: token paste + seeded dev identities (dev convenience)
- Plugs.Auth session branch: session-stored user_id/token_id lookup
- logout; :browser pipeline with fetch_session/flash + protect_from_forgery

#### Task 3: App shell
- Root layout, navbar with active state, app.css with UI_DESIGN tokens
- Router: browser pipeline + auth gate; /dev/dashboard (dev only)

#### Task 4: DashboardLive
- stat cards (databases/tables/queries/storage), health panel, active
  jobs, recent queries; 5s poll

#### Task 5: QueryLive
- database select, SQL editor, Run → sync-or-async flip with poll,
  results table (capped), recent query history

#### Task 6: DatasetsLive + TableLive
- database cards → table list → table detail (schema viewer, stats,
  recent ingestions); grant-gated actions

#### Task 7: JobsLive
- status/queue filters, 2s poll, cancel/retry, detail expansion

#### Task 8: IngestLive
- file upload (live_file_input or simple form), table name, job status
  poll with row counts

#### Task 9: Tests + specs + CI + docs sync
