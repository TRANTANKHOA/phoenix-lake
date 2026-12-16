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
| `query` | `sql`, `database`, `row_limit?` | executes read-only; returns text rows (see limits) | read grant on database |
| `get_job` | `job_id` | status/result summary for a submitted async query | owner or admin (v1: admin-only) |

Deliberately excluded from v1: ingest, DDL, token/user management. The MCP
surface is read-first; write tools are a follow-up once field experience
says we want them.

## Safety rails

- **Read-only enforcement:** `query` wraps the SQL in DuckDB's
  read-only posture — the service gains a `/query` `read_only` flag that
  rejects writes at execution time (`SET enable_external_access=false` +
  statement-class check in the service). Belt: Phoenix strips
  multi-statement requests.
- **Row caps:** `row_limit` defaults 200, hard cap 1_000. Beyond the cap
  the response is truncated with an explicit notice row and the exact
  total (`row_count` from the engine). Full results stay retrievable via
  the async path.
- **Response size:** values truncated per-cell (4 KB) so a runaway text
  column can't blow the client's context.
- **Long queries:** `query` runs with the MCP-friendly sync budget
  (default 15 s). On overrun it flips to the existing async registry and
  returns the `job_id` plus instructions to call `get_job` — same
  machinery as the REST API, no new lifecycle.
- **Audit:** tool calls log `user_id`/`token_id` like every other
  authenticated request path.

## Protocol notes

- Session handling: stateless-per-request for v1 (Streamable HTTP allows
  it; `initialize` renegotiated per connection by clients is acceptable
  overhead at our scale). `Mcp-Session-Id` support deferred.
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

## Non-goals (v1)

Resources/prompts MCP primitives (tools only), stdio transport, write
tools, per-session streaming subscriptions (LiveView UI owns live views).
