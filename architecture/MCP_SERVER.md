# MCP Server Design

Expose Phoenix Lake to AI assistants via the **Model Context Protocol** so
an agent can explore the lakehouse and answer questions with real data:
list databases, inspect table schemas, run read-only queries, track jobs —
all through the same control plane, tokens, and grants a human API client
uses. No parallel permission model, no second query path.

## Positioning

- **Transport:** Streamable HTTP at `POST /v1/mcp` on the Phoenix app
  (JSON-RPC 2.0; responses as plain JSON). No stdio server — the platform
  is remote/multi-user; stdio wrappers can proxy this endpoint later.
- **Auth:** the M2 Bearer pipeline as-is (`Authorization: Bearer
  pk_live_…`). MCP HTTP clients pass headers natively. Roles apply: a
  viewer token explores and queries; editor/admin unlock write tools.
  `initialize` itself requires auth — no anonymous handshake.
- **Library:** `hermes_mcp` (Elixir-native, Phoenix/Plug integration,
  actively maintained, ~250k downloads). Fall back to hand-rolled
  JSON-RPC (the tools subset is small) only if integration fights us.

## Tool catalog (v1)

| Tool | Input | Behavior | Authorization |
|---|---|---|---|
| `list_databases` | — | names + descriptions from the catalog | any authenticated |
| `list_tables` | `database` | tables + row counts + column summaries (metadata only) | read grant on database |
| `describe_table` | `database`, `table` | full column schema (name/type/nullable) | read grant on database |
| `table_stats` | `database`, `table` | live row count + per-column type/null count, computed against DuckDB (not the registry — honest for unregistered tables) | read grant on database |
| `list_snapshots` | `database`, `row_limit?` | DuckLake snapshot history: id, commit time, tables touched; time-travel via query with `AT (VERSION => n)` | read grant on database |
| `query` | `sql`, `database`, `row_limit?` | executes read-only; returns text rows (see limits); `AT (VERSION => n)` time-travel syntax accepted | read grant on database |
| `query_explain` | `sql`, `database` | the query plan without executing; runtime stats via query with `EXPLAIN ANALYZE SELECT ...` | read grant on database |
| `get_job` | `job_id` | status/result summary for a job by id | read grant on the job's database (same rule as REST /v1/job) |
| `list_jobs` | `status?`, `kind?`, `database?`, `limit?` | recent jobs scoped to databases the caller can read | read grant (scoped listing, SPEC-062 rule) |

Deliberately excluded from v1: ingest, DDL, token/user management. The MCP
surface is read-first; write tools are a follow-up once field experience
says we want them.

## Safety rails

- **Read-only enforcement:** the service's `/query` and `/jobs` accept a
  `read_only` flag that rejects write-class statements BEFORE execution
  (first-keyword gate + `WITH`-hidden-write scan + comment stripping +
  no multi-statements). `SET enable_external_access=false` was rejected
  for this — it would break lake reads entirely, since DuckLake fetches
  Parquet over S3. Belt: the MCP path always sends `read_only: true`,
  and it rides through the async flip in the Oban args.
  Two payload-classification hardenings (dogfood finding, 2026-12-31,
  verified live before the fix): DuckDB **executes the statement behind
  `EXPLAIN ANALYZE`** — the explained payload is classified like any
  other statement, so `EXPLAIN ANALYZE DELETE` is rejected instead of
  deleting rows; and `EXECUTE` is write-class, so a `PREPARE`d write
  cannot be run on the shared connection.
- **Row caps:** `row_limit` defaults 200, hard cap 1_000. Beyond the cap
  the response is truncated with an explicit notice row and the exact
  total (`row_count` from the engine). Full results stay retrievable via
  the async path.
- **Response size:** values truncated per-cell (4 KB) so a runaway text
  column can't blow the client's context.
- **Long queries:** `query` runs with a 4 s sync budget (hermes' plug
  hardcodes a 5 s plug→transport `GenServer.call` — the design's 15 s
  would die at the transport layer). On overrun it flips to the existing
  async registry and returns the `job_id` plus instructions to call
  `get_job` — same machinery as the REST API, no new lifecycle.
- **Audit:** tool calls log `user_id`/`token_id` like every other
  authenticated request path.

## Protocol notes

- Session handling: stateless-per-request for v1 (Streamable HTTP allows
  it; `initialize` renegotiated per connection by clients is acceptable
  overhead at our scale). `Mcp-Session-Id` support deferred.
- **GET → 405** (dogfood finding, 2026-12-17): hermes 0.14.1 routes
  request responses through a standalone SSE GET stream when one is
  open, answering the POST with 202 — official SDKs reject that.
  `PhoenixLakeWeb.Plugs.MCPEntry` returns 405 for GET (spec-permitted),
  keeping every client on inline-JSON POSTs. Verified with the official
  Python MCP SDK (initialize → tools/list → tools/call round-trip).
- `tools/list` advertises the catalog with JSON-Schema inputs derived
  from the tool definitions.
- Errors: JSON-RPC errors for protocol misuse; tool-level failures as
  `isError: true` content with the human-readable message.

## Test & dogfood plan

- Integration: raw JSON-RPC over HTTP in the pytest suite (`TestMCP`
  class, anchored ids) — initialize handshake, tools/list shape, 401
  without token, viewer query on landing, grant-denied query, row-cap
  truncation.
- Specs: MCP aspect entries linking those tests.
- Dogfood (the real point): register the endpoint as an MCP server in
  the user's ZCode client config against the dev stack, then ask
  questions about the seeded data through a session — the platform used
  by the exact kind of client it was built for. User config changes
  happen only on explicit approval.

## Known v1 limitations (from the M2+M3 self-review)

- **Cross-database SQL**: the grant check authorizes the `database`
  argument; the SQL text could still fully-qualify another catalog. The
  MCP query tool rejects word-bounded references to other database
  prefixes as defense-in-depth; the real fix (per-database ATTACH
  posture) is future work. The REST API carries the same gap for human
  callers — same fix applies there.
- **Concurrent sessions** (measured 2026-12-31): four interleaved MCP
  sessions all succeed with no cross-session errors or deadlocks; tool
  calls do NOT block each other in the app, but execution serializes at
  the data plane (single DuckDB connection): 4 concurrent ~0.8s-engine
  queries finished in ~3.9s wall (≈ the sum of engine times, engine
  times flat). Fine at dev scale; a connection pool in duckdb-service
  is the follow-up if concurrency bites.
- ~~`read_only` is lost on REST retry~~ CLOSED: `read_only` persists on
  the job row and `QueryWorker` prefers it (Oban args consulted only
  for pre-migration in-flight jobs); the job payloads expose the flag
  so the posture is observable — regression-tested end to end
  (flip → cancel → retry keeps `read_only: true` and succeeds).
- **Service restarts** (probed 2026-12-31): a duckdb-service bounce
  loses nothing — catalogs re-attach (`ATTACH IF NOT EXISTS`), the
  read-only guard holds (it is per-request, not per-attach), and
  snapshot history stays readable. In-flight jobs are swept to failed
  by the JobSweeper; retry them (posture preserved per above).

## Non-goals (v1)

Resources/prompts MCP primitives (tools only), stdio transport, write
tools, per-session streaming subscriptions (LiveView UI owns live views).
