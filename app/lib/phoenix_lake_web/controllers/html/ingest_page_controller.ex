defmodule PhoenixLakeWeb.IngestPageController do
  @moduledoc """
  POST /ingest — browser twin of POST /v1/ingest: same staging +
  dispatch path, session auth instead of Bearer. The UI is just another
  API client (M4_UI.md).
  """

  use PhoenixLakeWeb, :html_controller

  alias PhoenixLake.Jobs
  alias PhoenixLake.S3

  def create(conn, %{"file" => %Plug.Upload{path: path, filename: filename}} = params) do
    user = conn.assigns.current_user
    table = params["table"]

    with :ok <- check_write(user),
         :ok <- validate_table_name(table),
         {:ok, job} <- Jobs.enqueue_ingest(table),
         key = S3.staging_key(job.id, filename),
         {:ok, body} <- File.read(path),
         :ok <- S3.put_object(key, body),
         {:ok, job} <- Jobs.attach_source_and_dispatch(job, key) do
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

  def create(conn, _params) do
    conn
    |> put_flash(:error, "Pick a file and a table name")
    |> redirect(to: "/ingest")
  end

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
