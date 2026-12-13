defmodule PhoenixLake.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      PhoenixLake.Repo,
      {Phoenix.PubSub, name: PhoenixLake.PubSub},
      {Finch, name: PhoenixLake.FinchClient},
      # Oban config lives under `config :oban` (app root), not our app env
      {Oban, Application.get_all_env(:oban)},
      PhoenixLakeWeb.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: PhoenixLake.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
