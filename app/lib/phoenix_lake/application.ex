defmodule PhoenixLake.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      PhoenixLake.Repo
      # PhoenixLakeWeb.Endpoint  -- arrives in M1 Task 3
      # {Oban, ...}              -- arrives in M1 Task 6
      # {Phoenix.PubSub, name: PhoenixLake.PubSub}
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: PhoenixLake.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
