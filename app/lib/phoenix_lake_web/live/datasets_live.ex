defmodule PhoenixLakeWeb.DatasetsLive do
  @moduledoc """
  Dataset browser (UI_DESIGN.md page 3): database cards (filtered to what
  this user can read) with table lists. Snapshot history/time-travel is a
  scope cut (architecture/M4_UI.md).
  """

  use PhoenixLakeWeb, :live_view

  alias PhoenixLake.Accounts
  alias PhoenixLake.Catalog

  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    databases =
      Catalog.list_databases()
      |> Enum.map(fn db ->
        %{
          name: db.name,
          description: db.description,
          tables: Catalog.list_tables(database: db.name),
          readable: Accounts.granted?(user, :read, db.name, "*")
        }
      end)

    {:ok, assign(socket, databases: databases)}
  end

  def render(assigns) do
    ~H"""
    <h1>Datasets</h1>

    <div class="db-grid">
      <%= for db <- @databases do %>
        <div class="card db-card">
          <div class="db-name">
            <%= if db.readable do %>
              <span class="dot dot-ok"></span>
            <% else %>
              <span class="dot dot-bad"></span>
            <% end %>
            <%= db.name %>
          </div>
          <div class="db-meta">
            <%= db.description || "—" %><br />
            <%= length(db.tables) %> tables
          </div>
          <%= if db.readable do %>
            <%= for t <- Enum.take(db.tables, 6) do %>
              <div style="margin: 2px 0">
                <.link href={"/datasets/#{db.name}/#{t.name}"}><%= t.name %></.link>
                <span style="color: var(--color-muted)">· <%= t.row_count || 0 %> rows</span>
              </div>
            <% end %>
            <%= if length(db.tables) > 6 do %>
              <span style="color: var(--color-muted)">+ <%= length(db.tables) - 6 %> more</span>
            <% end %>
          <% else %>
            <span style="color: var(--color-muted)">no read grant</span>
          <% end %>
        </div>
      <% end %>
    </div>
    """
  end
end
