defmodule PhoenixLakeWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :phoenix_lake

  # Adapter comes from config (Bandit.PhoenixAdapter — see config/config.exs).

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]
  plug Plug.Logger

  # 2GB multipart budget: parquet uploads are memory-buffered for M1;
  # streaming (and a real limit policy) belongs to Phase 8 hardening
  plug Plug.Parsers,
    parsers: [:json, :urlencoded, :multipart],
    pass: ["*/*"],
    json_decoder: Jason,
    length: 2_000_000_000

  plug PhoenixLakeWeb.Router
end
