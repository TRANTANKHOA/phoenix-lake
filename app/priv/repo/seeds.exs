# Seeds the three DuckLake catalog databases (landing, refining, reporting)
# referenced throughout the architecture docs. The S3 prefixes for these are
# created by the DuckLake ATTACH at duckdb-service boot (M1 Task 5).
alias PhoenixLake.Repo

catalogs = [
  %{name: "landing", description: "Raw ingested data — staging files land here"},
  %{name: "refining", description: "Cleaned and transformed datasets (dbt models)"},
  %{name: "reporting", description: "Final curated marts exposed to consumers"}
]

now = DateTime.utc_now() |> DateTime.truncate(:second)

for catalog <- catalogs do
  Repo.insert_all(
    "databases",
    [Map.merge(catalog, %{snapshot_count: 0, created_at: now, updated_at: now})],
    on_conflict: :nothing
  )
end

# ---------------------------------------------------------------------------
# Auth identities (dev/CI trust domain ONLY): deterministic tokens so the
# test suite, CI, and local dogfooding share credentials. These literals are
# not secrets (same posture as minioadmin); real issuance is admin-created.
# Keys: pk_live_<8-char prefix><40 filler> — prefixes 4dm1n000/3d1t0r00/v13w3r00
# ---------------------------------------------------------------------------

alias PhoenixLake.Accounts.{Grant, Token, User}

identities = [
  %{
    email: "svc_admin@phoenix-lake.dev",
    name: "Dev admin (seeded)",
    role: :admin,
    key: "pk_live_4dm1n000dev-only-token-not-secret-00000000000000000000000000000000000000",
    grants: []
  },
  %{
    email: "svc_editor@phoenix-lake.dev",
    name: "Dev editor (seeded)",
    role: :editor,
    key: "pk_live_3d1t0r00dev-only-token-not-secret-11111111111111111111111111111111111111",
    grants: [landing: :write, landing: :read]
  },
  %{
    email: "svc_expired@phoenix-lake.dev",
    name: "Dev expired token (seeded)",
    role: :viewer,
    key: "pk_live_3xpyr3d0dev-only-token-not-secret-33333333333333333333333333333333333333",
    grants: [landing: :read],
    expired: true
  },
  %{
    email: "svc_viewer@phoenix-lake.dev",
    name: "Dev viewer (seeded)",
    role: :viewer,
    key: "pk_live_v13w3r00dev-only-token-not-secret-22222222222222222222222222222222222222",
    grants: [landing: :read]
  }
]

for identity <- identities do
  user =
    case Repo.get_by(User, email: identity.email) do
      nil ->
        {:ok, user} =
          %User{}
          |> User.changeset(%{
            email: identity.email,
            name: identity.name,
            role: identity.role,
            provider: "service"
          })
          |> Repo.insert()

        user

      user ->
        user
    end

  prefix = Token.prefix_for(identity.key)

  unless Repo.get_by(Token, key_prefix: prefix) do
    %Token{}
    |> Token.changeset(%{
      user_id: user.id,
      name: "seeded dev token",
      key_hash: Bcrypt.hash_pwd_salt(identity.key),
      key_prefix: prefix,
      expires_at:
        if identity[:expired] do
          DateTime.add(DateTime.utc_now(), -1, :day) |> DateTime.truncate(:second)
        else
          nil
        end
    })
    |> Repo.insert()
  end

  for {database, permission} <- identity.grants do
    unless Repo.get_by(Grant,
             user_id: user.id,
             database: Atom.to_string(database),
             table: "*",
             permission: permission
           ) do
      %Grant{}
      |> Grant.changeset(%{
        user_id: user.id,
        database: Atom.to_string(database),
        table: "*",
        permission: permission
      })
      |> Repo.insert()
    end
  end
end
