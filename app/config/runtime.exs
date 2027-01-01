import Config

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  config :phoenix_lake, PhoenixLake.Repo,
    url: database_url,
    # prod.exs's placeholder sets ssl: true — override unless explicitly
    # wanted (the compose postgres does not accept SSL)
    ssl: System.get_env("ECTO_SSL") in ["true", "1"],
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"
  port = String.to_integer(System.get_env("PORT") || "4000")

  config :phoenix_lake, PhoenixLakeWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: port
    ],
    # releases do not run `mix phx.server` — the endpoint must serve itself
    server: true,
    secret_key_base: secret_key_base

  config :phoenix_lake, :duckdb_service,
    host: System.get_env("DUCKDB_HOST") || "localhost",
    port: String.to_integer(System.get_env("DUCKDB_PORT") || "6321"),
    timeout: String.to_integer(System.get_env("DUCKDB_TIMEOUT_MS") || "60000"),
    memory_limit: System.get_env("DUCKDB_MEMORY_LIMIT") || "4GB"

  config :phoenix_lake, :s3,
    endpoint: System.get_env("S3_ENDPOINT") || "http://localhost:8333",
    bucket: System.get_env("S3_BUCKET") || "phoenix-lake",
    region: System.get_env("S3_REGION") || "us-east-1",
    access_key_id: System.get_env("S3_ACCESS_KEY") || "",
    secret_access_key: System.get_env("S3_SECRET_KEY") || ""
end
