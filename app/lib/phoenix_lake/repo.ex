defmodule PhoenixLake.Repo do
  use Ecto.Repo,
    otp_app: :phoenix_lake,
    adapter: Ecto.Adapters.Postgres
end
