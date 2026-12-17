# Feature: M3 — MCP server

_Created 2026-12-16_

### Overview

Implement `architecture/MCP_SERVER.md`: a Streamable-HTTP MCP endpoint
(`POST /v1/mcp`) exposing the lakehouse to AI assistants — schema
exploration and read-only querying over the same tokens and grants the
REST API uses. Tools-first; the UI milestone shifts to M4.

**Definition of done**

1. `initialize` → `tools/list` → `tools/call` handshake works over
   `POST /v1/mcp` with Bearer auth (401 without)
2. Catalog tools (list_databases, list_tables, describe_table) +
   query tool with row caps, per-cell truncation, and read-only
   enforcement at the DuckDB service
3. Long queries flip to the async registry and return a pollable job_id
4. pytest TestMCP + spec entries green; CI green
5. Dogfood: endpoint registered in the user's ZCode config (with
   approval) and used against the dev stack from a real session

### Architecture Decisions

- `hermes_mcp` for protocol plumbing (Phoenix-native, maintained);
  hand-rolled JSON-RPC only as fallback
- Read-only enforced in the duckdb-service (new `read_only` field on
  POST /query → statement-class check), not just string-filtered in
  Phoenix — the data plane is the trust boundary
- No new permissions model: M2 roles/grants authorize every tool call
- Stateless requests for v1; `Mcp-Session-Id` deferred

### Implementation Tasks

#### Task 1: hermes_mcp endpoint + auth wiring
- **File**: `app/mix.exs`, `app/lib/phoenix_lake_web/controllers/mcp_controller.ex` (or hermes plug), `app/lib/phoenix_lake_web/router.ex`
- **Description**: POST /v1/mcp behind the same :api_auth pipeline; initialize/tools plumbing; JSON-RPC error shape.
- **Status**: done (local 2026-12-16)
- **Depends on**: none (M2 Tasks 1-4 merged)

#### Task 2: Catalog tools
- **File**: `app/lib/phoenix_lake/mcp/tools.ex`
- **Description**: list_databases / list_tables / describe_table over PhoenixLake.Catalog with read-grant checks.
- **Status**: done (local 2026-12-16)
- **Depends on**: 1

#### Task 3: Service read_only flag
- **File**: `duckdb-service/src/main.rs`, `src/query.rs`
- **Description**: POST /query accepts `read_only`; rejects write-class statements (INSERT/CREATE/UPDATE/DELETE/DROP/COPY/ATTACH…) before execution; unit-verified via service curls.
- **Status**: done (local 2026-12-16; unit tests in main.rs + live curls)
- **Depends on**: none

#### Task 4: query tool + async flip + get_job
- **File**: `app/lib/phoenix_lake/mcp/tools.ex`
- **Description**: query tool with row_limit (default 200, cap 1000), 4KB cell truncation, 15s sync budget → async job_id + get_job tool; DuckdbClient passes read_only.
- **Status**: done (local 2026-12-16; sync budget 4s — hermes plug→transport call is 5s)
- **Depends on**: 2, 3

#### Task 5: Tests + specs + CI
- **File**: `tests/test_api.py` (TestMCP, API-051+ anchors), `specs/spec.yml`
- **Description**: handshake/tools-list/401/viewer-query/grant-denied/row-cap tests; MCP-aspect specs linked; full local suite + CI green.
- **Status**: local green (11 TestMCP tests, 61/61 suite, 36/36 mix, specs 57) — CI run pending
- **Depends on**: 4

#### Task 6: Dogfood — use it from a real client
- **File**: user's ZCode MCP config (approval required)
- **Description**: register the dev endpoint, ask real questions against seeded + ingested data, record findings; docs sync (MCP page in docs/, README structure).
- **Status**: done 2026-12-17 — registered in user ZCode config (approved); verified with the official Python MCP SDK after fixing hermes GET-SSE/202 interop (GET now 405 via Plugs.MCPEntry). Desktop app needs a restart to pick up the config entry (boot-time snapshot).
- **Depends on**: 5

### Testing Strategy

- Raw JSON-RPC over HTTP in pytest — no MCP client SDK needed
- Negative: 401 no-token, grant-denied query (403-shaped tool error),
  write-statement rejection through read_only
- Row-cap and cell-truncation verified on a wide/large result

### Integration Points

- M2 tokens/grants authorize tools; MCP adds no permission surface
- Async flip reuses the M1 jobs registry — MCP is just another client
- M4 (UI + session auth) follows; MCP_RESOURCE/prompt primitives stay
  non-goals for v1
