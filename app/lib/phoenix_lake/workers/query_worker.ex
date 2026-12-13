defmodule PhoenixLake.Workers.QueryWorker do
  @moduledoc """
  Executes async queries: submits the SQL to the DuckDB service as a service
  job, polls it to a terminal state, and mirrors the outcome onto the
  registry row. Polling (rather than a long sync call) keeps a cancellable
  service-side handle alive for the whole run.
  """

  use Oban.Worker, queue: :interactive, max_attempts: 3

  alias PhoenixLake.DuckdbClient
  alias PhoenixLake.Jobs
  alias PhoenixLake.Repo
  alias PhoenixLake.Schemas.Job

  @poll_interval_ms 150
  @deadline_ms 5 * 60 * 1000

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"job_id" => id}}) do
    case Repo.get(Job, id) do
      nil ->
        {:cancel, :job_record_gone}

      %Job{status: "cancelled"} = job ->
        maybe_interrupt_service(job)
        {:cancel, :job_cancelled}

      job ->
        Jobs.mark_running(job)
        run_to_completion(job)
    end
  end

  def perform(_job), do: {:cancel, :malformed_job}

  defp run_to_completion(%Job{} = job) do
    with {:ok, service_job_id} <- DuckdbClient.submit_job(job.sql) do
      Jobs.set_service_job(job, service_job_id)
      poll(job.id, service_job_id, System.monotonic_time(:millisecond) + @deadline_ms)
    else
      {:error, reason} ->
        Jobs.mark_failed(job, reason)
        {:error, reason}
    end
  end

  defp poll(job_id, service_job_id, deadline) do
    # re-read the registry row each cycle so a cancel that lands mid-run
    # is honored immediately
    case Repo.get(Job, job_id) do
      %{status: "cancelled"} = job ->
        maybe_interrupt_service(job)
        {:cancel, :job_cancelled}

      _still_running ->
        case DuckdbClient.get_job(service_job_id) do
          {:ok, %{"status" => "succeed", "result" => result}} ->
            {:ok, job_id} = finish(job_id, "succeed", result)
            :ok

          {:ok, %{"status" => "failed", "error" => error}} ->
            {:ok, job_id} = finish(job_id, "failed", %{error: error})
            {:error, error}

          {:ok, %{"status" => "cancelled"}} ->
            {:ok, job_id} = finish(job_id, "cancelled", nil)
            {:cancel, :job_cancelled}

          {:ok, %{"status" => status}} when status in ["running", "cancelling"] ->
            if System.monotonic_time(:millisecond) > deadline do
              maybe_interrupt_service(%{service_job_id: service_job_id})
              {:ok, job_id} = finish(job_id, "failed", %{error: "query deadline exceeded"})
              {:error, "query deadline exceeded"}
            else
              :timer.sleep(@poll_interval_ms)
              poll(job_id, service_job_id, deadline)
            end

          {:error, :not_found} ->
            {:ok, job_id} = finish(job_id, "failed", %{error: "service job vanished"})
            {:error, "service job vanished"}

          {:error, reason} ->
            # transient client error: retry the poll rather than failing
            if System.monotonic_time(:millisecond) > deadline do
              {:ok, job_id} = finish(job_id, "failed", %{error: to_string(reason)})
              {:error, reason}
            else
              :timer.sleep(@poll_interval_ms)
              poll(job_id, service_job_id, deadline)
            end
        end
    end
  end

  defp finish(job_id, status, result) do
    case Repo.get(Job, job_id) do
      nil -> {:error, :gone}
      job -> Jobs.update_status(job, status, result)
    end
  end

  defp maybe_interrupt_service(%{service_job_id: nil}), do: :ok

  defp maybe_interrupt_service(%{service_job_id: sid}) when is_binary(sid) do
    DuckdbClient.cancel_job(sid)
    :ok
  end
end
