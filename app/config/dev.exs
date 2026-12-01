import Config

config :phoenix_lake, PhoenixLakeWeb.Endpoint,
  # PORT override: 4000 is often taken on this machine (Firebase Emulator UI)
  http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("PORT") || "4000")],
  check_origin: false,
  debug_errors: true,
  secret_key_base: "dev_only_secret_key_base_that_is_at_least_64_bytes_long_for_development_purposes_only"

# API-only dev server: no code reloader, no esbuild/tailwind watchers.
# Restart `mix phx.server` to pick up changes (re-add Phoenix.CodeReloader
# if the restart loop gets old).

config :phoenix_lake, PhoenixLake.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "phoenix_lake_dev",
  stacktrace: true,
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

# M1 compose layout: duckdb-1 HTTP on 6321, SeaweedFS S3 gateway on 8333
config :phoenix_lake, :duckdb_service,
  host: "localhost",
  port: 6321,
  timeout: 30_000,
  memory_limit: "4GB"

config :phoenix_lake, :s3,
  bucket: "phoenix-lake",
  region: "us-east-1",
  endpoint: "http://localhost:8333"

config :logger, :console, format: "[$level] $message\n"
config :phoenix, :stacktrace_depth, 20
config :phoenix, :plug_init_mode, :runtime
