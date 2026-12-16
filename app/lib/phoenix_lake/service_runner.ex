defmodule PhoenixLake.ServiceRunner do
  @moduledoc """
  Shared execution path for jobs that run SQL on the DuckDB service:
  submit as a service-side job, poll to a terminal state, and honor
  registry-row cancellation at every cycle. Keeping the service handle
  alive is what makes cancellation real (interrupt) rather than cosmetic.

  Returns `{:ok, service_result}` | `{:failed, reason}` |
  `{:cancelled, reason}`; callers map outcomes onto their registry row.
  """

  alias PhoenixLake.DuckdbClient
  alias PhoenixLake.Repo
  alias PhoenixLake.Schemas.Job

  @poll_interval_ms 150
  @deadline_ms 5 * 60 * 1000

  def run(job_id, sql, opts \\ []) when is_binary(sql) do
    with {:ok, service_job_id} <- DuckdbClient.submit_job(sql, read_only: Keyword.get(opts, :read_only, false)) do
      set_service_job(job_id, service_job_id)
      poll(job_id, service_job_id, deadline())
    end
  end

  defp deadline, do: System.monotonic_time(:millisecond) + @deadline_ms

  defp poll(job_id, service_job_id, deadline) do
    # re-read the registry row each cycle so a cancel landing mid-run is
    # honored immediately
    case Repo.get(Job, job_id) do
      %{status: "cancelled"} ->
        DuckdbClient.cancel_job(service_job_id)
        {:cancelled, :job_cancelled}

      _still_active ->
        case DuckdbClient.get_job(service_job_id) do
          {:ok, %{"status" => "succeed", "result" => result}} ->
            {:ok, result}

          {:ok, %{"status" => "failed", "error" => error}} ->
            {:failed, error}

          {:ok, %{"status" => "cancelled"}} ->
            {:cancelled, :job_cancelled}

          {:ok, %{"status" => _running_or_cancelling}} ->
            maybe_retry(job_id, service_job_id, deadline)

          {:error, :not_found} ->
            {:failed, "service job vanished"}

          {:error, reason} ->
            maybe_retry(job_id, service_job_id, deadline, to_string(reason))
        end
    end
  end

  defp maybe_retry(job_id, service_job_id, deadline, reason \\ "query deadline exceeded") do
    if System.monotonic_time(:millisecond) > deadline do
      DuckdbClient.cancel_job(service_job_id)
      {:failed, reason}
    else
      :timer.sleep(@poll_interval_ms)
      poll(job_id, service_job_id, deadline)
    end
  end

  defp set_service_job(job_id, service_job_id) do
    case Repo.get(Job, job_id) do
      nil -> :ok
      job -> store_service_job(job, service_job_id)
    end
  end

  defp store_service_job(job, service_job_id) do
    job
    |> Job.changeset(%{service_job_id: service_job_id})
    |> Repo.update()
    :ok
  end
end
