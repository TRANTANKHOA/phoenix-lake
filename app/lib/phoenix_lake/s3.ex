defmodule PhoenixLake.S3 do
  @moduledoc """
  Minimal unsigned S3 client for the SeaweedFS gateway. The gateway runs
  without an auth config, so it accepts anonymous requests — fine for the
  dev-only compose trust domain. Real S3 (SigV4 signing) arrives with
  production hardening (M1 Task 8 notes / Phase 8).
  """

  alias PhoenixLake.FinchClient

  @receive_timeout 60_000

  def put_object(key, body, content_type \\ "application/octet-stream")
      when is_binary(key) and is_binary(body) do
    headers = [{"content-type", content_type}]

    case Finch.build(:put, object_url(key), headers, body)
         |> Finch.request(FinchClient, receive_timeout: @receive_timeout) do
      {:ok, %Finch.Response{status: status, body: _body}}
      when status in 200..299 ->
        :ok

      {:ok, %Finch.Response{status: status, body: resp_body}} ->
        {:error, "s3 put #{key} -> #{status}: #{resp_body}"}

      {:error, reason} ->
        {:error, "s3 unreachable: #{inspect(reason)}"}
    end
  end

  def staging_key(job_id, filename) do
    safe = filename |> sanitize() |> Path.basename()
    "staging/#{job_id}/#{safe}"
  end

  # keep the object key strictly inside staging/<job>/; callers control the
  # filename so strip anything path- or quote-shaped
  defp sanitize(filename) do
    filename
    |> String.replace(~r/[^A-Za-z0-9._-]/, "_")
    |> String.trim_leading(".")
    |> case do
      "" -> "upload"
      other -> other
    end
  end

  defp object_url(key) do
    cfg = Application.get_env(:phoenix_lake, :s3, [])
    endpoint = cfg |> Keyword.get(:endpoint, "http://localhost:8333") |> String.trim_trailing("/")
    bucket = Keyword.get(cfg, :bucket, "phoenix-lake")
    "#{endpoint}/#{bucket}/#{key}"
  end
end
