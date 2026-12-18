defmodule PhoenixLakeWeb.QueryController do
  @moduledoc """
  POST /v1/query — sync within the submitted timeout_ms budget; overrun
  flips to an async registry job (202 + job_id). GET/cancel on the job.
  """

  use PhoenixLakeWeb, :controller

  alias PhoenixLake.{Accounts, Catalog, DuckdbClient, Jobs, SqlGuard}

  action_fallback PhoenixLakeWeb.FallbackController
  plug PhoenixLakeWeb.Plugs.Authorize, [database: :body, permission: :read] when action in [:create]
  # show/cancel authorize in-action against the job's OWN database (SPEC-062):
  # a path-param resolver would silently default to "landing" and let any
  # landing-reader reach jobs enqueued for other catalogs.

  @default_timeout_ms 30_000

  def create(conn, %{"sql" => sql} = params) when is_binary(sql) and sql != "" do
    timeout_ms = parse_timeout(params["timeout_ms"])
    database = params["database"] || "landing"

    # SPEC-060: /v1/query is a read-only surface for every role — the
    # duckdb-service rejects write statements (data plane is the trust
    # boundary). SPEC-061: no references outside the granted catalog.
    case SqlGuard.reject_cross_database(sql, database, catalog_names()) do
      :ok ->
        case DuckdbClient.run_query(sql, timeout_ms, database, read_only: true) do
          {:ok, result} ->
            json(conn, result)

          {:error, :timeout} ->
            with {:ok, job} <- Jobs.enqueue_query(sql, database, read_only: true) do
              conn
              |> put_status(:accepted)
              |> json(%{job_id: job.id, status: job.status})
            end

          {:error, {:read_only, message}} ->
            forbidden(conn, message)

          {:error, reason} ->
            conn
            |> put_status(:bad_request)
            |> json(%{errors: %{detail: to_string(reason)}})
        end

      {:error, message} ->
        forbidden(conn, message)
    end
  end

  def create(_conn, _params), do: {:error, :bad_request}

  def show(conn, %{"job_id" => id}) do
    with {:ok, job} <- Jobs.get(id),
         :ok <- authorize_job(conn.assigns[:current_user], job, :read) do
      json(conn, data(job))
    end
  end

  def cancel(conn, %{"job_id" => id}) do
    with {:ok, job} <- Jobs.get(id),
         :ok <- authorize_job(conn.assigns[:current_user], job, :write),
         {:ok, job} <- Jobs.cancel(job) do
      json(conn, %{job_id: job.id, status: job.status})
    end
  end

  defp catalog_names, do: Enum.map(Catalog.list_databases(), & &1.name)

  defp authorize_job(user, job, permission) do
    if Accounts.granted?(user, permission, job.database || "landing", "*") do
      :ok
    else
      {:error, {:forbidden, "Insufficient permissions"}}
    end
  end

  defp forbidden(conn, message) do
    conn
    |> put_status(:forbidden)
    |> json(%{error: %{code: "forbidden", message: message}})
  end

  defp parse_timeout(nil), do: @default_timeout_ms

  defp parse_timeout(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} when n > 0 -> n
      _ -> @default_timeout_ms
    end
  end

  defp parse_timeout(value) when is_integer(value) and value > 0, do: value
  defp parse_timeout(_), do: @default_timeout_ms

  defp data(job) do
    base = %{
      job_id: job.id,
      status: job.status,
      queue: job.queue,
      kind: job.kind,
      created_at: job.created_at,
      updated_at: job.updated_at
    }

    base
    |> maybe_put(:result, job.result)
    |> maybe_put(:error, job.error)
  end

  defp maybe_put(map, _k, nil), do: map
  defp maybe_put(map, k, v), do: Map.put(map, k, v)
end
