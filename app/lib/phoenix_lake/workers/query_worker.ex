defmodule PhoenixLake.Workers.QueryWorker do
  @moduledoc """
  Executes async queries through the shared ServiceRunner (service-side job
  + polling keeps a cancellable handle for the whole run) and mirrors the
  outcome onto the registry row.
  """

  use Oban.Worker, queue: :interactive, max_attempts: 3

  alias PhoenixLake.Jobs
  alias PhoenixLake.Repo
  alias PhoenixLake.ServiceRunner
  alias PhoenixLake.Schemas.Job

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"job_id" => id} = args}) do
    case Repo.get(Job, id) do
      nil ->
        {:cancel, :job_record_gone}

      %{status: "cancelled"} ->
        {:cancel, :job_cancelled}

      job ->
        Jobs.mark_running(job)

        # read_only rides in the Oban args (MCP-originated queries); the
        # registry row doesn't persist it — a REST retry re-runs writable
        case ServiceRunner.run(id, job.sql, read_only: args["read_only"] == true) do
          {:ok, result} ->
            refresh(job) |> Jobs.update_status("succeed", result)
            :ok

          {:failed, reason} ->
            reason = to_string(reason)
            refresh(job) |> Jobs.update_status("failed", %{error: reason})
            {:error, reason}

          {:cancelled, _reason} ->
            refresh(job) |> Jobs.update_status("cancelled", nil)
            {:cancel, :job_cancelled}
        end
    end
  end

  def perform(_job), do: {:cancel, :malformed_job}

  defp refresh(%Job{} = job), do: Repo.get!(Job, job.id)
end
