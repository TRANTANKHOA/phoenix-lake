defmodule PhoenixLakeWeb.JobController do
  @moduledoc """
  /v1/job — listing (with status/queue filters) plus get, cancel and retry
  over the unified registry.
  """

  use PhoenixLakeWeb, :controller

  alias PhoenixLake.{Accounts, Jobs}
  alias PhoenixLakeWeb.Plugs.Authorize

  action_fallback(PhoenixLakeWeb.FallbackController)

  def index(conn, params) do
    # SPEC-062: the unified listing only shows jobs in databases the
    # caller can read
    scope =
      case Accounts.readable_databases(conn.assigns[:current_user]) do
        :all -> []
        dbs -> [databases: dbs]
      end

    opts = [status: params["status"], queue: params["queue"]] ++ scope

    # listing embeds no results — async query results can be millions of
    # rows; GET /v1/job/:id carries them
    json(conn, %{jobs: Enum.map(Jobs.list(opts), &list_data/1)})
  end

  def show(conn, %{"id" => id}) do
    with {:ok, job} <- Jobs.get(id),
         :ok <- Authorize.authorize_job(conn.assigns[:current_user], job, :read) do
      json(conn, data(job))
    end
  end

  def cancel(conn, %{"id" => id}) do
    with {:ok, job} <- Jobs.get(id),
         :ok <- Authorize.authorize_job(conn.assigns[:current_user], job, :write),
         {:ok, job} <- Jobs.cancel(job) do
      json(conn, %{status: job.status})
    end
  end

  def retry(conn, %{"id" => id}) do
    with {:ok, job} <- Jobs.get(id),
         :ok <- Authorize.authorize_job(conn.assigns[:current_user], job, :write),
         {:ok, job} <- Jobs.retry(job) do
      json(conn, %{status: job.status})
    end
  end

  # builds from the slim list select (plain maps, no result field present)
  defp list_data(job) do
    %{
      id: job.id,
      status: job.status,
      queue: job.queue,
      kind: job.kind,
      database: job.database,
      created_at: job.created_at,
      updated_at: job.updated_at,
      error: Map.get(job, :error)
    }
  end

  defp data(job) do
    %{
      id: job.id,
      status: job.status,
      queue: job.queue,
      kind: job.kind,
      read_only: job.read_only,
      created_at: job.created_at,
      updated_at: job.updated_at
    }
    |> maybe_put(:result, job.result)
    |> maybe_put(:error, job.error)
  end

  defp maybe_put(map, _k, nil), do: map
  defp maybe_put(map, k, v), do: Map.put(map, k, v)
end
