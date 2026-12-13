defmodule PhoenixLakeWeb.JobController do
  @moduledoc """
  /v1/job — listing (with status/queue filters) plus get, cancel and retry
  over the unified registry.
  """

  use PhoenixLakeWeb, :controller

  alias PhoenixLake.Jobs

  action_fallback PhoenixLakeWeb.FallbackController

  def index(conn, params) do
    opts = [
      status: params["status"],
      queue: params["queue"]
    ]

    json(conn, %{jobs: Enum.map(Jobs.list(opts), &data/1)})
  end

  def show(conn, %{"id" => id}) do
    with {:ok, job} <- Jobs.get(id) do
      json(conn, data(job))
    end
  end

  def cancel(conn, %{"id" => id}) do
    with {:ok, job} <- Jobs.get(id),
         {:ok, job} <- Jobs.cancel(job) do
      json(conn, %{status: job.status})
    end
  end

  def retry(conn, %{"id" => id}) do
    with {:ok, job} <- Jobs.get(id),
         {:ok, job} <- Jobs.retry(job) do
      json(conn, %{status: job.status})
    end
  end

  defp data(job) do
    %{
      id: job.id,
      status: job.status,
      queue: job.queue,
      kind: job.kind,
      created_at: job.created_at,
      updated_at: job.updated_at
    }
    |> maybe_put(:result, job.result)
    |> maybe_put(:error, job.error)
  end

  defp maybe_put(map, _k, nil), do: map
  defp maybe_put(map, k, v), do: Map.put(map, k, v)
end
