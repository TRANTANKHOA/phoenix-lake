defmodule PhoenixLakeWeb.DashboardLive do
  @moduledoc """
  Home: stats, system health, active jobs, recent queries
  (UI_DESIGN.md page 1). Poll every 5s — PubSub push is the follow-up.
  """

  use PhoenixLakeWeb, :live_view

  alias PhoenixLake.Catalog
  alias PhoenixLake.Health
  alias PhoenixLake.Jobs

  @poll_ms 5_000

  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(@poll_ms, self(), :refresh)
    {:ok, load(socket)}
  end

  def render(assigns) do
    ~H"""
    <h1>Dashboard</h1>

    <div class="stats-grid">
      <div class="card stat-card">
        <div class="stat-value"><%= @stats.databases %></div>
        <div class="stat-label">databases</div>
      </div>
      <div class="card stat-card">
        <div class="stat-value"><%= @stats.tables %></div>
        <div class="stat-label">tables</div>
      </div>
      <div class="card stat-card">
        <div class="stat-value"><%= @stats.queries %></div>
        <div class="stat-label">queries run</div>
      </div>
      <div class="card stat-card">
        <div class="stat-value"><%= format_bytes(@stats.storage) %></div>
        <div class="stat-label">storage</div>
      </div>
    </div>

    <div class="two-col">
      <div class="card">
        <h2>Active jobs</h2>
        <%= if @active_jobs == [] do %>
          <p style="color: var(--color-muted)">No active jobs</p>
        <% else %>
          <table>
            <tr>
              <th>Job</th><th>Queue</th><th>Status</th><th>Updated</th>
            </tr>
            <%= for job <- @active_jobs do %>
              <tr>
                <td><.link href={"/jobs##{job.id}"}><%= short_id(job.id) %></.link></td>
                <td><%= job.queue %></td>
                <td><span class={"status-badge status-#{job.status}"}><%= job.status %></span></td>
                <td><%= time_ago(job.updated_at) %></td>
              </tr>
            <% end %>
          </table>
        <% end %>
      </div>

      <div class="card">
        <h2>System health</h2>
        <table>
          <%= for {name, state} <- @health do %>
            <tr>
              <td><%= Atom.to_string(name) |> String.upcase() %></td>
              <td>
                <span class={"dot #{if state == "connected", do: "dot-ok", else: "dot-bad"}"}></span>
                <%= state %>
              </td>
            </tr>
          <% end %>
        </table>
      </div>
    </div>

    <div class="card">
      <h2>Recent queries</h2>
      <%= if @recent_queries == [] do %>
        <p style="color: var(--color-muted)">Nothing yet — run one in the <.link href="/query">Query builder</.link></p>
      <% else %>
        <table>
          <tr><th>Query</th><th>Status</th><th>Duration</th><th>When</th></tr>
          <%= for q <- @recent_queries do %>
            <tr>
              <td style="max-width: 480px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;">
                <code><%= q.sql %></code>
              </td>
              <td><span class={"status-badge status-#{q.status}"}><%= q.status %></span></td>
              <td><%= duration_ms(q) %></td>
              <td><%= time_ago(q.updated_at) %></td>
            </tr>
          <% end %>
        </table>
      <% end %>
    </div>
    """
  end

  def handle_info(:refresh, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    databases = Catalog.list_databases()
    tables = Catalog.list_tables()

    stats = %{
      databases: length(databases),
      tables: length(tables),
      queries: count_queries(),
      storage: Enum.sum(for t <- tables, do: t.size_bytes || 0)
    }

    assign(socket,
      stats: stats,
      health: Health.services(),
      active_jobs: active_jobs(),
      recent_queries: Jobs.recent("query", 5)
    )
  end

  defp active_jobs do
    import Ecto.Query
    alias PhoenixLake.Repo
    alias PhoenixLake.Schemas.Job

    from(j in Job,
      where: j.status in ["queued", "running", "retrying", "cancelling"],
      order_by: [desc: j.updated_at],
      limit: 8,
      select: map(j, [:id, :kind, :status, :queue, :table_name, :updated_at])
    )
    |> Repo.all()
  end

  defp count_queries do
    import Ecto.Query
    alias PhoenixLake.Repo
    alias PhoenixLake.Schemas.Job

    Repo.one(from(j in Job, where: j.kind == "query", select: count(j.id))) || 0
  end

  defp format_bytes(bytes) when is_integer(bytes) do
    cond do
      bytes >= 1_000_000_000 -> "#{Float.round(bytes / 1_000_000_000, 1)} GB"
      bytes >= 1_000_000 -> "#{Float.round(bytes / 1_000_000, 1)} MB"
      bytes >= 1_000 -> "#{div(bytes, 1_000)} KB"
      true -> "#{bytes} B"
    end
  end

  defp short_id(id), do: String.replace_prefix(id, "job_", "…") |> String.slice(-8, 8)

  defp duration_ms(%{updated_at: u, created_at: c}) do
    # rough wall duration from registry timestamps
    "#{DateTime.diff(u, c) * 1000}ms"
  rescue
    _ -> "—"
  end

  def time_ago(%DateTime{} = dt) do
    diff = DateTime.diff(DateTime.utc_now(), dt)

    cond do
      diff < 60 -> "#{diff}s ago"
      diff < 3600 -> "#{div(diff, 60)}m ago"
      true -> "#{div(diff, 3600)}h ago"
    end
  end
end
