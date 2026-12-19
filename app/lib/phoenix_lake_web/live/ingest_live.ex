defmodule PhoenixLakeWeb.IngestLive do
  @moduledoc """
  Ingestion (UI_DESIGN.md page 5): parquet upload + live job status.
  Drag-and-drop styling and multi-file queues are scope cuts; v1 is a
  classic file input + table-name + live-polling status list.

  The upload deliberately goes through the SAME REST endpoint a human
  API client uses (POST /v1/query's sibling POST /v1/ingest) with the
  session user's token — the UI is just another API client.
  """

  use PhoenixLakeWeb, :live_view

  @poll_ms 2_000

  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    if connected?(socket), do: :timer.send_interval(@poll_ms, self(), :refresh)

    {:ok,
     assign(socket,
       can_write: PhoenixLake.Accounts.granted?(user, :write, "landing", "*"),
       # smart default: the last ingested table (UX review P2)
       table: last_table(),
       job_id: nil,
       upload_status: nil,
       upload_error: nil,
       ingests: recent_ingests()
     )}
  end

  def handle_params(%{"job" => job_id}, _uri, socket) do
    {:noreply, assign(socket, job_id: job_id, upload_status: "queued…")}
  end

  def handle_params(_, _uri, socket), do: {:noreply, socket}

  def render(assigns) do
    ~H"""
    <h1>Ingest data</h1>

    <%= if not @can_write do %>
      <div class="banner banner-error">
        Your role can't ingest (needs a write grant on landing).
        The list below is read-only.
      </div>
    <% end %>

    <div class="card" style="margin-bottom: 16px">
      <%= if flash = Phoenix.Flash.get(@flash, :error) do %>
        <div class="banner banner-error"><%= flash %></div>
      <% end %>
      <h2>Upload parquet</h2>
      <form method="post" action="/ingest" enctype="multipart/form-data">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <div class="toolbar">
          <label>Target table (new or existing)
            <input type="text" name="table" phx-change="table" value={@table} placeholder="sensor_readings"
              disabled={!@can_write} />
          </label>
        </div>
        <div class="toolbar">
          <div class="dropzone" data-phx-hook="Dropzone" tabindex="0" role="button"
            aria-label="Choose a parquet file to upload">
            <input type="file" name="file" accept=".parquet" disabled={!@can_write} />
            <div class="dropzone-hint">
              <strong>Drop a .parquet file</strong> or click to browse
              <div class="dropzone-file"></div>
            </div>
          </div>
          <button type="submit" disabled={!@can_write or @table == ""}>Upload</button>
        </div>
      </form>

      <%= if @upload_error do %>
        <div class="banner banner-error"><%= @upload_error %></div>
      <% end %>
      <%= if @upload_status do %>
        <div class="banner banner-info">
          <%= @upload_status %> <%= if @job_id do %>· <code><%= @job_id %></code><% end %>
        </div>
      <% end %>
    </div>

    <div class="card">
      <h2>Recent ingestions</h2>
      <table>
        <tr><th>Job</th><th>Table</th><th>Status</th><th>Rows</th><th>Updated</th><th>Error</th></tr>
        <%= for j <- @ingests do %>
          <tr>
            <td><code><%= j.id %></code></td>
            <td><%= j.table_name || "—" %></td>
            <td><span class={"status-badge status-#{j.status}"}><%= j.status %></span></td>
            <td><%= rows(j) %></td>
            <td><%= j.updated_at %></td>
            <td style="color: var(--color-error)"><%= j.error %></td>
          </tr>
        <% end %>
      </table>
      <%= if @ingests == [] do %>
        <p style="color: var(--color-muted)">Nothing ingested yet</p>
      <% end %>
    </div>
    """
  end

  def handle_event("table", %{"table" => table}, socket) do
    {:noreply, assign(socket, table: table)}
  end

  def handle_info(:refresh, socket) do
    ingests = recent_ingests()
    job_id = socket.assigns.job_id

    upload_status =
      case {job_id, find(ingests, job_id)} do
        {nil, _} -> socket.assigns.upload_status
        {_, nil} -> "queued…"
        {_, %{status: status}} -> status
      end

    {:noreply, assign(socket, ingests: ingests, upload_status: upload_status)}
  end

  defp last_table do
    import Ecto.Query
    alias PhoenixLake.Repo
    alias PhoenixLake.Schemas.Job

    Repo.one(
      from(j in Job,
        where: j.kind == "ingest" and not is_nil(j.table_name),
        order_by: [desc: j.updated_at],
        limit: 1,
        select: j.table_name
      )
    ) || ""
  end

  defp rows(%{status: "succeed"}), do: "—"
  defp rows(_), do: "—"

  defp find(list, id), do: Enum.find(list, &(&1.id == id))

  defp recent_ingests do
    import Ecto.Query
    alias PhoenixLake.Repo
    alias PhoenixLake.Schemas.Job

    from(j in Job,
      where: j.kind == "ingest",
      order_by: [desc: j.updated_at],
      limit: 20,
      select: map(j, [:id, :status, :table_name, :error, :result, :updated_at])
    )
    |> Repo.all()
  end
end
