defmodule PhoenixLakeWeb.QueryController do
  @moduledoc """
  POST /v1/query — sync within the submitted timeout_ms budget; overrun
  flips to an async registry job (202 + job_id). GET/cancel on the job.
  """

  use PhoenixLakeWeb, :controller

  alias PhoenixLake.DuckdbClient
  alias PhoenixLake.Jobs

  action_fallback PhoenixLakeWeb.FallbackController
  plug PhoenixLakeWeb.Plugs.Authorize, [database: :body, permission: :read] when action in [:create]
  plug PhoenixLakeWeb.Plugs.Authorize, [database: :path, permission: :read] when action in [:show, :cancel]

  @default_timeout_ms 30_000

  def create(conn, %{"sql" => sql} = params) when is_binary(sql) and sql != "" do
    timeout_ms = parse_timeout(params["timeout_ms"])

    case DuckdbClient.run_query(sql, timeout_ms, params["database"]) do
      {:ok, result} ->
        json(conn, result)

      {:error, :timeout} ->
        with {:ok, job} <- Jobs.enqueue_query(sql, params["database"]) do
          conn
          |> put_status(:accepted)
          |> json(%{job_id: job.id, status: job.status})
        end

      {:error, reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{errors: %{detail: to_string(reason)}})
    end
  end

  def create(_conn, _params), do: {:error, :bad_request}

  def show(conn, %{"job_id" => id}) do
    with {:ok, job} <- Jobs.get(id) do
      json(conn, data(job))
    end
  end

  def cancel(conn, %{"job_id" => id}) do
    with {:ok, job} <- Jobs.get(id),
         {:ok, job} <- Jobs.cancel(job) do
      json(conn, %{job_id: job.id, status: job.status})
    end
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
