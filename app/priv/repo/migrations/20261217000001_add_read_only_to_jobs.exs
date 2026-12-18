defmodule PhoenixLake.Repo.Migrations.AddReadOnlyToJobs do
  use Ecto.Migration

  # M3 review P1: read_only previously rode the Oban args and was lost on
  # REST retry — persisting it on the registry row makes the guarantee
  # survive re-enqueue
  def change do
    alter table(:jobs) do
      add :read_only, :boolean, null: false, default: false
    end
  end
end
