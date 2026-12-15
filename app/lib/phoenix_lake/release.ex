defmodule PhoenixLake.Release do
  @moduledoc """
  Tasks for the OTP release (`app/bin/phoenix_lake eval "..."`) — releases
  ship without mix, so migrations and seeds run through here.
  """

  @app :phoenix_lake

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def migrate_and_seed do
    migrate()
    seed()
  end

  def seed do
    load_app()
    seeds = Path.join([to_string(:code.priv_dir(@app)), "repo", "seeds.exs"])

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, fn _repo -> Code.eval_file(seeds) end)
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end
