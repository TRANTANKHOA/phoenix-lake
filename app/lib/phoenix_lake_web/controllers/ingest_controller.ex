defmodule PhoenixLakeWeb.IngestController do
  @moduledoc """
  POST /v1/ingest — multipart Parquet upload. The file is staged to S3
  (staging/<job_id>/<filename>) before the Oban worker is dispatched, so a
  202 always means the bytes are durably staged. GET/cancel on the job.
  """

  use PhoenixLakeWeb, :controller

  alias PhoenixLake.{Catalog, Jobs, S3}
  alias PhoenixLakeWeb.Plugs.Authorize

  action_fallback PhoenixLakeWeb.FallbackController
  plug PhoenixLakeWeb.Plugs.Authorize, [database: {:static, "landing"}, table: :body, permission: :write] when action in [:create]
  # show/cancel authorize in-action against the job's own database (SPEC-062)

  def create(conn, %{"file" => %Plug.Upload{path: path, filename: filename}} = params) do
    table = params["table"]

    with :ok <- validate_table_name(table),
         # constant-memory pass: sha256 folds chunk-wise, the file is
         # never held whole (Batch C) — also keeps the duplicate
         # fast-path able to reject BEFORE staging anything
         {:ok, sha256, byte_size} <- S3.hash_file(path) do
      # idempotency fast path: this exact content already landed in this
      # table — skip staging entirely and reference the original job
      case Catalog.find_loaded_file("landing", table, sha256) do
        {:ok, %{job_id: original_id}} ->
          conn
          |> put_status(:accepted)
          |> json(%{
            job_id: original_id,
            status: original_status(original_id),
            table: table,
            duplicate: true
          })

        {:error, :not_found} ->
          with {:ok, job} <- Jobs.enqueue_ingest(table) do
            key = S3.staging_key(job.id, filename)
            ledger = %{"sha256" => sha256, "byte_size" => byte_size}

            with :ok <- S3.stream_upload(key, path),
                 {:ok, job} <- Jobs.attach_source_and_dispatch(job, key, ledger) do
              conn
              |> put_status(:accepted)
              |> json(%{job_id: job.id, status: job.status, table: table})
            else
              {:error, reason} ->
                Jobs.mark_failed(job, to_string(reason))

                conn
                |> put_status(:bad_gateway)
                |> json(%{errors: %{detail: "staging failed: #{to_string(reason)}"}})
            end
          end
      end
    end
  end

  def create(_conn, _params), do: {:error, :bad_request}

  def show(conn, %{"job_id" => id}) do
    with {:ok, job} <- Jobs.get(id),
         :ok <- Authorize.authorize_job(conn.assigns[:current_user], job, :read) do
      json(conn, data(job))
    end
  end

  def cancel(conn, %{"job_id" => id}) do
    with {:ok, job} <- Jobs.get(id),
         :ok <- Authorize.authorize_job(conn.assigns[:current_user], job, :write),
         {:ok, job} <- Jobs.cancel(job) do
      json(conn, %{job_id: job.id, status: job.status})
    end
  end

  defp original_status(job_id) do
    case Jobs.get(job_id) do
      {:ok, %{status: status}} -> status
      _ -> "succeed"
    end
  end

  # table names are interpolated into SQL by the worker — strict allowlist
  defp validate_table_name(name) when is_binary(name) do
    if Regex.match?(~r/^[a-zA-Z_][a-zA-Z0-9_]{0,127}$/, name) do
      :ok
    else
      {:error, :bad_request}
    end
  end

  defp validate_table_name(_), do: {:error, :bad_request}

  defp data(job) do
    base = %{
      job_id: job.id,
      status: job.status,
      queue: job.queue,
      kind: job.kind,
      table: job.table_name,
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
