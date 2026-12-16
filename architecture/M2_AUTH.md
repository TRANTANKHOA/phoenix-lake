# Feature: M2 — Authentication and grants

_Created 2026-12-16_

### Overview

Implement the token half of `architecture/AUTH_MODULE.md`: Bearer-token
authentication for the whole `/v1` API plus role/grant authorization, fully
covered by tests and specs. Interactive IdP login (Assent, session cookies,
SPEC-040) stays deferred to M3 — it needs real IdP credentials and a UI, and
the token path is independently valuable (CI, dbt runners, service accounts).

**Definition of done**

1. Every `/v1` endpoint except `/health` returns 401 without valid
   credentials (SPEC-038, flips draft → verified)
2. `pk_live_…` Bearer tokens authenticate via prefix lookup + bcrypt verify,
   honoring expiry, user-active, and revocation (SPEC-039, flips draft →
   verified)
3. Roles and grants enforced: viewer read-only, editor needs write grants,
   admin bypasses; wildcard `*` semantics per AUTH_MODULE
4. Existing 39 integration tests green **with** auth on (CI exercises the
   real authenticated path — no auth bypass flag)
5. New auth/grant specs added and linked; Spec Gate green

### Architecture Decisions

- **Seeded deterministic dev tokens instead of an issuance API.** The 39
  existing tests (and CI) need credentials. Seeds create scenario
  identities — `svc_admin` (admin), `svc_editor` (editor, grants on
  landing), `svc_viewer` (viewer, read grant on landing only) — each with a
  fixed dev token derived from a documented dev key. Dev-trust-domain only
  (same posture as minioadmin/minioadmin); a token-management API + UI
  belongs with M3's user surface. Tests pick tokens via `AUTH_TOKEN` /
  role-specific env vars with the seeded defaults.
- **Health stays unauthenticated** — it is the compose/CI liveness probe.
  AUTH_MODULE's router sketch pipes `/health` through the authed `:api`
  pipeline; SPEC-038 (and operational sanity) wins. Noted as a doc fix.
- **Session-cookie auth path: implemented as a stub.** The Auth plug keeps
  the doc's three-branch `cond`, but the session branch is M3 (IdP).
  Bearer-only in M2 keeps the plug honest without dead complexity.
- **bcrypt via `bcrypt_elixir`** (comeonin port), per the doc's D1: prefix
  lookup (fast, narrows to one row) + `verify_pass` (constant-time).
- **Grant enforcement points:** query/ingest/table-CRUD check data-plane
  grants (read/write on database+table); database-CRUD and token-adjacent
  operations are admin-only. Jobs listing/poll is authenticated-read (the
  registry is not user-partitioned yet — noted for M3+).
- **last_used_at (D5)** updated on each validation (fire-and-forget update,
  not blocking the request path on failure).

### Implementation Tasks

#### Task 1: Accounts schemas + migration + seeds
- **File**: `app/priv/repo/migrations/*create_accounts*`, `app/lib/phoenix_lake/accounts/{user,token,grant}.ex`, `app/lib/phoenix_lake/accounts.ex`, `app/mix.exs` (bcrypt dep), `app/priv/repo/seeds.exs`
- **Description**: users/tokens/grants tables exactly per AUTH_MODULE (unique email, prefix index, grants unique constraint); `Accounts` context with token creation (key generation `pk_live_<48>`, bcrypt hash, prefix) and `granted?/4` wildcard matcher; seeds create the three scenario identities with deterministic dev tokens and grants.
- **Status**: open
- **Depends on**: none

#### Task 2: Auth plug + router wiring + 401s
- **File**: `app/lib/phoenix_lake_web/plugs/auth.ex`, `app/lib/phoenix_lake_web/router.ex`
- **Description**: Bearer extraction, prefix lookup + bcrypt verify + expiry + active checks per the doc's plug; session branch stubbed for M3; `/health` outside auth; `:api` pipeline gains the plug; 401 body uses the doc's `{error: {code, message}}` shape.
- **Status**: open
- **Depends on**: 1

#### Task 3: Authorize plug + per-route permissions
- **File**: `app/lib/phoenix_lake_web/plugs/authorize.ex`, router scope options
- **Description**: role/grant checks with wildcard `*` semantics; admin bypass; query → read on `database`, ingest/table-CRUD → write on database+table, database-CRUD → admin; 403 shape per doc; last_used_at touch on successful auth.
- **Status**: open
- **Depends on**: 2

#### Task 4: Test + spec wave
- **File**: `tests/test_api.py` (auth header in `api()`, new TestAuth + TestGrants classes with `# id:` anchors), `app/test/support/conn_case.ex` (auth helper), `specs/spec.yml`, `specs/spec.html`
- **Description**: every existing test authenticates as admin; new tests: 401 missing/invalid/expired/revoked token, viewer 403 on write, editor 403 outside granted database, wildcard grant allows, admin bypass; SPEC-038/039 flip to verified, SPEC-040 stays draft; new grant/403 specs SPEC-041+; render in-commit.
- **Status**: open
- **Depends on**: 3

#### Task 5: Full verification + CI green
- **File**: none new
- **Description**: 39 + ~10 new integration tests green against the containerized stack (seeds provide tokens); mix suite green (ConnCase authenticates); Spec Gate + API Tests green on push.
- **Status**: open
- **Depends on**: 4

### Testing Strategy

- Integration (pytest): new `TestAuth` (401 paths, token lifecycle) and
  `TestGrants` (403/allow matrix across roles) with anchored ids; the
  existing `api()` helper gains the Bearer header so all 39 tests exercise
  authenticated calls
- Controller (mix): ConnCase setup inserts the admin token row (sandbox
  rolls back) and requests carry the header
- Negative-path honesty: expired/revoked tokens are real rows in the test
  DB, not mocks

### Integration Points

- `AUTH_MODULE.md` is the design contract — plugs, flows, D1–D6 decisions
  implemented as written except where this plan notes deviations (health,
  session stub)
- CI's `migrate_and_seed` release eval picks up token seeds automatically;
  pytest env defaults to the seeded admin token
- M3 (later): Assent IdP login + session branch + token-management UI +
  user-partitioned job registry; SPEC-040 stays draft until then
