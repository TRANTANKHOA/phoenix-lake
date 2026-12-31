defmodule PhoenixLake.Jobs do
  @moduledoc """
  The unified job registry behind /v1/query and /v1/job. Owns the contract
  status vocabulary (queued | running | succeed | failed | cancelled |
  retrying), enqueues Oban workers, and routes cancellation through to the
  DuckDB service when a job is executing there.
  """

  import Ecto.Query
  alias PhoenixLake.Repo
  alias PhoenixLake.Schemas.Job
  alias PhoenixLake.Workers.QueryWorker

  # ------------------------------------------------------------------ reading

  def get(id) when is_binary(id) do
    case Repo.get(Job, id) do
      nil -> {:error, :not_found}
      job -> {:ok, job}
    end
  end

  # never select `result` here: stored async-query results can be millions
  # of rows; loading them all at once OOM-killed the app in-container
  @list_fields [
    :id,
    :kind,
    :status,
    :queue,
    :table_name,
    :database,
    :error,
    :created_at,
    :updated_at
  ]

  def list(opts \\ []) do
    from(j in Job, order_by: [desc: j.updated_at], select: map(j, ^@list_fields))
    |> filter_status(opts[:status])
    |> filter_kind(opts[:kind])
    |> filter_queue(opts[:queue])
    |> filter_databases(opts[:databases])
    |> Repo.all()
  end

  # recent jobs with sql visible (list/1 deliberately hides it along with
  # result; these are bounded, UI-facing reads)
  def recent(kind, n) when is_binary(kind) and is_integer(n) and n > 0 do
    from(j in Job,
      where: j.kind == ^kind,
      order_by: [desc: j.updated_at],
      limit: ^n,
      select:
        map(j, [
          :id,
          :kind,
          :status,
          :queue,
          :sql,
          :database,
          :table_name,
          :error,
          :created_at,
          :updated_at
        ])
    )
    |> Repo.all()
  end

  # zombie reaper (PhoenixLake.JobSweeper): non-terminal rows whose
  # updated_at is older than `minutes` — the worker died or the service
  # restarted without finishing them
  def sweep_stale(minutes) when is_integer(minutes) and minutes > 0 do
    cutoff = DateTime.add(DateTime.utc_now(), -minutes * 60, :second)

    from(j in Job,
      where: j.status in ["queued", "running", "retrying", "cancelling"],
      where: j.updated_at < ^cutoff,
      select: j.id
    )
    |> Repo.all()
    |> Enum.map(fn id ->
      case Repo.get(Job, id) do
        nil ->
          nil

        job ->
          {:ok, swept} = mark_failed(job, "stale: worker died or service restarted (sweeper)")
          swept.id
      end
    end)
    |> Enum.reject(&is_nil/1)
  end

  defp filter_status(query, nil), do: query
  defp filter_status(query, status), do: where(query, [j], j.status == ^status)

  defp filter_kind(query, nil), do: query
  defp filter_kind(query, kind), do: where(query, [j], j.kind == ^kind)

  defp filter_queue(query, nil), do: query
  defp filter_queue(query, queue), do: where(query, [j], j.queue == ^queue)

  # SPEC-062: the unified listing is scoped to databases the caller can
  # read (:all = admin or wildcard grant; nil = unscoped internal use)
  defp filter_databases(query, nil), do: query
  defp filter_databases(query, :all), do: query

  defp filter_databases(query, dbs) when is_list(dbs),
    do: where(query, [j], j.database in ^dbs)

  # ---------------------------------------------------------------- creating

  def enqueue_query(sql, database, opts \\ []) do
    id = generate_id()
    read_only = Keyword.get(opts, :read_only, false)
    # read_only persists on the registry row — a REST retry keeps the
    # guarantee (Oban args copy stays for in-flight-job compat)
    worker_args = %{"job_id" => id, "read_only" => read_only}

    with {:ok, job} <-
           %Job{
             id: id,
             kind: "query",
             queue: "interactive",
             sql: sql,
             database: database,
             read_only: read_only
           }
           |> Job.changeset(%{})
           |> Repo.insert(),
         {:ok, %Oban.Job{id: oban_id}} <-
           Oban.insert(QueryWorker.new(worker_args), queue: :interactive) do
      job
      |> Job.changeset(%{oban_job_id: oban_id})
      |> Repo.update()
    end
  end

  def enqueue_ingest(table_name) do
    id = generate_id()

    %Job{id: id, kind: "ingest", queue: "ingest", database: "landing", table_name: table_name}
    |> Job.changeset(%{})
    |> Repo.insert()
  end

  @doc """
  Called by the ingest controller once the upload is durably staged: record
  the source key and dispatch the Oban worker. `ledger` carries the
  content fingerprint (sha256/byte_size) for the idempotency gate.
  """
  def attach_source_and_dispatch(%Job{} = job, source_key, ledger \\ %{}) do
    args = Map.merge(%{"job_id" => job.id}, ledger)

    with {:ok, %Oban.Job{id: oban_id}} <-
           Oban.insert(
             PhoenixLake.Workers.IngestWorker.new(args),
             queue: :ingest
           ) do
      apply_update(job, %{source_key: source_key, oban_job_id: oban_id})
    end
  end

  # ------------------------------------------------------------ transitions

  def update_status(%Job{} = job, status, result) when is_binary(status) do
    attrs = %{status: status}

    attrs =
      if status == "succeed" and is_map(result), do: Map.put(attrs, :result, result), else: attrs

    attrs =
      if status == "failed" and is_map(result) and is_map_key(result, :error),
        do: Map.put(attrs, :error, to_string(result.error)),
        else: attrs

    apply_update(job, attrs)
  end

  def mark_running(%Job{} = job) do
    apply_update(job, %{status: "running"})
  end

  def mark_succeed(%Job{} = job, result) do
    apply_update(job, %{status: "succeed", result: result, error: nil})
  end

  def mark_failed(%Job{} = job, error) do
    apply_update(job, %{status: "failed", error: to_string(error)})
  end

  def set_service_job(%Job{} = job, service_job_id) do
    apply_update(job, %{service_job_id: service_job_id})
  end

  @doc """
  Cancel a job. Queued jobs are marked cancelled (the worker will see it and
  stand down); running jobs are also interrupted on the DuckDB service.
  Terminal jobs report their existing status.
  """
  def cancel(%Job{} = job) do
    case job.status do
      status when status in ["succeed", "failed"] ->
        {:ok, job}

      status when status in ["cancelled", "cancelling"] ->
        {:ok, job}

      _pending ->
        maybe_interrupt_service(job)

        apply_update(job, %{status: "cancelled"})
    end
  end

  @doc """
  Retry a failed or cancelled job: re-enqueue the same work under the same
  API-facing id.
  """
  def retry(%Job{} = job) do
    case job.status do
      status when status in ["failed", "cancelled"] ->
        with {:ok, %Oban.Job{id: oban_id}} <-
               Oban.insert(QueryWorker.new(%{"job_id" => job.id}), queue: :interactive) do
          apply_update(job, %{status: "retrying", oban_job_id: oban_id, service_job_id: nil})
        end

      _other ->
        {:error, :not_retryable}
    end
  end

  defp maybe_interrupt_service(%Job{service_job_id: nil}), do: :ok

  defp maybe_interrupt_service(%Job{service_job_id: sid}) when is_binary(sid) do
    PhoenixLake.DuckdbClient.cancel_job(sid)
    :ok
  end

  defp apply_update(job, attrs) do
    job
    |> Job.changeset(attrs)
    |> Repo.update()
  end

  defp generate_id do
    "job_" <>
      Integer.to_string(System.system_time(:millisecond)) <>
      "_" <>
      Integer.to_string(:rand.uniform(999_999))
  end
end
