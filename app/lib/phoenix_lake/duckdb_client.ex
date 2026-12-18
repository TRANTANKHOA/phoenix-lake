defmodule PhoenixLake.DuckdbClient do
  @moduledoc """
  HTTP client for the DuckDB compute service (the data plane). Sync queries
  honor the caller's timeout budget; async jobs return a service-side handle
  used later for polling and real cancellation.
  """

  alias PhoenixLake.FinchClient

  # A sync budget below one HTTP round-trip can never complete in time —
  # report it as a timeout so callers flip straight to the async registry
  # (SPEC-022 in the deterministic limit; keeps tiny timeout_ms values
  # from racing the service's statement timer on fast hardware, which
  # flaked CI 202-vs-200).
  @sync_floor_ms 50

  def run_query(sql, timeout_ms, database, opts \\ [])

  def run_query(_sql, timeout_ms, _database, _opts)
      when is_integer(timeout_ms) and timeout_ms < @sync_floor_ms,
      do: {:error, :timeout}

  def run_query(sql, timeout_ms, database, opts) do
    body =
      Jason.encode!(%{
        sql: sql,
        timeout_ms: timeout_ms,
        database: database,
        read_only: Keyword.get(opts, :read_only, false)
      })

    case request(:post, "/query", body, receive_timeout: timeout_ms + 5_000) do
      {:ok, 200, %{} = result} ->
        {:ok, result}

      {:ok, 408, _body} ->
        {:error, :timeout}

      {:ok, 403, %{"error" => error}} ->
        {:error, {:read_only, error}}

      {:ok, _status, %{"error" => error}} ->
        {:error, error}

      {:ok, status, _body} ->
        {:error, "duckdb service returned #{status}"}

      {:error, reason} ->
        {:error, "duckdb service unreachable: #{inspect(reason)}"}
    end
  end

  def submit_job(sql, opts \\ []) do
    body =
      Jason.encode!(%{sql: sql, read_only: Keyword.get(opts, :read_only, false)})

    case request(:post, "/jobs", body) do
      {:ok, 202, %{"job_id" => service_job_id}} -> {:ok, service_job_id}
      {:ok, 403, %{"error" => error}} -> {:error, {:read_only, error}}
      {:ok, _status, body} -> {:error, inspect(body)}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  def get_job(service_job_id) do
    case request(:get, "/jobs/#{service_job_id}", nil) do
      {:ok, 200, body} -> {:ok, body}
      {:ok, 404, _body} -> {:error, :not_found}
      {:ok, _status, body} -> {:error, inspect(body)}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  def cancel_job(service_job_id) do
    case request(:post, "/jobs/#{service_job_id}/cancel", nil) do
      {:ok, 200, %{"status" => status}} -> {:ok, status}
      {:ok, 404, _body} -> {:error, :not_found}
      {:ok, _status, body} -> {:error, inspect(body)}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  defp request(method, path, body, opts \\ []) do
    cfg = Application.get_env(:phoenix_lake, :duckdb_service, [])
    host = Keyword.get(cfg, :host, "localhost")
    port = Keyword.get(cfg, :port, 6321)
    url = "http://#{host}:#{port}#{path}"

    headers = [{"content-type", "application/json"}, {"accept", "application/json"}]

    finch_opts = [receive_timeout: Keyword.get(opts, :receive_timeout, 30_000)]

    method
    |> Finch.build(url, headers, body)
    |> Finch.request(FinchClient, finch_opts)
    |> case do
      {:ok, %Finch.Response{status: status, body: raw}} ->
        decoded = decode(raw)
        {:ok, status, decoded}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp decode(raw) do
    case Jason.decode(raw) do
      {:ok, map} when is_map(map) -> map
      _other -> %{}
    end
  end
end
