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

  @doc "Poll an async-flipped query job — v1: admin role only"
  def get_job(args, user) when is_map(args) do
    with :ok <- require_user(user),
         :ok <- require_admin(user),
         {:ok, job} <- fetch_job(arg(args, :job_id)) do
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

  defp shape_result(%{"columns" => columns, "rows" => rows, "row_count" => total, "duration_ms" => duration}, row_limit) do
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

  defp require_sql(sql) when is_binary(sql) and sql != "", do: :ok
  defp require_sql(_), do: {:error, "'sql' must be a non-empty string"}

  # The grant check authorizes the `database` ARGUMENT — SQL text could
  # still fully-qualify into another catalog (SELECT * FROM refining.x
  # with database: "landing"). Word-bounded scan for other database
  # prefixes; the real fix (per-database ATTACH posture) is future work.
  # REST carries the same gap for human callers (noted in MCP_SERVER.md).
  defp reject_cross_database(sql, database) do
    others =
      ["landing", "refining", "reporting"]
      |> List.delete(database)
      |> Enum.filter(&contains_database_reference?(sql, &1))

    case others do
      [] -> :ok
      [first | _] -> {:error, "forbidden: SQL references database '#{first}' outside the granted '#{database}'"}
    end
  end

  # match "db." and "db<space>AS aliases but not the word inside identifiers:
  # `landing.foo`, `landing AS l`, `from landing;` — prefix-dot is the load-bearing case
  defp contains_database_reference?(sql, db) do
    down = String.downcase(sql)
    Regex.scan(~r/[a-z_][a-z0-9_]*\s*\.\s*[a-z_"']/u, down)
    |> Enum.any?(fn [match | _] ->
      String.trim_trailing(match) |> String.split(~r/\s*\.\s*/) |> hd() == db
    end)
  end

  defp flip_to_job(sql, database) do
    with {:ok, job} <- Jobs.enqueue_query(sql, database, read_only: true) do
      {:ok,
       %{
         async: true,
         job_id: job.id,
         status: job.status,
         note:
           "query exceeded the #{@sync_budget_ms}ms sync budget; call get_job with this job_id to poll (v1: admin role required)"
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

  defp require_admin(%User{role: :admin}), do: :ok
  defp require_admin(_), do: {:error, "forbidden: admin role required (v1 restriction)"}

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
