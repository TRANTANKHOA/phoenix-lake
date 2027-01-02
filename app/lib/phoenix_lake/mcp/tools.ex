defmodule PhoenixLake.MCP.Tools do
  @moduledoc """
  MCP tool implementations (architecture/MCP_SERVER.md) — pure logic,
  hermes-free: each takes the JSON-decoded arguments plus the
  authenticated user (flowed in from the Auth plug's assigns) and
  returns `{:ok, data}` or `{:error, message}`. `PhoenixLake.MCP.Server`
  owns registration and response formatting.

  Authorization goes through `PhoenixLake.Accounts.granted?/4` — the
  same M2 grant model the REST API uses; tool failures surface as
  `isError: true` text, not JSON-RPC errors.
  """

  alias PhoenixLake.Accounts
  alias PhoenixLake.Accounts.User
  alias PhoenixLake.Catalog
  alias PhoenixLake.DuckdbClient
  alias PhoenixLake.Jobs

  # MCP safety rails (architecture/MCP_SERVER.md). The sync budget must
  # fit inside hermes' hardcoded 5s plug→transport GenServer.call — the
  # design doc's 15s would time the request out at the transport layer.
  @row_limit_default 200
  @row_limit_cap 1_000
  @cell_cap_bytes 4_096
  @sync_budget_ms 4_000
  @job_limit_default 50
  @job_limit_cap 200
  # identifiers interpolated into stats SQL (DuckdbClient takes no bind
  # params) — validated before use, never quoted from raw input
  @identifier ~r/^[a-zA-Z_][a-zA-Z0-9_]*$/

  # ------------------------------------------------------------ catalog tools

  @doc "names + descriptions from the catalog — any authenticated user"
  def list_databases(_args, user) do
    with :ok <- require_user(user) do
      databases =
        Catalog.list_databases()
        |> Enum.map(&%{name: &1.name, description: &1.description})

      {:ok, %{databases: databases}}
    end
  end

  # peri's validation normalizes argument keys to atoms — accept either
  defp arg(args, key) when is_map(args) and is_atom(key) do
    Map.get(args, key) || Map.get(args, Atom.to_string(key))
  end

  @doc "tables + row counts + column summaries — read grant on the database"
  def list_tables(args, user) when is_map(args) do
    database = arg(args, :database)

    with :ok <- require_user(user),
         :ok <- require_read(user, database),
         {:ok, _db} <- fetch_database(database) do
      tables =
        Catalog.list_tables(database: database)
        |> Enum.map(fn table ->
          %{
            name: table.name,
            description: table.description,
            row_count: table.row_count,
            size_bytes: table.size_bytes,
            partition_columns: table.partition_columns,
            columns: Enum.map(table.columns, fn c -> %{name: c["name"], type: c["type"]} end)
          }
        end)

      {:ok, %{database: database, tables: tables}}
    end
  end

  def list_tables(_args, _user), do: {:error, "'database' is required"}

  @doc "full column schema (name/type/nullable) — read grant on the database"
  def describe_table(args, user) when is_map(args) do
    database = arg(args, :database)
    table = arg(args, :table)

    with :ok <- require_user(user),
         :ok <- require_read(user, database),
         {:ok, row} <- fetch_table(database, table) do
      {:ok,
       %{
         database: database,
         table: row.name,
         description: row.description,
         row_count: row.row_count,
         size_bytes: row.size_bytes,
         partition_columns: row.partition_columns,
         columns: row.columns
       }}
    end
  end

  def describe_table(_args, _user), do: {:error, "both 'database' and 'table' are required"}

  @doc """
  Live per-table stats from the data plane — exact row count and
  per-column type + null count, computed against DuckDB rather than the
  app registry, so they stay honest for tables the registry has never
  seen (ingest does not auto-register).
  """
  def table_stats(args, user) when is_map(args) do
    database = arg(args, :database)
    table = arg(args, :table)

    with :ok <- require_user(user),
         :ok <- require_read(user, database),
         {:ok, _db} <- fetch_database(database),
         :ok <- require_identifier(table),
         {:ok, columns} <- fetch_data_plane_columns(database, table) do
      case count_nulls(database, table, columns) do
        {:ok, row_count, nulls} ->
          {:ok,
           %{
             database: database,
             table: table,
             row_count: row_count,
             columns: nulls
           }}

        {:error, :timeout} ->
          {:error, "stats exceeded the #{@sync_budget_ms}ms sync budget"}

        {:error, reason} ->
          {:error, to_string(reason)}
      end
    end
  end

  def table_stats(_args, _user), do: {:error, "both 'database' and 'table' are required"}

  @doc """
  Lake snapshot history for a database — snapshot_id, commit time and
  which tables each commit touched, straight from the DuckLake catalog.
  Pair with query for time travel: `FROM t AT (VERSION => n)` is plain
  SELECT syntax the query tool already accepts.
  """
  def list_snapshots(args, user) when is_map(args) do
    database = arg(args, :database)
    row_limit = clamp_row_limit(arg(args, :row_limit))

    with :ok <- require_user(user),
         :ok <- require_read(user, database),
         {:ok, _db} <- fetch_database(database) do
      # fetch_database validates the name against the catalog before it
      # is interpolated into the table-function argument
      # changes is a MAP — cast to VARCHAR or the service serializes the
      # Rust debug repr ("OrderedMap([(Text(...))])") into the response
      sql = """
      SELECT snapshot_id, snapshot_time, schema_version, changes::VARCHAR AS changes
      FROM ducklake_snapshots('#{database}')
      ORDER BY snapshot_id
      """

      case DuckdbClient.run_query(sql, @sync_budget_ms, database, read_only: true) do
        {:ok, result} ->
          snapshots =
            shape_result(result, row_limit).rows
            |> Enum.map(&shape_snapshot/1)

          {:ok, %{database: database, snapshots: snapshots}}

        {:error, :timeout} ->
          {:error, "snapshot listing exceeded the #{@sync_budget_ms}ms sync budget"}

        {:error, reason} ->
          {:error, to_string(reason)}
      end
    end
  end

  def list_snapshots(_args, _user), do: {:error, "'database' is required"}

  # ------------------------------------------------------------- query tools

  @doc """
  Read-only query with MCP-friendly shaping: row caps (default 200, hard
  cap 1000), per-cell 4KB truncation, and an async flip to the M1 jobs
  registry when the sync budget is exceeded.
  """

  def query(args, user) when is_map(args) do
    sql = arg(args, :sql)
    database = arg(args, :database)
    row_limit = clamp_row_limit(arg(args, :row_limit))

    with :ok <- require_user(user),
         :ok <- require_read(user, database),
         :ok <- require_sql(sql),
         :ok <- reject_cross_database(sql, database) do
      case DuckdbClient.run_query(sql, @sync_budget_ms, database, read_only: true) do
        {:ok, result} ->
          {:ok, shape_result(result, row_limit)}

        {:error, :timeout} ->
          flip_to_job(sql, database)

        {:error, {:read_only, message}} ->
          {:error, "rejected by read-only guard: #{message}"}

        {:error, reason} ->
          {:error, to_string(reason)}
      end
    end
  end

  def query(_args, _user), do: {:error, "'sql' and 'database' are required"}

  @doc """
  Query plan for a read-only SELECT, without executing it. For runtime
  statistics use the query tool with `EXPLAIN ANALYZE SELECT ...` —
  that executes the statement, and the data-plane guard classifies the
  explained payload so writes behind it are still rejected.
  """
  def query_explain(args, user) when is_map(args) do
    sql = arg(args, :sql)
    database = arg(args, :database)

    with :ok <- require_user(user),
         :ok <- require_read(user, database),
         :ok <- require_sql(sql),
         :ok <- reject_cross_database(sql, database) do
      case DuckdbClient.run_query("EXPLAIN #{sql}", @sync_budget_ms, database, read_only: true) do
        {:ok, result} ->
          {:ok, shape_result(result, @row_limit_default)}

        {:error, {:read_only, message}} ->
          {:error, "rejected by read-only guard: #{message}"}

        {:error, :timeout} ->
          {:error, "planning exceeded the #{@sync_budget_ms}ms sync budget"}

        {:error, reason} ->
          {:error, to_string(reason)}
      end
    end
  end

  def query_explain(_args, _user), do: {:error, "'sql' and 'database' are required"}

  # -------------------------------------------------------------- job tools

  @doc """
  Recent jobs the caller can read (async queries + ingests): id, kind,
  status, database, error. Scoped to databases with a read grant — the
  same SPEC-062 rule as the REST /v1/job listing.
  """
  def list_jobs(args, user) when is_map(args) do
    status = arg(args, :status)
    kind = arg(args, :kind)
    database = arg(args, :database)
    limit = clamp_job_limit(arg(args, :limit))

    with :ok <- require_user(user),
         :ok <- maybe_require_read(user, database) do
      databases =
        if is_binary(database) do
          [database]
        else
          case Accounts.readable_databases(user) do
            :all -> nil
            dbs -> dbs
          end
        end

      jobs =
        Jobs.list(status: status, kind: kind, databases: databases)
        |> Enum.take(limit)
        |> Enum.map(fn job ->
          %{
            job_id: job.id,
            kind: job.kind,
            status: job.status,
            queue: job.queue,
            database: job.database,
            table_name: job.table_name,
            error: job.error,
            updated_at: job.updated_at
          }
        end)

      {:ok, %{jobs: jobs, returned: length(jobs)}}
    end
  end

  def list_jobs(_args, _user),
    do: {:error, "optional args: status, kind, database, limit"}

  @doc """
  Poll a job by job_id — read grant on the job's database (mirrors the
  REST /v1/job show rule; ingest jobs live in landing).
  """
  def get_job(args, user) when is_map(args) do
    with :ok <- require_user(user),
         {:ok, job} <- fetch_job(arg(args, :job_id)),
         :ok <- require_read(user, job.database || "landing") do
      case {job.status, job.kind} do
        {"succeed", "query"} ->
          {:ok,
           job.result
           |> shape_result(@row_limit_default)
           |> Map.put(:job_id, job.id)
           |> Map.put(:status, "succeed")}

        # ingest results have a different shape — return the payload
        # verbatim instead of FunctionClauseError-ing the transport
        {"succeed", _other_kind} ->
          {:ok, %{job_id: job.id, status: "succeed", result: job.result}}

        {"failed", _} ->
          {:ok, %{job_id: job.id, status: "failed", error: job.error}}

        {status, _} ->
          {:ok, %{job_id: job.id, status: status}}
      end
    end
  end

  def get_job(_args, _user), do: {:error, "'job_id' is required"}

  # ------------------------------------------------------------- shaping

  defp shape_result(
         %{"columns" => columns, "rows" => rows, "row_count" => total, "duration_ms" => duration},
         row_limit
       ) do
    returned = Enum.take(rows, row_limit)

    %{
      columns: columns,
      rows: Enum.map(returned, fn row -> Enum.map(row, &cap_cell/1) end),
      returned_rows: length(returned),
      total_rows: total,
      truncated: total > length(returned),
      duration_ms: duration
    }
  end

  # a runaway text column must not blow the client's context
  defp cap_cell(binary) when is_binary(binary) do
    case byte_size(binary) do
      size when size > @cell_cap_bytes ->
        String.slice(binary, 0, @cell_cap_bytes) <>
          "…[truncated #{size - @cell_cap_bytes} bytes]"

      _ ->
        binary
    end
  end

  defp cap_cell(list) when is_list(list), do: Enum.map(list, &cap_cell/1)
  defp cap_cell(other), do: other

  defp clamp_row_limit(nil), do: @row_limit_default
  defp clamp_row_limit(n) when is_integer(n) and n > 0, do: min(n, @row_limit_cap)

  defp clamp_row_limit(n) when is_binary(n) do
    case Integer.parse(n) do
      {n, _} -> clamp_row_limit(n)
      :error -> @row_limit_default
    end
  end

  defp clamp_row_limit(_), do: @row_limit_default

  defp clamp_job_limit(nil), do: @job_limit_default
  defp clamp_job_limit(n) when is_integer(n) and n > 0, do: min(n, @job_limit_cap)

  defp clamp_job_limit(n) when is_binary(n) do
    case Integer.parse(n) do
      {n, _} -> clamp_job_limit(n)
      :error -> @job_limit_default
    end
  end

  defp clamp_job_limit(_), do: @job_limit_default

  # ------------------------------------------------------------------ stats

  # DuckdbClient.run_query takes no bind params, so identifiers are
  # validated against a strict allowlist regex before interpolation —
  # never quoted from raw input.
  defp require_identifier(name) when is_binary(name) do
    if Regex.match?(@identifier, name),
      do: :ok,
      else: {:error, "'table' must be a plain identifier (letters, digits, underscore)"}
  end

  defp require_identifier(_), do: {:error, "'table' must be a plain identifier"}

  # information_schema lives under the 'main' schema, not the database
  # name (f40bded lesson); empty result = no such table in the data plane
  defp fetch_data_plane_columns(database, table) do
    sql = """
    SELECT column_name, data_type, is_nullable
    FROM information_schema.columns
    WHERE table_schema = 'main' AND table_name = '#{table}'
    ORDER BY ordinal_position
    """

    case DuckdbClient.run_query(sql, @sync_budget_ms, database, read_only: true) do
      {:ok, %{"rows" => []}} ->
        {:error, "table '#{database}.#{table}' not found in the data plane"}

      {:ok, %{"rows" => rows}} ->
        {:ok,
         Enum.map(rows, fn [name, type, nullable] ->
           %{name: name, type: type, nullable: nullable}
         end)}

      {:error, :timeout} ->
        {:error, "stats exceeded the #{@sync_budget_ms}ms sync budget"}

      {:error, reason} ->
        {:error, to_string(reason)}
    end
  end

  # one aggregate pass: exact row count plus per-column non-null counts
  # (nulls = row_count - count(col)); column names come from
  # information_schema and are escape-quoted anyway
  defp count_nulls(database, table, columns) do
    selects =
      Enum.map(columns, fn %{name: name} ->
        ~s{count("#{escape(name)}") AS "#{escape(name)}"}
      end)
      |> Enum.join(", ")

    sql = "SELECT count(*) AS __row_count, #{selects} FROM #{database}.#{table}"

    case DuckdbClient.run_query(sql, @sync_budget_ms, database, read_only: true) do
      {:ok, %{"columns" => cols, "rows" => [row]}} ->
        values = Enum.zip(cols, row) |> Map.new()
        row_count = values["__row_count"]

        nulls =
          Enum.map(columns, fn %{name: name, type: type, nullable: nullable} ->
            non_null = values[name] || 0
            %{name: name, type: type, nullable: nullable, null_count: row_count - non_null}
          end)

        {:ok, row_count, nulls}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp escape(name), do: String.replace(name, "\"", "\"\"")

  # ------------------------------------------------------------- snapshots

  # a snapshot row as the engine returns it: [id, micros, schema_version,
  # changes] — changes is DuckLake's commit summary stringified by the
  # service's JSON encoder; the table names in it are the useful part
  # matches the VARCHAR form of the changes map:
  # {tables_created=[main.debtors], tables_inserted_into=[main.payments]}
  @changes_table ~r/main\.([a-zA-Z0-9_]+)/s

  defp shape_snapshot([id, time, schema_version, changes]) do
    %{
      snapshot_id: id,
      committed_at: micros_to_iso(time),
      schema_version: schema_version,
      tables_touched: touched_tables(changes),
      changes: cap_cell(changes)
    }
  end

  defp shape_snapshot(row), do: row

  defp touched_tables(changes) when is_binary(changes) do
    @changes_table
    |> Regex.scan(changes, capture: :all_but_first)
    |> List.flatten()
    |> Enum.uniq()
  end

  defp touched_tables(_), do: []

  # ducklake snapshot_time is microseconds since the epoch; the service
  # JSON-encodes it as an integer (or its string form)
  defp micros_to_iso(micros) when is_integer(micros) do
    DateTime.from_unix!(micros, :microsecond) |> DateTime.to_iso8601()
  end

  defp micros_to_iso(micros) when is_binary(micros) do
    case Integer.parse(micros) do
      {n, _} -> micros_to_iso(n)
      :error -> micros
    end
  end

  defp micros_to_iso(other), do: other

  defp require_sql(sql) when is_binary(sql) and sql != "", do: :ok
  defp require_sql(_), do: {:error, "'sql' must be a non-empty string"}

  # The grant check authorizes the `database` ARGUMENT — SQL text could
  # still fully-qualify into another catalog (SELECT * FROM refining.x
  # with database: "landing"). Shared with the REST query controller via
  # PhoenixLake.SqlGuard; the real fix (per-database ATTACH posture) is
  # future work. Catalogs resolve dynamically so admin-created databases
  # are covered too.
  defp reject_cross_database(sql, database) do
    catalogs = Catalog.list_databases() |> Enum.map(& &1.name)
    PhoenixLake.SqlGuard.reject_cross_database(sql, database, catalogs)
  end

  defp flip_to_job(sql, database) do
    with {:ok, job} <- Jobs.enqueue_query(sql, database, read_only: true) do
      {:ok,
       %{
         async: true,
         job_id: job.id,
         status: job.status,
         note:
           "query exceeded the #{@sync_budget_ms}ms sync budget; call get_job with this job_id to poll"
       }}
    end
  end

  defp fetch_job(id) when is_binary(id) and id != "" do
    case Jobs.get(id) do
      {:ok, job} -> {:ok, job}
      {:error, :not_found} -> {:error, "job '#{id}' not found"}
    end
  end

  defp fetch_job(_), do: {:error, "'job_id' must be a non-empty string"}

  # ------------------------------------------------------------------ guards

  defp require_user(%User{}), do: :ok
  defp require_user(_), do: {:error, "unauthenticated: no user on this request"}

  defp require_read(%User{} = user, database) do
    if Accounts.granted?(user, :read, database, "*") do
      :ok
    else
      {:error, "forbidden: no read grant on database '#{database}'"}
    end
  end

  # list_jobs: a database filter narrows inside the caller's own scope,
  # so it must ALSO be readable
  defp maybe_require_read(_user, nil), do: :ok
  defp maybe_require_read(user, database), do: require_read(user, database)

  defp fetch_database(database) do
    case Catalog.get_database(database) do
      {:ok, db} -> {:ok, db}
      {:error, :not_found} -> {:error, "database '#{database}' not found"}
    end
  end

  # {:error, :not_found} would blow the binary guard on Response.error/2
  defp fetch_table(database, table) do
    case Catalog.get_table(database, table) do
      {:ok, row} -> {:ok, row}
      {:error, :not_found} -> {:error, "table '#{database}.#{table}' not found"}
    end
  end
end
