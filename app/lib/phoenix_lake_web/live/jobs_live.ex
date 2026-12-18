defmodule PhoenixLakeWeb.JobsLive do
  @moduledoc """
  Job monitor (UI_DESIGN.md page 4): status/queue filters, live rows
  (2s poll — PubSub push is the follow-up), cancel/retry, expandable
  detail. Cancel/retry gate on write grant for ingest rows and admin for
  everything else, mirroring the REST surface.
  """

  use PhoenixLakeWeb, :live_view

  import Ecto.Query
  alias PhoenixLake.Jobs
  alias PhoenixLake.Repo
  alias PhoenixLake.Schemas.Job

  @poll_ms 2_000

  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(@poll_ms, self(), :refresh)

    {:ok,
     assign(socket,
       status: "all",
       queue: "all",
       expanded: nil,
       ack: nil,
       jobs: list("all", "all")
     )}
  end

  def render(assigns) do
    ~H"""
    <h1>Jobs</h1>

    <div class="toolbar">
      <label>Status
        <select phx-click="filter" phx-value-kind="status">
          <%= for s <- ["all", "running", "queued", "succeed", "failed", "cancelled", "retrying"] do %>
            <option value={s} selected={s == @status}><%= s %></option>
          <% end %>
        </select>
      </label>
      <label>Queue
        <select phx-click="filter" phx-value-kind="queue">
          <%= for q <- ["all", "interactive", "ingest"] do %>
            <option value={q} selected={q == @queue}><%= q %></option>
          <% end %>
        </select>
      </label>
    </div>

    <%= if @ack do %>
      <div class="banner banner-info"><%= @ack %></div>
    <% end %>

    <div class="card">
      <table>
        <tr><th>Job</th><th>Kind</th><th>Queue</th><th>Status</th><th>Target</th><th>Updated</th><th></th></tr>
        <%= for job <- @jobs do %>
          <tr id={job.id}>
            <td><code><%= job.id %></code></td>
            <td><%= job.kind %></td>
            <td><%= job.queue %></td>
            <td><span class={"status-badge status-#{job.status}"}><%= job.status %></span></td>
            <td><%= job.table_name || job.database || "—" %></td>
            <td><%= job.updated_at %></td>
            <td>
              <button class="secondary" phx-click="toggle" phx-value-id={job.id}>
                <%= if @expanded == job.id, do: "hide", else: "detail" %>
              </button>
            </td>
          </tr>
          <%= if @expanded == job.id do %>
            <tr><td colspan="7">
              <div class="job-detail">
                <%= if job.error do %>
                  <div class="banner banner-error"><%= job.error %></div>
                <% end %>
                <pre><%= job.sql || "table: #{job.table_name}" %></pre>
                <div class="toolbar">
                  <%= if job.status in ["queued", "running", "retrying"] do %>
                    <button phx-click="cancel" phx-value-id={job.id}>Cancel</button>
                  <% end %>
                  <%= if job.status in ["failed", "cancelled"] do %>
                    <button class="secondary" phx-click="retry" phx-value-id={job.id}>Retry</button>
                  <% end %>
                </div>
              </div>
            </td></tr>
          <% end %>
        <% end %>
      </table>
      <%= if @jobs == [] do %>
        <p style="color: var(--color-muted)">No jobs match the filters</p>
      <% end %>
    </div>
    """
  end

  def handle_event("filter", %{"kind" => kind, "value" => value}, socket) do
    status = if kind == "status", do: value, else: socket.assigns.status
    queue = if kind == "queue", do: value, else: socket.assigns.queue
    {:noreply, assign(socket, status: status, queue: queue, jobs: list(status, queue))}
  end

  # select phx-click sends the option's value under "value"
  def handle_event("filter", %{"kind" => _} = params, socket) do
    value = params["value"] || params["selected"] || ""
    handle_event("filter", Map.put(params, "value", value), socket)
  end

  def handle_event("toggle", %{"id" => id}, socket) do
    expanded = if socket.assigns.expanded == id, do: nil, else: id
    {:noreply, assign(socket, expanded: expanded)}
  end

  def handle_event("cancel", %{"id" => id}, socket) do
    with {:ok, job} <- Jobs.get(id),
         :ok <- authorize(socket.assigns.current_user, job),
         {:ok, _} <- Jobs.cancel(job) do
      {:noreply, refresh(socket) |> assign(ack: "Cancelled #{short(id)}")}
    else
      {:error, :forbidden} -> {:noreply, refresh(socket) |> assign(ack: "Not allowed to cancel #{short(id)}")}
      _ -> {:noreply, refresh(socket) |> assign(ack: "Could not cancel #{short(id)}")}
    end
  end

  def handle_event("retry", %{"id" => id}, socket) do
    with {:ok, job} <- Jobs.get(id),
         :ok <- authorize(socket.assigns.current_user, job),
         {:ok, _} <- Jobs.retry(job) do
      {:noreply, refresh(socket) |> assign(ack: "Retrying #{short(id)}")}
    else
      {:error, :not_retryable} -> {:noreply, refresh(socket) |> assign(ack: "#{short(id)} is not retryable")}
      {:error, :forbidden} -> {:noreply, refresh(socket) |> assign(ack: "Not allowed to retry #{short(id)}")}
      _ -> {:noreply, refresh(socket) |> assign(ack: "Could not retry #{short(id)}")}
    end
  end

  defp short(id), do: String.replace_prefix(id, "job_", "#")

  def handle_info(:refresh, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    assign(socket, jobs: list(socket.assigns.status, socket.assigns.queue))
  end

  defp list(status, queue) do
    from(j in Job,
      order_by: [desc: j.updated_at],
      limit: 50,
      select: map(j, [:id, :kind, :status, :queue, :sql, :database, :table_name, :error, :created_at, :updated_at])
    )
    |> filter_status(status)
    |> filter_queue(queue)
    |> Repo.all()
  end

  defp filter_status(query, "all"), do: query
  defp filter_status(query, s), do: Ecto.Query.where(query, [j], j.status == ^s)

  defp filter_queue(query, "all"), do: query
  defp filter_queue(query, q), do: Ecto.Query.where(query, [j], j.queue == ^q)

  # ingest jobs: write-grant holders (incl. admin) may act; query jobs:
  # the read surface mirrors /v1/query — any reader may cancel their own
  # query work, admin may act on anything
  defp authorize(%{role: :admin}, _job), do: :ok

  defp authorize(user, %{kind: "ingest", database: db, table_name: table}) do
    if PhoenixLake.Accounts.granted?(user, :write, db || "landing", table || "*"), do: :ok, else: {:error, :forbidden}
  end

  defp authorize(user, %{kind: "query", database: db}) do
    if PhoenixLake.Accounts.granted?(user, :read, db || "*", "*"), do: :ok, else: {:error, :forbidden}
  end

  defp authorize(_user, _job), do: {:error, :forbidden}
end
