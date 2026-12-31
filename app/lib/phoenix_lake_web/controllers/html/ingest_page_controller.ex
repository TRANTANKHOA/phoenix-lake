defmodule PhoenixLakeWeb.IngestPageController do
  @moduledoc """
  POST /ingest — browser twin of POST /v1/ingest: same staging +
  dispatch path, session auth instead of Bearer. The UI is just another
  API client (M4_UI.md).
  """

  use PhoenixLakeWeb, :html_controller

  alias PhoenixLake.{Catalog, Jobs, S3}

  def create(conn, %{"file" => %Plug.Upload{path: path, filename: filename}} = params) do
    user = conn.assigns.current_user
    table = params["table"]

    with :ok <- check_write(user),
         :ok <- validate_table_name(table),
         {:ok, body} <- File.read(path),
         sha = content_sha(body) do
      # same idempotency gate as POST /v1/ingest: a re-upload of known
      # content is acknowledged, not double-loaded
      case Catalog.find_loaded_file("landing", table, sha) do
        {:ok, %{job_id: original_id}} ->
          conn
          |> put_flash(:info, "That file was already loaded — skipped (#{short(original_id)})")
          |> redirect(to: "/ingest?job=#{original_id}")

        {:error, :not_found} ->
          with {:ok, job} <- Jobs.enqueue_ingest(table),
               key = S3.staging_key(job.id, filename),
               :ok <- S3.put_object(key, body),
               {:ok, job} <-
                 Jobs.attach_source_and_dispatch(job, key, %{
                   "sha256" => sha,
                   "byte_size" => byte_size(body)
                 }) do
            redirect(conn, to: "/ingest?job=#{job.id}")
          else
            {:error, :forbidden} ->
              conn
              |> put_flash(:error, "No write grant on landing")
              |> redirect(to: "/ingest")

            {:error, :bad_request} ->
              conn
              |> put_flash(:error, "Table name must match [a-zA-Z_][a-zA-Z0-9_]{0,127}")
              |> redirect(to: "/ingest")

            {:error, reason} ->
              conn
              |> put_flash(:error, "staging failed: #{to_string(reason)}")
              |> redirect(to: "/ingest")
          end
      end
    end
  end

  def create(conn, _params) do
    conn
    |> put_flash(:error, "Pick a file and a table name")
    |> redirect(to: "/ingest")
  end

  defp content_sha(body) do
    :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)
  end

  defp short(id), do: String.replace_prefix(id, "job_", "#")

  defp check_write(user) do
    if PhoenixLake.Accounts.granted?(user, :write, "landing", "*") do
      :ok
    else
      {:error, :forbidden}
    end
  end

  # same allowlist as the API controller — table names reach SQL
  defp validate_table_name(name) when is_binary(name) do
    if Regex.match?(~r/^[a-zA-Z_][a-zA-Z0-9_]{0,127}$/, name) do
      :ok
    else
      {:error, :bad_request}
    end
  end

  defp validate_table_name(_), do: {:error, :bad_request}
end
