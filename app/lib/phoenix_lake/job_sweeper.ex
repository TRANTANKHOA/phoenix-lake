defmodule PhoenixLake.JobSweeper do
  @moduledoc """
  Marks zombie jobs failed. A worker crash or a duckdb-service restart
  leaves registry rows stuck in queued/running forever (UX review P1: the
  dashboard showed a 23h-old "running" job). ServiceRunner's own deadline
  is 5 minutes with 3 attempts ≈ 15 min of legitimate lifetime; 30 minutes
  is safely beyond anything alive.
  """

  use GenServer

  require Logger
  alias PhoenixLake.Jobs

  @interval_ms 60_000
  @stale_after_min 30

  def start_link(opts \\ []),
    do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    sweep()
    Process.send_after(self(), :sweep, @interval_ms)
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    sweep()
    Process.send_after(self(), :sweep, @interval_ms)
    {:noreply, state}
  end

  defp sweep do
    case Jobs.sweep_stale(@stale_after_min) do
      [] ->
        :ok

      ids ->
        # a reaped job can no longer finish loading its content — release
        # the file claims it held so re-posts aren't false-duplicates
        Enum.each(ids, &PhoenixLake.Catalog.release_file_claims/1)
        Logger.info("swept #{length(ids)} stale job(s): #{inspect(ids)}")
    end
  end
end
