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
      # zombie-job reaper (UX review P1: 23h-old "running" rows)
      PhoenixLake.JobSweeper,
      # MCP server (POST /v1/mcp) — Registry first, then the server
      # supervisor; HTTP flows through the Endpoint, no extra listener.
      # `start: true` is required in releases: hermes gates boot on
      # phoenix :serve_endpoints, which mix phx.server sets true but a
      # release leaves at phoenix's app-file default (false) — without
      # this the supervisor :ignores and every MCP call 500s
      Hermes.Server.Registry,
      {PhoenixLake.MCP.Server, transport: {:streamable_http, start: true}},
      PhoenixLakeWeb.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: PhoenixLake.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
