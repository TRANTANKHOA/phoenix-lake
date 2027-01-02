defmodule PhoenixLake.S3 do
  @moduledoc """
  Minimal unsigned S3 client for the SeaweedFS gateway. The gateway runs
  without an auth config, so it accepts anonymous requests — fine for the
  dev-only compose trust domain. Real S3 (SigV4 signing) arrives with
  production hardening (M1 Task 8 notes / Phase 8).

  Batch C: `hash_file/1` + `stream_upload/2,3` keep uploads out of app
  memory — files chunk straight into S3 (multipart above the threshold)
  while the sha256 folds incrementally, so a multi-GB parquet never
  materialises in a process.

  Batch D: every request is AWS SigV4-signed via
  `PhoenixLake.S3.Signature` when `:access_key_id` is configured;
  without credentials the client stays anonymous (unsigned fallback).
  """

  alias PhoenixLake.FinchClient
  alias PhoenixLake.S3.Signature

  @receive_timeout 60_000

  # signs the request in place when credentials are configured
  defp signed(method, url, headers, body) do
    headers =
      if Signature.configured?() do
        Signature.sign(method, url, headers, body)
      else
        headers
      end

    Finch.build(method, url, headers, body)
  end
  # S3 multipart parts must be >= 5MiB except the last; 8MiB gives
  # headroom. Files at or below the threshold go as a single PUT.
  @multipart_chunk 8 * 1024 * 1024
  @multipart_threshold 8 * 1024 * 1024
  @hash_chunk 1024 * 1024

  # ---------------------------------------------------------------- writing

  @doc """
  Upload a local file to `key` without holding it in memory. Files above
  the threshold use the S3 multipart API in 8MiB parts; smaller ones go
  as a single PUT.
  """
  def stream_upload(key, path, content_type \\ "application/octet-stream")
      when is_binary(key) and is_binary(path) do
    case File.stat(path) do
      {:ok, %{size: size}} when size > @multipart_threshold ->
        multipart_upload(key, path, content_type)

      {:ok, _} ->
        with {:ok, body} <- File.read(path) do
          put_object(key, body, content_type)
        end

      {:error, reason} ->
        {:error, "s3 stream_upload: unreadable file #{path}: #{inspect(reason)}"}
    end
  end

  def put_object(key, body, content_type \\ "application/octet-stream")
      when is_binary(key) and is_binary(body) do
    headers = [{"content-type", content_type}]

    case signed(:put, object_url(key), headers, body)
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

  # ---------------------------------------------------------------- hashing

  @doc "sha256 + byte size in one pass — constant memory regardless of file size."
  def hash_file(path) when is_binary(path) do
    hash =
      path
      |> File.stream!([:read], @hash_chunk)
      |> Enum.reduce(:crypto.hash_init(:sha256), fn chunk, acc ->
        :crypto.hash_update(acc, chunk)
      end)
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    {:ok, hash, File.stat!(path).size}
  end

  # ---------------------------------------------------------------- reading

  def get_object(key) when is_binary(key) do
    case signed(:get, object_url(key), [], "")
         |> Finch.request(FinchClient, receive_timeout: @receive_timeout) do
      {:ok, %Finch.Response{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, %Finch.Response{status: status, body: body}} ->
        {:error, "s3 get #{key} -> #{status}: #{body}"}

      {:error, reason} ->
        {:error, "s3 unreachable: #{inspect(reason)}"}
    end
  end

  @doc """
  Server-side copy (x-amz-copy-source) — moves bytes without streaming
  them through the app. Used to quarantine poison files.
  """
  def copy_object(src, dst) when is_binary(src) and is_binary(dst) do
    cfg = Application.get_env(:phoenix_lake, :s3, [])
    bucket = Keyword.get(cfg, :bucket, "phoenix-lake")
    headers = [{"x-amz-copy-source", "/" <> bucket <> "/" <> src}]

    case signed(:put, object_url(dst), headers, "")
         |> Finch.request(FinchClient, receive_timeout: @receive_timeout) do
      {:ok, %Finch.Response{status: status, body: body}} when status in 200..299 ->
        if String.contains?(body, "<Error>") do
          {:error, "s3 copy #{src} -> #{dst}: #{body}"}
        else
          :ok
        end

      {:ok, %Finch.Response{status: status, body: body}} ->
        {:error, "s3 copy #{src} -> #{dst} -> #{status}: #{body}"}

      {:error, reason} ->
        {:error, "s3 unreachable: #{inspect(reason)}"}
    end
  end

  def delete_object(key) when is_binary(key) do
    case signed(:delete, object_url(key), [], "")
         |> Finch.request(FinchClient, receive_timeout: @receive_timeout) do
      {:ok, %Finch.Response{status: status}} when status in 200..299 ->
        :ok

      {:ok, %Finch.Response{status: status, body: body}} ->
        {:error, "s3 delete #{key} -> #{status}: #{body}"}

      {:error, reason} ->
        {:error, "s3 unreachable: #{inspect(reason)}"}
    end
  end

  # -------------------------------------------------------- multipart (private)

  defp multipart_upload(key, path, content_type) do
    case initiate_multipart(key, content_type) do
      {:ok, upload_id} ->
        with {:ok, parts} <- upload_parts(key, upload_id, path),
             :ok <- complete_multipart(key, upload_id, parts) do
          :ok
        else
          {:error, _} = err ->
            # don't leave orphaned parts accruing storage
            abort_multipart(key, upload_id)
            err
        end

      {:error, _} = err ->
        err
    end
  end

  defp initiate_multipart(key, content_type) do
    url = object_url(key) <> "?uploads"

    case signed(:post, url, [{"content-type", content_type}], "")
         |> Finch.request(FinchClient, receive_timeout: @receive_timeout) do
      {:ok, %Finch.Response{status: status, body: body}} when status in 200..299 ->
        case Regex.run(~r/<UploadId>([^<]+)<\/UploadId>/, body) do
          [_, upload_id] -> {:ok, upload_id}
          _ -> {:error, "s3 initiate #{key}: no UploadId in response"}
        end

      {:ok, %Finch.Response{status: status, body: body}} ->
        {:error, "s3 initiate #{key} -> #{status}: #{body}"}

      {:error, reason} ->
        {:error, "s3 unreachable: #{inspect(reason)}"}
    end
  end

  defp upload_parts(key, upload_id, path) do
    path
    |> File.stream!([:read], @multipart_chunk)
    |> Stream.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {chunk, part_number}, {:ok, acc} ->
      case upload_part(key, upload_id, part_number, chunk) do
        {:ok, etag} -> {:cont, {:ok, [{part_number, etag} | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, parts} -> {:ok, Enum.reverse(parts)}
      other -> other
    end
  end

  defp upload_part(key, upload_id, part_number, body) do
    url =
      object_url(key) <> "?partNumber=#{part_number}&uploadId=#{URI.encode_www_form(upload_id)}"

    case signed(:put, url, [], body)
         |> Finch.request(FinchClient, receive_timeout: @receive_timeout) do
      {:ok, %Finch.Response{status: status, headers: headers}} when status in 200..299 ->
        case etag_header(headers) do
          {:ok, etag} -> {:ok, etag}
          :error -> {:error, "s3 part #{key}##{part_number}: no ETag header"}
        end

      {:ok, %Finch.Response{status: status, body: body}} ->
        {:error, "s3 part #{key}##{part_number} -> #{status}: #{body}"}

      {:error, reason} ->
        {:error, "s3 unreachable: #{inspect(reason)}"}
    end
  end

  defp etag_header(headers) do
    Enum.find_value(headers, :error, fn
      {name, etag} ->
        if String.downcase(name) == "etag", do: {:ok, etag}, else: nil

      # Finch may hand back tuples in either arity shape
      {name, _, etag} ->
        if String.downcase(name) == "etag", do: {:ok, etag}, else: nil
    end)
  end

  defp complete_multipart(key, upload_id, parts) do
    url = object_url(key) <> "?uploadId=#{URI.encode_www_form(upload_id)}"

    parts_xml =
      Enum.map_join(parts, "", fn {n, etag} ->
        "<Part><PartNumber>#{n}</PartNumber><ETag>#{etag}</ETag></Part>"
      end)

    xml = "<CompleteMultipartUpload>#{parts_xml}</CompleteMultipartUpload>"

    case signed(:post, url, [{"content-type", "application/xml"}], xml)
         |> Finch.request(FinchClient, receive_timeout: @receive_timeout) do
      {:ok, %Finch.Response{status: status, body: body}} when status in 200..299 ->
        # S3 quirk: a 200 can still carry an inline error document
        if String.contains?(body, "<Error>") do
          {:error, "s3 complete #{key}: #{body}"}
        else
          :ok
        end

      {:ok, %Finch.Response{status: status, body: body}} ->
        {:error, "s3 complete #{key} -> #{status}: #{body}"}

      {:error, reason} ->
        {:error, "s3 unreachable: #{inspect(reason)}"}
    end
  end

  defp abort_multipart(key, upload_id) do
    url = object_url(key) <> "?uploadId=#{URI.encode_www_form(upload_id)}"

    case signed(:delete, url, [], "") |> Finch.request(FinchClient, receive_timeout: @receive_timeout) do
      {:ok, %Finch.Response{status: status}} when status in 200..299 -> :ok
      _ -> :ok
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
