defmodule PhoenixLake.MixProject do
  use Mix.Project

  def project do
    [
      app: :phoenix_lake,
      version: "0.1.0",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      elixirc_paths: elixirc_paths(Mix.env())
    ]
  end

  def application do
    [
      mod: {PhoenixLake.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:phoenix, "~> 1.7.14"},
      {:bandit, "~> 1.7"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.10"},
      {:postgrex, ">= 0.0.0"},
      {:bcrypt_elixir, "~> 3.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.4", only: :dev},
      {:phoenix_live_view, "~> 1.0.0"},
      {:phoenix_live_dashboard, "~> 0.8.4"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.1.3"},
      {:oban, "~> 2.18"},
      {:swoosh, "~> 1.5"},
      {:finch, "~> 0.13"},
      {:telemetry, "~> 1.0"},
      {:hackney, "~> 1.20"},
      # MCP server plumbing (architecture/MCP_SERVER.md); Plug transport
      # rides the Phoenix endpoint, no extra listener
      {:hermes_mcp, "~> 0.14.1"}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get", "ecto.setup"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      # seeds run in test too: controller tests create tables in `landing`
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "run priv/repo/seeds.exs", "test"],
      # refresh vendored LiveView client JS from deps (no node in this project)
      "assets.vendor": ["run scripts/vendor_assets.exs"],
      "assets.deploy": ["esbuild default --minify", "phx.digest"]
    ]
  end
end
