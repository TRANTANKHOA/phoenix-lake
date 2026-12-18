<!-- Single-sourced: this file generates docs/auth.html via scripts/render_docs.py.
     Raw HTML (three html-only flow diagrams, schema/security spec rows, wildcard
      + role-precedence callouts, decision log, reading list) ported from the hand
     page 2026-12-19; the hand page's M2 status banner + seeded-token tables were
     condensed duplicates of md content updated in M2. Edit HERE, never in docs/. -->
# Auth Module Design

## Overview

<div class="diagram">
  <p class="diagram-title">Two auth paths, one authorization model</p>
  <div class="mermaid">
sequenceDiagram
    participant IdP as IdP
    participant Browser
    participant Phoenix
    participant Authorize
    participant DuckDB
    participant Postgres

    Note over Browser,IdP: Path 1: Interactive (OAuth2 / OIDC)
    Browser->>Phoenix: GET /auth/google
    Phoenix->>IdP: Assent.authorize_url
    IdP-->>Phoenix: 302 redirect
    Phoenix-->>Browser: 302 → IdP login
    Browser->>IdP: User authenticates
    IdP-->>Phoenix: callback?code=...
    Phoenix->>IdP: Assent.callback (exchange code)
    IdP-->>Phoenix: tokens + userinfo
    Phoenix->>Phoenix: find_or_create_user + role mapping
    Phoenix-->>Browser: session cookie

    Note over Browser,Phoenix: Path 2: API Token (Bearer)
    Browser->>Phoenix: POST /v1/query (Bearer pk_live_...)
    Phoenix->>Phoenix: extract token, bcrypt lookup, attach user + grants

    Note over Authorize,Postgres: Shared Authorization
    Phoenix->>Authorize: (user, database, table, permission)
    Authorize->>Postgres: check grants
    Postgres-->>Authorize: grants[]
    alt authorized
        Authorize-->>Phoenix: proceed
        Phoenix->>DuckDB: scoped query (no auth)
        DuckDB-->>Phoenix: results
        Phoenix-->>Browser: 200 OK
    else denied
        Authorize-->>Phoenix: deny
        Phoenix-->>Browser: 403 Forbidden
    end
  </div>
</div>

Two authentication paths that coexist:

