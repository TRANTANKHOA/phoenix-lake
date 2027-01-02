defmodule PhoenixLakeWeb.QueryLive do
  @moduledoc """
  Query builder (UI_DESIGN.md page 2): database select, SQL editor, run
  with the same sync/async flip as POST /v1/query, results table (row
  capped), recent history. Export/history-sidebar are scope cuts.
  """

  use PhoenixLakeWeb, :live_view

  alias PhoenixLake.Accounts
  alias PhoenixLake.Catalog
  alias PhoenixLake.DuckdbClient
  alias PhoenixLake.Jobs

  @default_timeout_ms 30_000
  @row_cap 200  # becomes a socket assign — templates read assigns, not attrs
  @timeout_choices [{"5 s", 5_000}, {"30 s", 30_000}, {"1 m", 60_000}, {"5 m", 300_000}]

  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(2_000, self(), :poll)

    socket =
      assign(socket,
        databases: granted_databases(socket),
        result: nil,
        error: nil,
        job_id: nil,
        status: nil,
        recent: [],
        local_history: [],
        row_cap: @row_cap,
        timeout_ms: @default_timeout_ms,
        timeout_choices: @timeout_choices
      )

    {:ok, socket}
  end

  def handle_params(params, _uri, socket) do
    database = database_from(params, socket)
    {:noreply, assign(socket, database: database, sql: params["sql"] || default_sql(database))}
  end

  defp database_from(%{"database" => db}, socket) do
    if db in granted_databases(socket), do: db, else: default_database(socket)
  end

  defp database_from(_, socket), do: default_database(socket)

  defp default_database(socket) do
    case granted_databases(socket) do
      [first | _] -> first
      [] -> nil
    end
  end

  def render(assigns) do
    ~H"""
    <h1>Query builder</h1>

    <%= if @database == nil do %>
      <div class="banner banner-error">No readable databases for this account.</div>
    <% else %>
      <div class="toolbar">
        <!-- one-input phx-forms: bare per-input phx-change outside a
            form never reaches the server (dogfood find) -->
        <label>Database
          <form phx-change="database">
            <select name="database" id="database">
              <%= for db <- @databases do %>
                <option value={db} selected={db == @database}><%= db %></option>
              <% end %>
            </select>
          </form>
        </label>
        <label>Timeout
          <form phx-change="timeout">
            <select name="timeout_ms">
              <%= for {label, ms} <- @timeout_choices do %>
                <option value={ms} selected={ms == @timeout_ms}><%= label %></option>
              <% end %>
            </select>
          </form>
        </label>
        <button phx-click="run" phx-disable-with="Running…">▶ Run query</button>
        <%= if @job_id do %>
          <span class="query-meta">async job <a href={"/jobs##{@job_id}"}><code><%= @job_id %></code></a>
            <%= if @status do %><span class={"status-badge status-#{@status}"}><%= @status %></span><% end %>
            <%= if @status in ["queued", "running", "retrying"] do %>
              <button class="secondary" phx-click="cancel_job" phx-value-id={@job_id}>Cancel</button>
            <% end %>
          </span>
        <% end %>
      </div>

      <form phx-change="sql" phx-submit="run">
        <textarea class="sql-editor" name="sql" phx-debounce="300"
          data-phx-hook="RunOnModEnter"
          placeholder="SELECT … FROM landing.your_table LIMIT 100"><%= @sql %></textarea>
        <div class="query-meta">⌘/Ctrl+Enter runs · plain Enter is a newline</div>
      </form>

      <%= if @error do %>
        <div class="banner banner-error"><%= @error %></div>
      <% end %>

      <%= if @result do %>
        <div class="card results-wrap" style="margin-top: 16px">
          <div class="query-meta">
            <%= @result["row_count"] %> rows · <%= @result["duration_ms"] %> ms
            <%= if @result["row_count"] > @row_cap do %>
              · showing first <%= @row_cap %> — narrow the query or use the API for full results
            <% end %>
          </div>
          <table>
            <tr><%= for c <- @result["columns"] do %><th><%= c %></th><% end %></tr>
            <%= for row <- Enum.take(@result["rows"], @row_cap) do %>
              <tr>
                <%= for cell <- row do %>
                  <td><.cell value={cell} /></td>
                <% end %>
              </tr>
            <% end %>
          </table>
        </div>
      <% end %>

      <div class="card" style="margin-top: 16px">
        <h2>Recent queries</h2>
        <%= if @recent == [] and @local_history == [] do %>
          <p style="color: var(--color-muted)">No history yet</p>
        <% else %>
          <table>
            <tr><th>Query</th><th>Database</th><th>Status</th></tr>
            <%= for q <- merged_history(@recent, @local_history) do %>
              <tr>
                <td style="max-width: 480px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;">
                  <code><%= q.sql %></code>
                </td>
                <td><%= q.database %></td>
                <td><span class={"status-badge status-#{q.status}"}><%= q.status %></span></td>
              </tr>
            <% end %>
          </table>
        <% end %>
      </div>
    <% end %>
    """
  end

  def handle_event("database", %{"database" => db}, socket) do
    {:noreply, push_patch(socket, to: "/query?database=#{URI.encode_www_form(db)}")}
  end

  def handle_event("sql", %{"sql" => sql}, socket) do
    {:noreply, assign(socket, sql: sql)}
  end

  def handle_event("timeout", %{"timeout_ms" => ms}, socket) do
    case Integer.parse(ms) do
      {n, _} -> {:noreply, assign(socket, timeout_ms: n)}
      :error -> {:noreply, socket}
    end
  end

  def handle_event("run", _, socket) do
    %{current_user: user} = socket.assigns
    sql = String.trim(socket.assigns.sql || "")
    database = socket.assigns.database

    cond do
      sql == "" ->
        {:noreply, assign(socket, error: "Write a query first")}

      not Accounts.granted?(user, :read, database, "*") ->
        {:noreply, assign(socket, error: "No read grant on #{database}")}

      true ->
        # browser surface is read-only like POST /v1/query (SPEC-060)
        case DuckdbClient.run_query(sql, socket.assigns.timeout_ms, database, read_only: true) do
          {:ok, result} ->
            {:noreply,
             assign(socket, result: result, error: nil, job_id: nil, status: nil,
               recent: Jobs.recent("query", 8))}

          {:error, :timeout} ->
            {:ok, job} = Jobs.enqueue_query(sql, database)
            {:noreply, assign(socket, result: nil, error: nil, job_id: job.id, status: job.status)}

          {:error, {:read_only, message}} ->
            {:noreply,
             record_run(socket, sql, database, "failed")
             |> assign(error: "rejected by read-only guard: #{message}")}

          {:error, reason} ->
            {:noreply,
             record_run(socket, sql, database, "failed")
             |> assign(error: to_string(reason))}
        end
    end
  end

  # session-local history: failed sync runs never create a job row, so the
  # Jobs-based list alone lies by omission (UX review P2)
  defp record_run(socket, sql, database, status) do
    entry = %{sql: sql, database: database, status: status}
    assign(socket, local_history: [entry | Enum.take(socket.assigns.local_history, 9)])
  end

  defp merged_history(recent, local) do
    # merge by sql text; job-backed entries win (they carry real status)
    jobs_map = Map.new(recent, &{&1.sql, &1})
    (local ++ recent) |> Enum.uniq_by(& &1.sql) |> Enum.map(&Map.get(jobs_map, &1.sql, &1))
  end

  def handle_info(:poll, socket) do
    # poll the async-flipped job to terminal state
    case socket.assigns[:job_id] do
      nil ->
        {:noreply, assign(socket, recent: Jobs.recent("query", 8))}

      job_id ->
        case Jobs.get(job_id) do
          {:ok, %{status: "succeed", result: result} = job} ->
            {:noreply,
             assign(socket, result: result, status: job.status, recent: Jobs.recent("query", 8))}

          {:ok, %{status: "failed", error: error} = job} ->
            {:noreply, assign(socket, error: error || "query failed", status: job.status)}

          {:ok, job} ->
            {:noreply, assign(socket, status: job.status)}

          {:error, :not_found} ->
            {:noreply, assign(socket, status: nil)}
        end
    end
  end

  # a default that RUNS: the first click must teach success, not a
  # DuckDB error (UX review P1) — placeholder carries the FROM pattern
  defp default_sql(_database), do: "SELECT 1 AS start_here" 

  defp granted_databases(socket) do
    user = socket.assigns.current_user

    Catalog.list_databases()
    |> Enum.filter(&Accounts.granted?(user, :read, &1.name, "*"))
    |> Enum.map(& &1.name)
  end

  defp cell(assigns) do
    ~H"""
    <%= case @value do
      nil -> "—"
      v when is_binary(v) or is_number(v) -> v
      v -> inspect(v)
    end %>
    """
  end
end
