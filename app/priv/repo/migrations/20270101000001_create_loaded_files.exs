defmodule PhoenixLake.Repo.Migrations.CreateLoadedFiles do
  use Ecto.Migration

  def change do
    # content-addressed idempotency ledger: a file is claimed by ONE
    # (database, table, sha256) before it loads — re-delivery is skipped
    # instead of double-loaded. Claims are released when a load fails so
    # retries and later re-posts can proceed.
    create table(:loaded_files) do
      add :database, :string, null: false, default: "landing"
      add :table_name, :string, null: false
      add :content_sha256, :string, null: false
      add :byte_size, :bigint, null: false, default: 0
      # the registry job that claimed (and loaded) the content
      add :job_id, :string, null: false

      timestamps()
    end

    create unique_index(:loaded_files, [:database, :table_name, :content_sha256])
    create index(:loaded_files, [:job_id])
  end
end
