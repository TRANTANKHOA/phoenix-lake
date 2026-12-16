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
      # NOTE: AUTH_MODULE says "first 8 chars" — of the RANDOM part, not the
      # constant `pk_live_` prefix (otherwise every token shares it and the
      # D1 prefix lookup narrows to nothing)
      add :key_prefix, :string, null: false
      add :name, :string
      add :scopes, {:array, :string}, null: false, default: ["read", "write"]
      add :expires_at, :utc_datetime
      add :last_used_at, :utc_datetime

      timestamps()
    end

    create unique_index(:tokens, [:key_prefix])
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
