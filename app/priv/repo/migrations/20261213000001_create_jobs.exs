defmodule PhoenixLake.Repo.Migrations.CreateJobs do
  use Ecto.Migration

  def change do
    create table(:jobs, primary_key: false) do
      # API-facing job id (opaque string); Oban's own id is tracked separately
      add :id, :string, primary_key: true, size: 64
      add :kind, :string, null: false, default: "query"
      add :status, :string, null: false, default: "queued"
      add :queue, :string, null: false, default: "interactive"
      add :sql, :text
      add :database, :string
      add :result, :map
      add :error, :text
      # handle of the corresponding job inside the DuckDB service
      add :service_job_id, :string
      add :oban_job_id, :bigint

      timestamps(type: :utc_datetime, inserted_at: :created_at)
    end

    create index(:jobs, [:status])
    create index(:jobs, [:queue])
  end
end
