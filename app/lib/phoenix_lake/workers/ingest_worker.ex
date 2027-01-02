defmodule PhoenixLake.Workers.IngestWorker do
  @moduledoc """
  Registers an uploaded Parquet file from S3 staging into the landing
  DuckLake catalog — idempotently (Batch A):

    * content-addressed claim: a (landing, table, sha256) loads exactly
      once. Re-delivery of the same file is a no-op succeed referencing
      the original job; claims are released on failure/cancel so
      retries and later re-posts can proceed.
    * first ingest creates the table from the Parquet schema and
      AUTO-REGISTERS it in the catalog — the registry can no longer
      drift from the data plane.
    * later ingests APPEND with additive-only evolution: new columns in
      the file are ALTER-ADDed (registry follows); dropped columns or
      type changes fail loudly BEFORE any write — landing stays clean.
    * every successful load syncs the registry to the live table
      (columns, row_count, current DuckLake snapshot_id).

  Table names and object keys are sanitized upstream (controller /
  S3.staging_key) before reaching SQL.
  """

  use Oban.Worker, queue: :ingest, max_attempts: 3

  require Logger

  alias PhoenixLake.{Catalog, DuckdbClient, Jobs, Repo, ServiceRunner}
  alias PhoenixLake.Schemas.Job

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"job_id" => id} = args}) do
    case Repo.get(Job, id) do
      nil ->
        {:cancel, :job_record_gone}

      %{status: "cancelled"} ->
        {:cancel, :job_cancelled}

      %{source_key: key, table_name: table} = job
      when is_binary(key) and is_binary(table) ->
        safe_ingest(job, args, key, table)

      _malformed ->
        {:cancel, :malformed_job}
    end
  end

  def perform(_job), do: {:cancel, :malformed_job}

  # A crash mid-run (bad payload, service hiccup) must not leak the
  # content claim — release it, mark the row failed, and let Oban retry
  # re-claim from a clean slate.
  defp safe_ingest(job, args, key, table) do
    ingest(job, args, key, table)
  rescue
    error ->
      release(args["sha256"], job.id)

      reason =
        Exception.format(:error, error) |> String.slice(0, 500)

      refresh(job) |> Jobs.update_status("failed", %{error: reason})
      reraise error, __STACKTRACE__
  end

  defp ingest(job, args, key, table) do
    id = job.id
    Jobs.mark_running(job)
    sha256 = args["sha256"]

    case claim(table, sha256, args["byte_size"] || 0, id) do
          {:duplicate, original} ->
            # idempotent no-op: this exact file already landed
            refresh(job)
            |> Jobs.update_status("succeed", %{
              table: table,
              rows_ingested: 0,
              duplicate_of: original
            })

            :ok

          _claimed ->
            case load_into_landing(id, key, table) do
              {:ok, %{rows: rows}} ->
                sync_registry(table, args["byte_size"] || 0)
                refresh(job) |> Jobs.update_status("succeed", %{table: table, rows_ingested: rows})
                :ok

              {:failed, reason} ->
                reason = to_string(reason)

                if deterministic?(reason) do
                  # poison file: park it where ops can inspect it and
                  # skip the pointless retries — the content can never
                  # load no matter how many times we try
                  quarantine(key, id)
                  release(sha256, id)

                  refresh(job)
                  |> Jobs.update_status("failed", %{
                    error: reason <> " — file moved to quarantine/#{id}/"
                  })

                  {:cancel, :quarantined}
                else
                  release(sha256, id)
                  refresh(job) |> Jobs.update_status("failed", %{error: reason})
                  {:error, reason}
                end

              {:cancelled, _reason} ->
                release(sha256, id)
                refresh(job) |> Jobs.update_status("cancelled", nil)
                {:cancel, :job_cancelled}
            end
        end
  end

  # ------------------------------------------------------------------ loading

  defp load_into_landing(job_id, source_key, table) do
    parquet = s3_uri(source_key)

    create_sql =
      "CREATE TABLE landing.#{table} AS SELECT * FROM read_parquet('#{parquet}')"

    case ServiceRunner.run(job_id, create_sql) do
      {:ok, result} ->
        {:ok, %{rows: extract_count(result)}}

      {:failed, reason} ->
        if table_already_exists?(reason) do
          append_with_evolution(job_id, parquet, table)
        else
          {:failed, reason}
        end

      {:cancelled, _reason} = cancelled ->
        cancelled
    end
  end

  # Existing table: diff the file's duckdb-typed schema (parquet footer,
  # via DESCRIBE on the read path) against the live table BEFORE writing.
  # Additive changes evolve — ALTER ADD COLUMN then an explicit-column
  # INSERT; anything that would silently break consumers (dropped
  # columns, type changes) fails loudly without touching the table.
  defp append_with_evolution(job_id, parquet, table) do
    with {:ok, file_cols} <- file_columns(job_id, parquet),
         {:ok, table_cols} <- table_columns(table) do
      case schema_diff(file_cols, table_cols) do
        {:ok, []} ->
          run_append(job_id, "INSERT INTO landing.#{table} SELECT * FROM read_parquet('#{parquet}')")

        {:ok, new_cols} ->
          case add_columns(job_id, table, new_cols) do
            :ok ->
              names = file_cols |> Enum.map_join(", ", & &1.name)
              run_append(job_id, "INSERT INTO landing.#{table} (#{names}) SELECT #{names} FROM read_parquet('#{parquet}')")

            {:failed, reason} ->
              {:failed, reason}

            {:cancelled, _reason} = cancelled ->
              cancelled
          end

        {:error, diff} ->
          {:failed, "incompatible schema for landing.#{table}: #{diff}"}
      end
    end
  end

  defp run_append(job_id, sql) do
    case ServiceRunner.run(job_id, sql) do
      {:ok, result} -> {:ok, %{rows: extract_count(result)}}
      other -> other
    end
  end

  defp add_columns(job_id, table, new_cols) do
    Enum.reduce_while(new_cols, :ok, fn col, :ok ->
      sql = "ALTER TABLE landing.#{table} ADD COLUMN #{col.name} #{col.type}"

      case ServiceRunner.run(job_id, sql) do
        {:ok, _} -> {:cont, :ok}
        {:failed, reason} -> {:halt, {:failed, reason}}
        {:cancelled, reason} -> {:halt, {:cancelled, reason}}
      end
    end)
  end

  # ------------------------------------------------------------ schema diff

  defp schema_diff(file_cols, table_cols) do
    table_by_name = Map.new(table_cols, &{String.downcase(&1.name), &1})
    file_names = MapSet.new(file_cols, &String.downcase(&1.name))
    dropped = Enum.reject(table_cols, &MapSet.member?(file_names, String.downcase(&1.name)))

    {type_changes, new_cols} =
      Enum.reduce(file_cols, {[], []}, fn col, {changed, fresh} ->
        case Map.get(table_by_name, String.downcase(col.name)) do
          nil ->
            {changed, [col | fresh]}

          existing ->
            if normalize_type(existing.type) == normalize_type(col.type) do
              {changed, fresh}
            else
              {[{"#{col.name}: #{existing.type} -> #{col.type}"} | changed], fresh}
            end
        end
      end)

    cond do
      dropped != [] ->
        {:error,
         "file drops column(s) #{Enum.map_join(dropped, ", ", & &1.name)} — " <>
           "loads are additive-only; dropping columns needs an explicit migration"}

      type_changes != [] ->
        {:error, "type change(s) #{Enum.map_join(type_changes, ", ")}}"}

      true ->
        {:ok, Enum.reverse(new_cols)}
    end
  end

  defp normalize_type(type) when is_binary(type), do: type |> String.trim() |> String.upcase()

  # ------------------------------------------------------------- introspection

  # the FILE's duckdb-typed schema: must run on the raw job path — the
  # read path silently strips a leading DESCRIBE and executes the bare
  # SELECT (data rows masquerading as schema rows crashed the diff)
  defp file_columns(job_id, parquet) do
    case ServiceRunner.run(job_id, "DESCRIBE SELECT * FROM read_parquet('#{parquet}')") do
      {:ok, %{"rows" => rows}} -> {:ok, parse_schema_rows(rows)}
      {:failed, reason} -> {:error, to_string(reason)}
      {:cancelled, _reason} = cancelled -> cancelled
    end
  end

  # information_schema, not DESCRIBE tbl: same read-path stripping;
  # table_schema is 'main' — NOT the catalog/db name
  defp table_columns(table) do
    describe(
      "SELECT column_name, data_type, is_nullable FROM information_schema.columns " <>
        "WHERE table_schema = 'main' AND table_name = '#{table}' ORDER BY ordinal_position"
    )
  end

  defp describe(sql) do
    case DuckdbClient.run_query(sql, 10_000, nil, read_only: true) do
      {:ok, %{"rows" => rows}} -> {:ok, parse_schema_rows(rows)}
      {:error, reason} -> {:error, to_string(reason)}
    end
  end

  # DESCRIBE rows: [name, type, null-key, key, default, extra]
  defp parse_schema_rows(rows) do
    Enum.map(rows, fn [name, type, nullable | _] when is_binary(name) ->
      %{name: name, type: type, nullable: nullable == "YES"}
    end)
  end

  # both CREATE AS and INSERT INTO return a single count row
  defp extract_count(%{"rows" => [[count | _] | _]}), do: count
  defp extract_count(_other), do: 0

  defp table_already_exists?(reason) when is_binary(reason) do
    String.contains?(reason, "already exists")
  end

  # deterministic load failures — retrying can never succeed, so the
  # file is quarantined instead of re-attempted. Anything else (service
  # restarts, timeouts) keeps the normal retry path.
  defp deterministic?(reason) when is_binary(reason) do
    String.contains?(reason, "incompatible schema") or
      String.contains?(reason, "No magic bytes") or
      String.contains?(reason, "Parser Error")
  end

  # best-effort server-side move staging/<job>/<file> ->
  # quarantine/<job>/<file>; failures log but never crash the worker
  defp quarantine(source_key, _job_id) do
    qkey = String.replace_prefix(source_key, "staging/", "quarantine/")

    case PhoenixLake.S3.copy_object(source_key, qkey) do
      :ok ->
        PhoenixLake.S3.delete_object(source_key)
        Logger.info("quarantined #{source_key} -> #{qkey}")
        :ok

      {:error, reason} ->
        Logger.warning("quarantine failed for #{source_key}: #{reason}")
        :ok
    end
  end

  defp s3_uri(source_key) do
    cfg = Application.get_env(:phoenix_lake, :s3, [])
    bucket = Keyword.get(cfg, :bucket, "phoenix-lake")
    "s3://#{bucket}/#{source_key}"
  end

  # --------------------------------------------------------- registry sync

  # The registry FOLLOWS the data plane after every successful load:
  # columns := live duckdb schema, row_count := recount, snapshot_id :=
  # current DuckLake snapshot. Creates the registry row on first load
  # (auto-registration). Best-effort: a sync failure never fails the
  # ingest — the data is loaded; the next successful load re-syncs.
  # loaded_bytes: the staged file's size (from the job ledger) — the
  # registry tracks size_bytes as the running sum of loaded file bytes,
  # so table stats show real numbers instead of hiding a zero
  defp sync_registry(table, loaded_bytes) do
    with {:ok, cols} <- table_columns(table),
         {:ok, count} <- live_count(table) do
      columns =
        Enum.map(cols, &%{"name" => &1.name, "type" => &1.type, "nullable" => &1.nullable})

      attrs = %{"columns" => columns, "row_count" => count, "snapshot_id" => current_snapshot()}

      case Catalog.get_table("landing", table) do
        {:ok, row} ->
          Catalog.update_table(
            row,
            Map.put(attrs, "size_bytes", (row.size_bytes || 0) + loaded_bytes)
          )

        {:error, :not_found} ->
          Catalog.create_table(
            Map.put(attrs, "name", table)
            |> Map.put("database", "landing")
            |> Map.put("size_bytes", loaded_bytes)
          )
        end
    else
      reason ->
        Logger.warning("registry sync skipped for landing.#{table}: #{inspect(reason)}")
        :ok
    end
  end

  defp live_count(table) do
    case DuckdbClient.run_query("SELECT count(*) FROM landing.#{table}", 5_000, nil, read_only: true) do
      {:ok, %{"rows" => [[n | _] | _]}} when is_integer(n) -> {:ok, n}
      _ -> {:error, :count_unavailable}
    end
  end

  defp current_snapshot do
    case DuckdbClient.run_query("SELECT max(snapshot_id) FROM ducklake_snapshots('landing')", 5_000, nil, read_only: true) do
      {:ok, %{"rows" => [[n | _] | _]}} when is_integer(n) -> n
      _ -> nil
    end
  end

  # ------------------------------------------------------------ file ledger

  defp claim(_table, nil, _size, _job_id), do: :ok

  defp claim(table, sha256, byte_size, job_id),
    do: Catalog.claim_file("landing", table, sha256, byte_size, job_id)

  defp release(nil, _job_id), do: :ok
  defp release(_sha256, job_id), do: Catalog.release_file_claims(job_id)

  defp refresh(%Job{} = job), do: Repo.get!(Job, job.id)
end
