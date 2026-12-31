defmodule PhoenixLake.MCP.Server do
  @moduledoc """
  MCP server exposing the lakehouse to AI assistants
  (architecture/MCP_SERVER.md).

  Served at POST /v1/mcp by `Hermes.Server.Transport.StreamableHTTP.Plug`
  behind the same `:api_auth` pipeline as the REST API — hermes'
  request context carries the Auth plug's assigns (current_user,
  current_token) into every tool call's frame, so tools authorize
  through M2 grants with no parallel permission model.

  v1 catalog is read-first: schema exploration plus a read-only query
  tool. Sessions are in-memory (Streamable HTTP); clients re-run the
  initialize handshake after a server restart.
  """

  use Hermes.Server,
    name: "phoenix-lake",
    version: "0.1.0",
    capabilities: [:tools]

  alias Hermes.Server.Response
  alias PhoenixLake.MCP.Tools

  @impl Hermes.Server
  def init(_client_info, frame) do
    {:ok,
     frame
     |> register_tool("list_databases",
       description: "List lakehouse databases: names and descriptions.",
       annotations: %{read_only: true}
     )
     |> register_tool("list_tables",
       description: "List tables in a database with row counts and column summaries.",
       input_schema: %{database: {:required, :string}},
       annotations: %{read_only: true}
     )
     |> register_tool("describe_table",
       description: "Full schema of one table: columns with types and nullability.",
       input_schema: %{database: {:required, :string}, table: {:required, :string}},
       annotations: %{read_only: true}
     )
     |> register_tool("table_stats",
       description:
         "Live stats for one table from the data plane: exact row count and per-column " <>
           "type + null count. Honest for tables the catalog registry has never seen.",
       input_schema: %{database: {:required, :string}, table: {:required, :string}},
       annotations: %{read_only: true}
     )
     |> register_tool("list_snapshots",
       description:
         "Lake snapshot history for a database: snapshot_id, commit time and the tables " <>
           "each commit touched. Time-travel with the query tool: " <>
           "SELECT ... FROM t AT (VERSION => snapshot_id).",
       input_schema: %{database: {:required, :string}, row_limit: :integer},
       annotations: %{read_only: true}
     )
     |> register_tool("query",
       description:
         "Run a read-only SQL query against a lakehouse database. " <>
           "Returns at most row_limit rows (default 200, max 1000) with 4KB per-cell truncation; " <>
           "long queries flip to an async job you poll with get_job. " <>
           "Time travel: append AT (VERSION => snapshot_id) to a table — ids from list_snapshots.",
       input_schema: %{
         sql: {:required, :string},
         database: {:required, :string},
         row_limit: :integer
       },
       annotations: %{read_only: true}
     )
     |> register_tool("query_explain",
       description:
         "EXPLAIN a read-only SELECT: the query plan without executing it. " <>
           "For runtime statistics use the query tool with EXPLAIN ANALYZE SELECT ... " <>
           "(executes the statement; writes behind it stay rejected).",
       input_schema: %{sql: {:required, :string}, database: {:required, :string}},
       annotations: %{read_only: true}
     )
     |> register_tool("get_job",
       description:
         "Poll a job by job_id — requires a read grant on the job's database " <>
           "(same rule as the REST job API).",
       input_schema: %{job_id: {:required, :string}},
       annotations: %{read_only: true}
     )
     |> register_tool("list_jobs",
       description:
         "List recent jobs you can read (async queries + ingests): id, kind, status, " <>
           "database, error. Optional filters: status, kind, database, limit " <>
           "(default 50, max 200).",
       input_schema: %{status: :string, kind: :string, database: :string, limit: :integer},
       annotations: %{read_only: true}
     )}
  end

  @impl Hermes.Server
  def handle_tool_call("list_databases", _args, frame),
    do: reply(Tools.list_databases(%{}, user(frame)), frame)

  def handle_tool_call("list_tables", args, frame),
    do: reply(Tools.list_tables(args, user(frame)), frame)

  def handle_tool_call("describe_table", args, frame),
    do: reply(Tools.describe_table(args, user(frame)), frame)

  def handle_tool_call("table_stats", args, frame),
    do: reply(Tools.table_stats(args, user(frame)), frame)

  def handle_tool_call("list_snapshots", args, frame),
    do: reply(Tools.list_snapshots(args, user(frame)), frame)

  def handle_tool_call("query", args, frame),
    do: reply(Tools.query(args, user(frame)), frame)

  def handle_tool_call("query_explain", args, frame),
    do: reply(Tools.query_explain(args, user(frame)), frame)

  def handle_tool_call("get_job", args, frame),
    do: reply(Tools.get_job(args, user(frame)), frame)

  def handle_tool_call("list_jobs", args, frame),
    do: reply(Tools.list_jobs(args, user(frame)), frame)

  def handle_tool_call(other, _args, frame),
    do: reply({:error, "unknown tool: #{other}"}, frame)

  # ------------------------------------------------------------- formatting

  # the Auth plug's assigns land in the frame on every request
  defp user(frame), do: frame.assigns[:current_user]

  defp reply({:ok, data}, frame) do
    response =
      Response.tool()
      |> Response.text(Jason.encode!(data, pretty: true))

    {:reply, response, frame}
  end

  defp reply({:error, message}, frame) do
    response =
      Response.tool()
      |> Response.error(message)

    {:reply, response, frame}
  end
end
