defmodule PhoenixLakeWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :phoenix_lake

  # Adapter comes from config (Bandit.PhoenixAdapter — see config/config.exs).

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]
  plug Plug.Logger

  plug Plug.Parsers,
    parsers: [:json],
    pass: ["*/*"],
    json_decoder: Jason

  plug PhoenixLakeWeb.Router
end
