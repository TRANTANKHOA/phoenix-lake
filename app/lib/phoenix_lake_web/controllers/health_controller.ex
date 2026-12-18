defmodule PhoenixLakeWeb.HealthController do
  @moduledoc """
  GET /v1/health — liveness plus per-plane connectivity.

  Overall `status` is "healthy" when the control plane's own dependency
  (Postgres) answers; the data plane (DuckDB, S3) is reported per-key so a
  partial outage is visible without failing liveness. Values are
  "connected"/"unreachable". Probes live in PhoenixLake.Health (shared
  with the M4 dashboard).
  """

  use PhoenixLakeWeb, :controller

  def show(conn, _params) do
    services = PhoenixLake.Health.services()
    status = if services.postgres == "connected", do: "healthy", else: "degraded"
    json(conn, Map.put(services, :status, status))
  end
end
