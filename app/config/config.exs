import Config

config :phoenix_lake,
  generators: [timestamp_type: :utc_datetime],
  ecto_repos: [PhoenixLake.Repo]

config :phoenix_lake, PhoenixLakeWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: PhoenixLakeWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: PhoenixLake.PubSub,
  live_view: [signing_salt: "kHt3xRfj"]

config :phoenix_lake, :generators,
  context_app: :phoenix_lake

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

config :phoenix, :json_library, Jason

# M4 UI: heex templates (Phoenix core doesn't ship the engine)
config :phoenix, :template_engines, heex: Phoenix.LiveView.HTMLEngine

config :oban,
  repo: PhoenixLake.Repo,
  queues: [interactive: 10, ingest: 5]

import_config "#{config_env()}.exs"
