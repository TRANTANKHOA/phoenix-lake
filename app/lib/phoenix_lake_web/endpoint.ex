defmodule PhoenixLakeWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :phoenix_lake

  # Adapter comes from config (Bandit.PhoenixAdapter — see config/config.exs).

  # M4 UI: session cookie + LiveView socket. The session carries
  # {user_id, token_id} — revocation is the token row's existence, so both
  # are re-checked on every browser request/mount.
  @session_options [
    store: :cookie,
    key: "_phoenix_lake_key",
    signing_salt: "m4UIdev0nly",
    same_site: "Lax"
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: [connect_info: [session: @session_options]]

  # at: "/" + only ~w(assets): Plug.Static strips `at` and matches the
  # first remaining segment against `only` — /assets/app.js must resolve
  # to priv/static/assets/app.js
  plug Plug.Static,
    at: "/",
    from: :phoenix_lake,
    gzip: false,
    only: ~w(assets)

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]
  plug Plug.Logger

  # 2GB multipart budget: parquet uploads are memory-buffered for M1;
  # streaming (and a real limit policy) belongs to Phase 8 hardening
  plug Plug.Session, @session_options
  plug Plug.Parsers,
    parsers: [:json, :urlencoded, :multipart],
    pass: ["*/*"],
    json_decoder: Jason,
    length: 2_000_000_000

  plug PhoenixLakeWeb.Router
end
