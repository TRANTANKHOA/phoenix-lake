defmodule PhoenixLake.Repo.Migrations.CreateObanJobs do
  use Ecto.Migration

  def up, do: Oban.Migrations.up(version: 12)

  # We never down Oban's schema in dev; dropping the database is the reset.
  def down, do: Oban.Migrations.down(version: 1)
end
