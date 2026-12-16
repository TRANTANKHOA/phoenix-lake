defmodule PhoenixLake.Workers.IngestWorker do
  @moduledoc """
  Registers an uploaded Parquet file from S3 staging into the landing
  DuckLake catalog: first ingest creates the table from the Parquet schema,
  later ingests append. Table names and object keys are sanitized upstream
  (controller / S3.staging_key) before reaching SQL.
  """

  use Oban.Worker, queue: :ingest, max_attempts: 3

  alias PhoenixLake.Jobs
  alias PhoenixLake.Repo
  alias PhoenixLake.ServiceRunner
  alias PhoenixLake.Schemas.Job

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"job_id" => id}}) do
    case Repo.get(Job, id) do
      nil ->
        {:cancel, :job_record_gone}

      %{status: "cancelled"} ->
        {:cancel, :job_cancelled}

      %{source_key: key, table_name: table} = job
      when is_binary(key) and is_binary(table) ->
        Jobs.mark_running(job)

        case load_into_landing(id, key, table) do
          {:ok, %{rows: rows}} ->
            # dogfood finding (M3): list_tools/describe_table read catalog
            # metadata — keep row_count honest after every load
            update_table_metadata(table, rows)
            refresh(job) |> Jobs.update_status("succeed", %{table: table, rows_ingested: rows})
            :ok

          {:failed, reason} ->
            reason = to_string(reason)
            refresh(job) |> Jobs.update_status("failed", %{error: reason})
            {:error, reason}

          {:cancelled, _reason} ->
            refresh(job) |> Jobs.update_status("cancelled", nil)
            {:cancel, :job_cancelled}
        end

      _malformed ->
        {:cancel, :malformed_job}
    end
  end

  def perform(_job), do: {:cancel, :malformed_job}

  defp load_into_landing(job_id, source_key, table) do
    parquet = s3_uri(source_key)

    create_sql =
      "CREATE TABLE landing.#{table} AS SELECT * FROM read_parquet('#{parquet}')"

    case ServiceRunner.run(job_id, create_sql) do
      {:ok, result} ->
        {:ok, %{rows: extract_count(result)}}

      {:failed, reason} ->
        if table_already_exists?(reason) do
          insert_sql =
            "INSERT INTO landing.#{table} SELECT * FROM read_parquet('#{parquet}')"

          case ServiceRunner.run(job_id, insert_sql) do
            {:ok, result} -> {:ok, %{rows: extract_count(result)}}
            other -> other
          end
        else
          {:failed, reason}
        end

      {:cancelled, _reason} = cancelled ->
        cancelled
    end
  end

  defp table_already_exists?(reason) when is_binary(reason) do
    String.contains?(reason, "already exists")
  end

  # both CREATE AS and INSERT INTO return a single count row
  defp extract_count(%{"rows" => [[count | _] | _]}), do: count
  defp extract_count(_other), do: 0

  defp s3_uri(source_key) do
    cfg = Application.get_env(:phoenix_lake, :s3, [])
    bucket = Keyword.get(cfg, :bucket, "phoenix-lake")
    "s3://#{bucket}/#{source_key}"
  end

  # authoritative count straight from the data plane; a metadata row only
  # exists when the table was registered via POST /v1/table — best effort
  defp update_table_metadata(table, rows_loaded) do
    case PhoenixLake.Catalog.get_table("landing", table) do
      {:ok, row} ->
        total =
          case PhoenixLake.DuckdbClient.run_query("SELECT count(*) FROM landing.#{table}", 5_000, nil) do
            {:ok, %{"rows" => [[n | _] | _]}} when is_integer(n) -> n
            _ -> row.row_count + rows_loaded
          end

        row
        |> PhoenixLake.Schemas.Table.changeset(%{row_count: total})
        |> Repo.update()

      {:error, :not_found} ->
        :ok
    end
  end

  defp refresh(%Job{} = job), do: Repo.get!(Job, job.id)
end
