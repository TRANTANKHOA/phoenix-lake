defmodule PhoenixLake.Repo.Migrations.CreateDatabases do
  use Ecto.Migration

  def change do
    create table(:databases) do
      add :name, :string, null: false
      add :description, :text
      add :snapshot_count, :bigint, default: 0, null: false

      # openapi contract uses created_at/updated_at, not inserted_at
      timestamps(type: :utc_datetime, inserted_at: :created_at)
    end

    create unique_index(:databases, [:name])
  end
end
