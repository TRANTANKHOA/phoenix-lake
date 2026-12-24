defmodule PhoenixLakeWeb.TableLive do
  @moduledoc """
  Table detail (UI_DESIGN.md page 3b): schema viewer, stats, recent
  ingestions. Snapshot time-travel is a scope cut. Grant-gated: viewers
  get the read surface; editors+ see the ingest affordance.
  """

  use PhoenixLakeWeb, :live_view

  alias PhoenixLake.Accounts
  alias PhoenixLake.Catalog

  def mount(%{"database" => database, "table" => table}, _session, socket) do
    user = socket.assigns.current_user

    if Accounts.granted?(user, :read, database, "*") do
      case Catalog.get_table(database, table) do
        {:ok, row} ->
          ingests =
            from_jobs()
            |> Enum.filter(&(&1.table_name == table))

          {:ok,
           assign(socket,
             database: database,
             table: row,
             ingests: ingests,
             can_write: Accounts.granted?(user, :write, database, table)
           )}

        {:error, :not_found} ->
          {:ok, assign(socket, not_found: "#{database}.#{table}")}
      end
    else
      {:ok, assign(socket, forbidden: database)}
    end
  end

  def render(assigns) do
    ~H"""
    <%= if assigns[:forbidden] do %>
      <div class="banner banner-error">No read grant on <%= @forbidden %></div>
    <% else %>
      <%= if assigns[:not_found] do %>
        <div class="banner banner-error">Table not found: <%= @not_found %></div>
      <% else %>
        <h1><%= @database %> › <%= @table.name %></h1>
        <p style="color: var(--color-muted)"><%= @table.description || "No description" %></p>

        <div class="toolbar">
          <.link class="btn secondary" href={"/query?database=#{@database}"}>Query this database</.link>
          <%= if @can_write do %>
            <.link class="btn" href="/ingest">Ingest data</.link>
          <% else %>
            <span class="query-meta">read-only role</span>
          <% end %>
        </div>

        <div class="card" style="margin-bottom: 16px">
          <h2>Schema</h2>
          <table>
            <tr><th>Column</th><th>Type</th><th>Nullable</th><th>Description</th></tr>
            <%= for c <- @table.columns do %>
              <tr>
                <td><code><%= c["name"] %></code></td>
                <td><%= c["type"] %></td>
                <td><%= if c["nullable"], do: "yes", else: "no" %></td>
                <td style="color: var(--color-muted)"><%= c["description"] || "—" %></td>
              </tr>
            <% end %>
          </table>
        </div>

        <div class="card" style="margin-bottom: 16px">
          <h2>Stats</h2>
          <p>
            <strong><%= @table.row_count || 0 %></strong> rows
            <%= if @table.size_bytes do %> ·
              <strong><%= @table.size_bytes %></strong> bytes
            <% end %>
            <%= if @table.snapshot_id do %> · snapshot <%= @table.snapshot_id %><% end %>
            <%= if @table.partition_columns != [] do %>
              · partitioned on <code><%= Enum.join(@table.partition_columns, ", ") %></code>
            <% end %>
          </p>
        </div>

        <div class="card">
          <h2>Recent ingestions</h2>
          <%= if @ingests == [] do %>
            <p style="color: var(--color-muted)">No ingest jobs for this table</p>
          <% else %>
            <table>
              <tr><th>Job</th><th>Status</th><th>Updated</th><th>Error</th></tr>
              <%= for j <- @ingests do %>
                <tr>
                  <td><code><%= j.id %></code></td>
                  <td><span class={"status-badge status-#{j.status}"}><%= j.status %></span></td>
                  <td><%= j.updated_at %></td>
                  <td style="color: var(--color-error)"><%= j.error %></td>
                </tr>
              <% end %>
            </table>
          <% end %>
        </div>
      <% end %>
    <% end %>
    """
  end

  defp from_jobs do
    import Ecto.Query
    alias PhoenixLake.Repo
    alias PhoenixLake.Schemas.Job

    from(j in Job,
      where: j.kind == "ingest",
      order_by: [desc: j.updated_at],
      limit: 50,
      select: map(j, [:id, :status, :table_name, :error, :updated_at])
    )
    |> Repo.all()
  end
end
