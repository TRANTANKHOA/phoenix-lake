defmodule PhoenixLake.Repo.Migrations.CreateTables do
  use Ecto.Migration

  def change do
    create table(:tables) do
      add :name, :string, null: false
      add :database_id, references(:databases, on_delete: :delete_all), null: false
      add :description, :text
      add :row_count, :bigint, default: 0, null: false
      add :size_bytes, :bigint, default: 0, null: false
      add :snapshot_id, :bigint
      add :partition_columns, {:array, :string}, default: [], null: false
      # embedded Column maps ({name, type, nullable}) — matches the openapi
      # Table object; the CRUD contract never queries inside columns
      add :columns, {:array, :map}, default: [], null: false

      timestamps(type: :utc_datetime, inserted_at: :created_at)
    end

    create unique_index(:tables, [:database_id, :name])
  end
end