1. **Interactive login** — browser-based, delegates to an identity provider
   (Google, WorkOS, Okta). Uses [Assent](https://hexdocs.pm/assent) library
   for multi-provider OAuth2/OIDC.
2. **API tokens** — programmatic access for CI, dbt runners, service accounts.
   No IdP involved.

Authorization (grants) is the same for both paths. DuckDB trusts the control
plane and never sees unauthenticated requests.

## Architecture

```
                          ┌─────────────────────────┐
                          │   Identity Provider      │
                          │   (Google / WorkOS / Okta)│
                          └────────────┬────────────┘
                                       │ OAuth2 / OIDC
                                       ▼
┌─────────────────────────────────────────────────────────────────┐
│  Phoenix Auth                                                   │
│                                                                 │
│  Path 1: Interactive (browser)                                  │
│  ├─ Assent strategy → IdP redirect → callback                   │
│  ├─ IdP provides: email, name, groups                           │
│  ├─ Phoenix finds/creates User, maps groups → role              │
│  └─ Session cookie for subsequent requests                      │
│                                                                 │
│  Path 2: API token (programmatic)                               │
│  ├─ Authorization: Bearer pk_live_...                           │
│  ├─ Hash lookup → user + grants                                 │
│  └─ No IdP, no session                                          │
│                                                                 │
│  Both paths → Authorize plug → Grant check → Controller         │
└─────────────────────────────────────────────────────────────────┘
                                    │
                                    ▼
                              Postgres
                         (users, tokens, grants)
```

## Schemas

### User

<div class="spec-rows" style="margin:0;">
        <div class="spec-row"><span class="spec-key">email</span><span class="spec-val">:string</span><span>unique, indexed</span></div>
        <div class="spec-row"><span class="spec-key">name</span><span class="spec-val">:string</span><span>from IdP or admin</span></div>
        <div class="spec-row"><span class="spec-key">role</span><span class="spec-val">enum</span><span>admin | editor | viewer</span></div>
        <div class="spec-row"><span class="spec-key">provider</span><span class="spec-val">:string</span><span>google | workos | okta | custom</span></div>
        <div class="spec-row"><span class="spec-key">provider_uid</span><span class="spec-val">:string</span><span>IdP's unique user ID</span></div>
        <div class="spec-row"><span class="spec-key">active</span><span class="spec-val">:boolean</span><span>default: true</span></div>
      </div>

```elixir
defmodule PhoenixLake.Accounts.User do
  use Ecto.Schema

  schema "users" do
    field :email, :string
    field :name, :string
    field :role, Ecto.Enum, values: [:admin, :editor, :viewer]
    field :provider, :string              # "google", "workos", "okta", "custom"
    field :provider_uid, :string          # IdP's unique user ID
    field :active, :boolean, default: true
    has_many :tokens, PhoenixLake.Accounts.Token
    has_many :grants, PhoenixLake.Accounts.Grant
    timestamps()
  end
end
```

Users can be provisioned two ways:
- **Admin creates** — local **service** accounts (API-token only; no password). Human sign-in is always via an IdP — the platform stores and verifies no passwords.
- **IdP auto-provisions** — on first OAuth login, matching by email

### Token (API Keys)

<div class="spec-rows" style="margin:0;">
        <div class="spec-row"><span class="spec-key">key_hash</span><span class="spec-val">:string</span><span>bcrypt — never plaintext</span></div>
        <div class="spec-row"><span class="spec-key">key_prefix</span><span class="spec-val">:string</span><span>first 8 chars for lookup</span></div>
        <div class="spec-row"><span class="spec-key">name</span><span class="spec-val">:string</span><span>"CI pipeline", "dbt runner"</span></div>
        <div class="spec-row"><span class="spec-key">scopes</span><span class="spec-val">:array</span><span>["read", "write"]</span></div>
        <div class="spec-row"><span class="spec-key">expires_at</span><span class="spec-val">:utc_datetime</span><span>optional expiration</span></div>
        <div class="spec-row"><span class="spec-key">last_used_at</span><span class="spec-val">:utc_datetime</span><span>updated on each validation</span></div>
      </div>

```elixir
defmodule PhoenixLake.Accounts.Token do
  use Ecto.Schema

  schema "tokens" do
    field :key_hash, :string           # bcrypt hash
    field :key_prefix, :string         # first 8 chars (pk_live_...)
    field :name, :string               # "CI pipeline", "dbt runner"
    field :scopes, {:array, :string}, default: ["read", "write"]
    field :expires_at, :utc_datetime           # persisted; default TTL 90 days (set at creation)
    field :last_used_at, :utc_datetime           # updated on each validation (D5)
    belongs_to :user, PhoenixLake.Accounts.User
    timestamps()
  end
end
```

**Key format:** `pk_live_<48 random chars>` — hash stored, prefix for ID only.

### Grant

<div class="info info-green">Wildcard examples: <code>database: "*", table: "*"</code> → full access. <code>database: "landing", table: "orders"</code> → only orders in landing.</div>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">database</span><span class="spec-val">:string</span><span>"landing", "refining", "reporting", or <code>*</code></span></div>
    <div class="spec-row"><span class="spec-key">table</span><span class="spec-val">:string</span><span>table name or <code>*</code> for all tables</span></div>
    <div class="spec-row"><span class="spec-key">permission</span><span class="spec-val">enum</span><span>read | write | admin</span></div>
  </div>

Row-level access control per dataset and optionally per table.

```elixir
defmodule PhoenixLake.Accounts.Grant do
  use Ecto.Schema

  schema "grants" do
    field :database, :string           # "landing", "refining", "reporting", or "*"
    field :table, :string              # table name or "*" for all tables
    field :permission, Ecto.Enum, values: [:read, :write, :admin]
    belongs_to :user, PhoenixLake.Accounts.User
    timestamps()
  end
end
```

**Wildcard semantics:**
- `database: "*", table: "*"` → full access to all databases
- `database: "landing", table: "*"` → all tables in landing
- `database: "landing", table: "orders"` → only orders in landing

## Roles

| Role | Can do |
|------|--------|
| `admin` | Full access. Manage users, tokens, grants. |
| `editor` | Read + write data. Create/drop tables. Cannot manage users. |
| `viewer` | Read-only. Can run queries but not ingest. |

Roles are checked at the controller level. Grants are checked at the
dataset/table level for fine-grained access. When an IdP user belongs to
multiple groups, the highest role wins: admin > editor > viewer.

## Authentication Flows

### Flow 1: Interactive Login (IdP)

<div class="diagram">
  <p class="diagram-title">OAuth2 / OIDC flow with Assent</p>
  <div class="mermaid">
sequenceDiagram
    participant Browser
    participant Phoenix
    participant IdP as IdP (External)
    participant Postgres

    Browser->>Phoenix: 1. GET /auth/google
    Phoenix->>IdP: 2. Assent.authorize_url()
    IdP-->>Phoenix: authorize_url + state
    Phoenix-->>Browser: 3. 302 redirect → IdP

    Browser->>IdP: 4. User authenticates
    IdP-->>Browser: 302 redirect → callback

    Browser->>Phoenix: 5. GET /auth/google/callback?code=...&state=...
    Phoenix->>IdP: 6. Assent.callback(code)
    IdP-->>Phoenix: access_token + userinfo

    Phoenix->>Postgres: 7. find_or_create_user(email, provider_uid)
    Postgres-->>Phoenix: user

    Phoenix->>Postgres: 8. fetch groups / directory sync
    Postgres-->>Phoenix: groups[]

    Phoenix->>Phoenix: 9. map groups → role
    Phoenix->>Postgres: 10. upsert session
    Phoenix-->>Browser: Set-Cookie: session=... (SameSite=Strict)
  </div>
</div>

```
┌──────────┐     ┌─────────┐     ┌──────────┐     ┌──────────┐
│  Browser  │     │ Phoenix  │     │  Assent   │     │   IdP    │
└─────┬────┘     └────┬────┘     └─────┬────┘     └────┬─────┘
      │               │                │                │
      │ 1. GET /auth/:provider         │                │
      │──────────────>│                │                │
      │               │                │                │
      │               │ 2. authorize_url(config)       │
      │               │──────────────>│                │
      │               │                │                │
      │               │ 3. {:ok, url, session_params}  │
      │               │<──────────────│                │
      │               │                │                │
      │  4. 302 redirect to IdP        │                │
      │<──────────────│                │                │
      │               │                │                │
      │  5. User logs in at IdP        │                │
      │───────────────────────────────────────────────>│
      │               │                │                │
      │  6. 302 redirect with code     │                │
      │<───────────────────────────────────────────────│
      │               │                │                │
      │  7. GET /auth/:provider/callback?code=...      │
      │──────────────>│                │                │
      │               │                │                │
      │               │ 8. callback(config, params, session_params)
      │               │──────────────>│                │
      │               │                │  9. exchange code for token
      │               │                │──────────────>│
      │               │                │  10. token    │
      │               │                │<──────────────│
      │               │                │                │
      │               │                │  11. fetch userinfo
      │               │                │──────────────>│
      │               │                │  12. userinfo │
      │               │                │<──────────────│
      │               │                │                │
      │               │ 13. {:ok, user, token}          │
      │               │<──────────────│                │
      │               │                │                │
      │               │ 14. find_or_create_user(email, groups)
      │               │──────┐        │                │
      │               │      │        │                │
      │               │<─────┘        │                │
      │               │                │                │
      │ 15. 302 redirect to /dashboard│                │
      │  + set session cookie         │                │
      │<──────────────│                │                │
      │               │                │                │
      │  16. GET /dashboard (session)  │                │
      │──────────────>│                │                │
      │               │ 17. validate session, attach user
      │               │──────┐        │                │
      │               │<─────┘        │                │
      │  18. 200 OK                   │                │
      │<──────────────│                │                │
```

**Key steps:**
- Step 2-3: Assent generates authorization URL + stores PKCE/state in session
- Step 8-12: Assent exchanges code, fetches userinfo via provider strategy
- Step 14: Phoenix maps IdP groups → role, creates/updates User record
- Step 15: Session cookie set for subsequent requests

### Flow 2: API Token Authentication

<div class="diagram">
  <p class="diagram-title">Token validation and grant check</p>
  <div class="mermaid">
sequenceDiagram
    participant SDK as SDK / CLI
    participant AuthPlug as Auth Plug
    participant AuthzPlug as Authorize Plug
    participant Controller
    participant Postgres
    participant DuckDB

    SDK->>AuthPlug: POST /v1/query (Bearer pk_live_...)

    Note over AuthPlug: Token validation
    AuthPlug->>AuthPlug: 1. extract token from header
    AuthPlug->>Postgres: 2. SELECT * FROM tokens WHERE key_prefix = prefix
    Postgres-->>AuthPlug: token row (key_hash, user_id, scopes)
    AuthPlug->>AuthPlug: 3. Bcrypt.verify + 4. check expires_at
    alt valid + not expired
        AuthPlug->>AuthPlug: 5. update last_used_at, attach user + grants
    else invalid/expired/missing
        AuthPlug-->>SDK: 401 Unauthorized
    end

    Note over AuthzPlug: Authorization check
    AuthzPlug->>AuthzPlug: 1. extract database + table from body
    AuthzPlug->>Postgres: 2. check grants (user_id, db, table, permission)
    Postgres-->>AuthzPlug: grants[]
    AuthzPlug->>AuthzPlug: 3. match role + permission
    alt authorized
        AuthzPlug->>Controller: 4. proceed
    else denied
        AuthzPlug-->>SDK: 403 Forbidden
    end

    Controller->>DuckDB: scoped query (no auth)
    DuckDB-->>Controller: results
    Controller-->>SDK: 200 OK
  </div>
</div>

```
┌──────────┐     ┌─────────┐     ┌──────────┐
│  Client   │     │ Phoenix  │     │ Postgres  │
└─────┬────┘     └────┬────┘     └────┬─────┘
      │               │                │
      │ 1. POST /v1/query              │
      │  Authorization: Bearer pk_live_abc123...
      │──────────────>│                │
      │               │                │
      │               │ 2. extract_token(conn)
      │               │──────┐        │
      │               │<─────┘        │
      │               │                │
      │               │ 3. hash key    │
      │               │──────┐        │
      │               │<─────┘        │
      │               │                │
      │               │ 4. SELECT * FROM tokens WHERE key_prefix = ? AND key_hash = ?
      │               │──────────────>│
      │               │                │
      │               │ 5. token row   │
      │               │<──────────────│
      │               │                │
      │               │ 6. preload user│
      │               │──────────────>│
      │               │                │
      │               │ 7. user        │
      │               │<──────────────│
      │               │                │
      │               │ 8. assign(:current_user, user)
      │               │ 9. assign(:current_token, token)
      │               │ 10. assign(:auth_method, :token)
      │               │──────┐        │
      │               │<─────┘        │
      │               │                │
      │               │ 11. Authorize plug checks grants
      │               │──────┐        │
      │               │<─────┘        │
      │               │                │
      │ 12. 200 OK (or 401/403)        │
      │<──────────────│                │
```

**Key steps:**
- Step 3: Bcrypt hash of the full key (slow — prevents timing attacks)
- Step 4: Lookup by prefix (fast) + hash (slow — but prefix narrows to 1 row)
- Step 8-10: Attach user + token to conn for downstream plugs

### Flow 3: Dataset/Table Authorization

```
┌──────────┐     ┌─────────┐     ┌──────────┐
│  Client   │     │ Phoenix  │     │ Postgres  │
└─────┬────┘     └────┬────┘     └────┬─────┘
      │               │                │
      │ 1. POST /v1/query              │
      │  {"sql": "...", "database": "landing"}
      │──────────────>│                │
      │               │                │
      │               │ 2. Auth plug validates token/session
      │               │──────┐        │
      │               │<─────┘        │
      │               │                │
      │               │ 3. Authorize plug: extract database + table
      │               │──────┐        │
      │               │      │        │
      │               │      │ database = "landing"
      │               │      │ table = nil (multi-table query)
      │               │<─────┘        │
      │               │                │
      │               │ 4. SELECT EXISTS (
      │               │      SELECT 1 FROM grants
      │               │      WHERE user_id = ?
      │               │        AND (database = 'landing' OR database = '*')
      │               │        AND (table = '*' OR table IS NULL)
      │               │        AND permission = 'read'
      │               │    )
      │               │──────────────>│
      │               │                │
      │               │ 5. true/false  │
      │               │<──────────────│
      │               │                │
      │               │ 6. if true: proceed
      │               │    if false: 403 Forbidden
      │               │──────┐        │
      │               │<─────┘        │
      │               │                │
      │ 7. 200 OK (or 403 Forbidden)   │
      │<──────────────│                │
```

**Grant check logic:**
- Admin role → always authorized (bypasses grant check)
- Editor role → needs grant for read or write
- Viewer role → needs grant for read only
- Wildcard `*` matches any value for that dimension

## IdP Configuration

### Library

Use [Assent](https://hexdocs.pm/assent) — the standard Elixir library for
multi-provider OAuth2/OIDC. Supports Google, WorkOS, Okta, and 20+ providers
out of the box.

```elixir
# mix.exs
defp deps do
  [
    {:assent, "~> 0.3"},
    {:jose, "~> 1.8"}  # JWT adapter
  ]
end
```

### Provider config

```elixir
# config/runtime.exs
config :phoenix_lake, :auth_providers,
  google: [
    strategy: Assent.Strategy.Google,
    client_id: System.get_env("GOOGLE_CLIENT_ID"),
    client_secret: System.get_env("GOOGLE_CLIENT_SECRET"),
    redirect_uri: System.get_env("GOOGLE_REDIRECT_URI")
  ],
  workos: [
    strategy: Assent.Strategy.OAuth2,
    base_url: "https://api.workos.com",
    authorize_url: "/sso/authorize",
    token_url: "/sso/token",
    user_url: "/sso/profiles",
    client_id: System.get_env("WORKOS_CLIENT_ID"),
    # WorkOS has no separate OAuth "client secret": its server-side API Secret
    # Key (sk_live_…) authorises management-API calls AND is passed as the
    # OAuth2 client_secret in the SSO token-exchange leg. See the note below.
    client_secret: System.get_env("WORKOS_API_KEY"),
    authorization_params: [connection: System.get_env("WORKOS_CONNECTION_ID")]
  ],
  okta: [
    strategy: Assent.Strategy.OIDC,
    client_id: System.get_env("OKTA_CLIENT_ID"),
    client_secret: System.get_env("OKTA_CLIENT_SECRET"),
    base_url: "https://#{System.get_env("OKTA_DOMAIN")}"
  ]
```

**`WORKOS_API_KEY` semantics.** Unlike Google/Okta (which issue a per-app
*client secret*), WorkOS has a single server-side secret: the **API Secret
Key** (`sk_live_…`, from the WorkOS dashboard). It is not a browser/OAuth
client secret in the traditional sense — it is the key the Phoenix server uses
to call WorkOS management APIs (directory/group sync, user management). In the
SSO/OAuth2 flow Assent sends it in the `client_secret` parameter of the
`/sso/token` exchange (WorkOS accepts it there, or as HTTP Basic
`client_id:api_key`), which is why it is read into the `client_secret:` slot
above. Keep it server-side only — never expose it to the browser. This is the
same value referenced as a deploy-time secret in
`ducklake-control-plane.md` (it is injected from the secret manager, never
committed in `config/{env}.yml`). ⚠ Verify the exact token-endpoint
authentication scheme against current WorkOS SSO docs at build time.

### Group → role mapping

<div class="info info-blue">Multiple groups? Highest role wins: admin > editor > viewer. Mapping is configurable per provider in <code>config/runtime.exs</code>.</div>

```elixir
# config/runtime.exs
config :phoenix_lake, :auth_roles,
  group_mapping: %{
    "data-admins" => :admin,
    "data-engineers" => :editor,
    "data-analysts" => :viewer
  },
  default_role: :viewer
```

## Plugs

### `PhoenixLakeWeb.Plugs.Auth`

Handles both API tokens and session-based auth.

```elixir
defmodule PhoenixLakeWeb.Plugs.Auth do
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    cond do
      # Path 1: API token
      token = extract_bearer_token(conn) ->
        with {:ok, user, token} <- validate_token(token) do
          conn
          |> assign(:current_user, user)
          |> assign(:current_token, token)
          |> assign(:auth_method, :token)
        else
          _ -> unauthorized(conn)
        end

      # Path 2: Session cookie (from IdP login)
      user_id = get_session(conn, :user_id) ->
        with {:ok, user} <- validate_session(user_id) do
          conn
          |> assign(:current_user, user)
          |> assign(:current_token, nil)
          |> assign(:auth_method, :session)
        else
          _ -> unauthorized(conn)
        end

      # No auth
      true ->
        unauthorized(conn)
    end
  end

  defp extract_bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> key] -> key
      _ -> nil
    end
  end

  defp validate_token(key) do
    # The stored key_hash is a bcrypt digest (random salt), so it cannot be
    # matched by an equality lookup. Look up the token by its 8-char prefix,
    # then verify the full secret against the stored hash with Bcrypt.verify_pass/2.
    #
    # FLAW IN THIS SKETCH (caught in M2 implementation): slicing the key from
    # 0 returns the literal "pk_live_" for EVERY token, collapsing the index
    # to one bucket. As built, the prefix is the first 8 chars of the RANDOM
    # part (after "pk_live_") — see Token.prefix_for/1:
    #   [_literal, random] = String.split(key, "pk_live_", parts: 2)
    #   String.slice(random, 0, 8)
    prefix = String.slice(key, 0, 8)

    case PhoenixLake.Repo.get_by(Token, key_prefix: prefix) do
      nil ->
        :error

      token ->
        # verify_pass is constant-time and safe against timing leaks; it also
        # returns false (not raises) when the hash/format is invalid.
        if Bcrypt.verify_pass(key, token.key_hash) and not expired?(token) do
          user = PhoenixLake.Repo.preload(token, :user).user
          if user.active, do: {:ok, user, token}, else: :error
        else
          :error
        end
    end
  end

  defp expired?(%{expires_at: nil}), do: false
  defp expired?(%{expires_at: expires_at}) do
    DateTime.compare(expires_at, DateTime.utc_now()) == :lt
  end

  defp validate_session(user_id) do
    case PhoenixLake.Repo.get_by(User, id: user_id) do
      nil -> :error
      user -> if user.active, do: {:ok, user}, else: :error
    end
  end

  defp unauthorized(conn) do
    conn
    |> put_status(:unauthorized)
    |> Phoenix.Controller.json(%{error: %{code: "unauthorized", message: "Invalid or missing credentials"}})
    |> halt()
  end
end
```

### `PhoenixLakeWeb.Plugs.Authorize`

Unchanged — checks grants regardless of auth method.

```elixir
defmodule PhoenixLakeWeb.Plugs.Authorize do
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, opts) do
    user = conn.assigns.current_user
    permission = Keyword.get(opts, :permission, :read)
    database = resolve_param(opts, :database, conn)
    table = resolve_param(opts, :table, conn)

    if authorized?(user, permission, database, table) do
      conn
    else
      conn
      |> put_status(:forbidden)
      |> Phoenix.Controller.json(%{error: %{code: "forbidden", message: "Insufficient permissions"}})
      |> halt()
    end
  end

  defp resolve_param(opts, key, conn) do
    case Keyword.get(opts, key) do
      fun when is_function(fun, 1) -> fun.(conn)
      value -> value
    end
  end

  defp authorized?(%{role: :admin}, _perm, _db, _tbl), do: true
  defp authorized?(%{role: role}, :read, db, tbl) when role in [:editor, :viewer] do
    PhoenixLake.Accounts.granted?(role, :read, db, tbl)
  end
  defp authorized?(%{role: :editor}, :write, db, tbl) do
    PhoenixLake.Accounts.granted?(:editor, :write, db, tbl)
  end
  defp authorized?(_, _, _, _), do: false
end
```

## Auth Controller (Assent Integration)

```elixir
defmodule PhoenixLakeWeb.AuthController do
  use Phoenix.Controller

  @doc "Redirect to IdP"
  def redirect(conn, %{"provider" => provider}) do
    config = provider_config!(provider)

    case config[:strategy].authorize_url(config) do
      {:ok, %{url: url, session_params: session_params}} ->
        conn
        |> put_session(:oauth_provider, provider)
        |> put_session(:oauth_session_params, session_params)
        |> put_resp_header("location", url)
        |> send_resp(302, "")

      {:error, _error} ->
        conn
        |> put_status(500)
        |> json(%{error: "Failed to initiate authentication"})
    end
  end

  @doc "Handle IdP callback"
  def callback(conn, %{"provider" => provider} = params) do
    config = provider_config!(provider)
    session_params = get_session(conn, :oauth_session_params)

    conn = delete_session(conn, :oauth_session_params)

    config
    |> Keyword.put(:session_params, session_params)
    |> config[:strategy].callback(params)
    |> case do
      {:ok, %{user: idp_user}} ->
        with {:ok, user} <- PhoenixLake.Auth.find_or_create_user(provider, idp_user) do
          conn
          |> put_session(:user_id, user.id)
          |> put_resp_header("location", "/dashboard")
          |> send_resp(302, "")
        else
          {:error, reason} ->
            conn
            |> put_status(500)
            |> json(%{error: reason})
        end

      {:error, _error} ->
        conn
        |> put_status(401)
        |> json(%{error: "Authentication failed"})
    end
  end

  @doc "Log out"
  def logout(conn, _params) do
    conn
    |> configure_session(drop: true)
    |> put_resp_header("location", "/")
    |> send_resp(302, "")
  end

  defp provider_config!(provider) do
    provider = String.to_existing_atom(provider)

    Application.get_env(:phoenix_lake, :auth_providers)[provider] ||
      raise "No provider configuration for #{provider}"
  end
end
```

## Auth Context Module

```elixir
defmodule PhoenixLake.Auth do
  alias PhoenixLake.Repo
  alias PhoenixLake.Accounts.User

  @doc "Find or create user from IdP userinfo. Maps groups → role."
  def find_or_create_user(provider, idp_user) do
    email = idp_user["email"]
    name = idp_user["name"] || idp_user["nickname"]
    provider_uid = idp_user["sub"] || idp_user["id"]
    groups = extract_groups(idp_user)

    role = resolve_role(groups)

    case Repo.get_by(User, email: email) do
      nil ->
        %User{}
        |> User.changeset(%{
          email: email,
          name: name,
          provider: to_string(provider),
          provider_uid: provider_uid,
          role: role
        })
        |> Repo.insert()

      user ->
        # Update provider info, upgrade role if groups changed
        user
        |> User.changeset(%{
          name: name,
          provider_uid: provider_uid,
          role: max_role(user.role, role)
        })
        |> Repo.update()
    end
  end

  defp extract_groups(idp_user) do
    # IdP-specific group extraction
    # Google: idp_user["groups"] or fetch from Admin SDK
    # WorkOS: idp_user["raw_attributes"]["groups"]
    # Okta: idp_user["groups"]
    idp_user["groups"] ||
      get_in(idp_user, ["raw_attributes", "groups"]) ||
      []
  end

  defp resolve_role(groups) do
    mapping = Application.get_env(:phoenix_lake, :auth_roles)[:group_mapping] || %{}
    default = Application.get_env(:phoenix_lake, :auth_roles)[:default_role] || :viewer

    groups
    |> Enum.map(&Map.get(mapping, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(default, &max_role/2)
  end

  defp max_role(:admin, _), do: :admin
  defp max_role(_, :admin), do: :admin
  defp max_role(:editor, _), do: :editor
  defp max_role(_, :editor), do: :editor
  defp max_role(_, _), do: :viewer
end
```

## Router Usage

```elixir
pipeline :browser do
  plug :fetch_session
  plug :fetch_live_flash
  plug :protect_from_forgery          # CSRF tokens for session-cookie requests
  plug PhoenixLakeWeb.Plugs.Auth
end

# CSRF scope: browser/session-cookie endpoints are protected by
# :protect_from_forgery above + LiveView's own token validation. The API-token
# path uses `Authorization: Bearer pk_live_...` (no cookie), so it is CSRF-exempt.

pipeline :api do
  plug :accepts, ["json"]
end

pipeline :api_auth do
  plug PhoenixLakeWeb.Plugs.Auth
end

# IdP routes (browser)
scope "/auth", PhoenixLakeWeb do
  pipe_through :browser

  get "/:provider", AuthController, :redirect
  get "/:provider/callback", AuthController, :callback
  delete "/logout", AuthController, :logout
end

# API routes. /health deliberately PUBLIC (SPEC-038: liveness probes must
# not authenticate) — the original sketch put it behind :api auth; as built,
# it lives in its own unauthenticated scope (as-built fix, M2)
scope "/v1", PhoenixLakeWeb do
  pipe_through :api

  get "/health", HealthController, :index
end

scope "/v1", PhoenixLakeWeb do
  pipe_through [:api, :api_auth]

  get "/databases", DatabaseController, :index
  post "/databases", DatabaseController, :create
  get "/databases/:database", DatabaseController, :show
  put "/databases/:database", DatabaseController, :update
  delete "/databases/:database", DatabaseController, :delete

  get "/table", TableController, :index
  post "/table", TableController, :create
  get "/table/:database/:table", TableController, :show
  put "/table/:database/:table", TableController, :update
  delete "/table/:database/:table", TableController, :delete

  post "/query", QueryController, :create
  get "/query/:job_id", QueryController, :show
  post "/query/:job_id/cancel", QueryController, :cancel

  post "/ingest", IngestController, :create
  get "/ingest/:job_id", IngestController, :show
  post "/ingest/:job_id/cancel", IngestController, :cancel

  get "/job", JobController, :index
  get "/job/:job_id", JobController, :show
  post "/job/:job_id/cancel", JobController, :cancel
  post "/job/:job_id/retry", JobController, :retry
end
```

## Database Migrations

```elixir
defmodule PhoenixLake.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  def change do
    create table(:users) do
      add :email, :string, null: false
      add :name, :string
      add :role, :string, null: false, default: "viewer"
      add :provider, :string
      add :provider_uid, :string
      add :active, :boolean, null: false, default: true
      timestamps()
    end

    create unique_index(:users, [:email])
    create unique_index(:users, [:provider, :provider_uid])

    create table(:tokens) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :key_hash, :string, null: false
      add :key_prefix, :string, null: false
      add :name, :string
      add :scopes, {:array, :string}, null: false, default: ["read", "write"]
      add :expires_at, :utc_datetime             # default TTL 90 days; nil = no expiry
      add :last_used_at, :utc_datetime            # updated on each validation (D5)
      timestamps()
    end

    create index(:tokens, [:key_prefix])
    create index(:tokens, [:user_id])

    create table(:grants) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :database, :string, null: false
      add :table, :string, null: false, default: "*"
      add :permission, :string, null: false
      timestamps()
    end

    create index(:grants, [:user_id])
    create unique_index(:grants, [:user_id, :database, :table, :permission])
  end
end
```

## Security Properties

| Property | Mechanism |
|----------|-----------|
| Token secrecy | Key hash stored; prefix only for identification |
| Token revocation | Delete token row; next request fails |
| Session security | Server-side session, secure cookie, SameSite=Strict |
| IdP trust | Assent validates JWT signature or uses token exchange |
| PKCE | Assent uses PKCE for OAuth2 flows (prevents code interception) |
| No token in logs | Plug strips `Authorization` header before logging |
| Rate limiting | Per-token rate limit via Oban or PlugAttack |
| Audit trail | Every query/ingest logs `user_id` + `token_id` + `auth_method` |
| Multi-tenant isolation | Grants enforced at control plane; DuckDB sees only scoped tables |

## References

- [Assent docs](https://hexdocs.pm/assent) — Multi-provider OAuth2/OIDC library
- [Assent Google strategy](https://hexdocs.pm/assent/Assent.Strategy.Google.html)
- [Assent OIDC strategy](https://hexdocs.pm/assent/Assent.Strategy.OIDC.html)
- [WorkOS SSO docs](https://workos.com/docs/sso) — SAML/OIDC middleware
- [OpenID Connect claims](https://openid.net/specs/openid-connect-core-1_0.html#rfc.section.5.1)

## Design Decisions

| # | Issue | Decision | Why |
|---|-------|----------|-----|
| D1 | `Bcrypt.hash_pwd_salt` generates new salt each call — stored hash never matches | Two-step: (1) lookup by `key_prefix` only, (2) `Bcrypt.verify_pass` against stored hash | Prefix narrows to 1 row (fast), verify is constant-time (no timing attack) |
| D2 | `expires_at` field exists but validation ignores it | Check after bcrypt: reject if `expires_at` in the past | Tokens should be revocable by time |
| D3 | WorkOS has both OAuth2 and OIDC connections | Keep `Assent.Strategy.OAuth2` | Simpler, no OIDC discovery endpoint needed, same userinfo output |
| D4 | Google doesn't return groups in userinfo | Admin SDK call at login, or Oban background sync | Admin SDK: real-time but adds latency. Sync: faster login but eventual consistency |
| D5 | No visibility into token usage | Add `last_used_at`, updated on each validation | Audit trail, stale cleanup, security monitoring |
| D6 | Concurrent OAuth logins race on user insert | `Repo.insert(on_conflict: :nothing)` + unique index on `email` | Race-safe, no duplicate rows |

## Security notes

<div class="spec-rows">
  <div class="spec-row"><span class="spec-key">Token secrecy</span><span class="spec-val">Hash stored</span><span>Key hash in DB; prefix only for identification</span></div>
  <div class="spec-row"><span class="spec-key">Token revocation</span><span class="spec-val">Delete row</span><span>Next request fails immediately</span></div>
  <div class="spec-row"><span class="spec-key">Session security</span><span class="spec-val">Secure cookie</span><span>SameSite=Strict, server-side session</span></div>
  <div class="spec-row"><span class="spec-key">PKCE</span><span class="spec-val">Assent built-in</span><span>Prevents OAuth2 code interception</span></div>
  <div class="spec-row"><span class="spec-key">No token in logs</span><span class="spec-val">Plug strips</span><span>Authorization header removed before logging</span></div>
  <div class="spec-row"><span class="spec-key">Audit trail</span><span class="spec-val">Per request</span><span>user_id + token_id + auth_method logged</span></div>
  <div class="spec-row"><span class="spec-key">Rate limiting</span><span class="spec-val">Per token</span><span>PlugAttack or Oban-based</span></div>
  <div class="spec-row"><span class="spec-key">DuckDB isolation</span><span class="spec-val">No auth</span><span>DuckDB receives only pre-authorized, table-scoped requests</span></div>
</div>

## Decision log

<table style="width:100%;border-collapse:collapse;font-size:13px;">
    <thead>
      <tr style="border-bottom:2px solid #e2e8f0;">
        <th style="text-align:left;padding:8px;color:#64748b;width:30px;">#</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Issue</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Decision</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Why</th>
      </tr>
    </thead>
    <tbody>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#ef4444;">D1</td>
        <td style="padding:8px;"><code>hash_pwd_salt</code> generates new salt each call</td>
        <td style="padding:8px;">Prefix lookup → <code>Bcrypt.verify_pass</code></td>
        <td style="padding:8px;color:#64748b;">Prefix narrows to 1 row; verify is constant-time</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#f59e0b;">D2</td>
        <td style="padding:8px;"><code>expires_at</code> not checked</td>
        <td style="padding:8px;">Check after bcrypt; reject if past</td>
        <td style="padding:8px;color:#64748b;">Tokens revocable by time</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#3b82f6;">D3</td>
        <td style="padding:8px;">WorkOS OAuth2 vs OIDC</td>
        <td style="padding:8px;">Keep <code>Assent.Strategy.OAuth2</code></td>
        <td style="padding:8px;color:#64748b;">Simpler, no OIDC discovery needed</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#f59e0b;">D4</td>
        <td style="padding:8px;">Google doesn't return groups in userinfo</td>
        <td style="padding:8px;">Admin SDK at login, or Oban sync</td>
        <td style="padding:8px;color:#64748b;">Real-time vs eventual consistency tradeoff</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#22c55e;">D5</td>
        <td style="padding:8px;">No token usage visibility</td>
        <td style="padding:8px;">Add <code>last_used_at</code>, update on validation</td>
        <td style="padding:8px;color:#64748b;">Audit trail, cleanup, security monitoring</td>
      </tr>
      <tr>
        <td style="padding:8px;font-weight:600;color:#ef4444;">D6</td>
        <td style="padding:8px;">Concurrent OAuth logins race on insert</td>
        <td style="padding:8px;"><code>on_conflict: :nothing</code> + unique index</td>
        <td style="padding:8px;color:#64748b;">Race-safe, no duplicates</td>
      </tr>
    </tbody>
  </table>

## Sources & further reading

<div class="related">
  <span class="related-label">References</span>
  <div class="related-grid">
    <a href="https://hexdocs.pm/assent" class="related-link" target="_blank">
      <span class="name">Assent Docs</span>
      <span class="desc">Multi-provider OAuth2/OIDC library for Elixir</span>
    </a>
    <a href="https://workos.com/docs/sso" class="related-link" target="_blank">
      <span class="name">WorkOS SSO</span>
      <span class="desc">SAML/OIDC middleware for enterprise SSO</span>
    </a>
    <a href="https://openid.net/specs/openid-connect-core-1_0.html" class="related-link" target="_blank">
      <span class="name">OIDC Core 1.0</span>
      <span class="desc">OpenID Connect specification</span>
    </a>
    <a href="https://github.com/TRANTANKHOA/phoenix-lake/blob/main/architecture/AUTH_MODULE.md" class="related-link" target="_blank">
      <span class="name">Full Design Doc</span>
      <span class="desc">AUTH_MODULE.md — schemas, plugs, migrations, code</span>
    </a>
  </div>
</div>
