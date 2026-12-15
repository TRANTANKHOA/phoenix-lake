defmodule PhoenixLake.Repo.Migrations.AddIngestFieldsToJobs do
  use Ecto.Migration

  def change do
    alter table(:jobs) do
      add :table_name, :string
      # staging object key (s3://<bucket>/<source_key>) of the uploaded file
      add :source_key, :string
    end
  end
end
