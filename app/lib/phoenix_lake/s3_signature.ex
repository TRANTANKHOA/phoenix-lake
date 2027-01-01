defmodule PhoenixLake.S3.Signature do
  @moduledoc """
  AWS SigV4 request signing for the S3 client (Batch D) — dependency-free,
  matching the client's hand-rolled style. Signs method + path + query +
  host/`x-amz-*` headers over the sha256 of the payload; region fixed to
  us-east-1 (SeaweedFS is region-agnostic).

  Applied only when `:s3` config carries `:access_key_id` — without
  credentials the client stays anonymous (the unsigned fallback for
  stacks that haven't been locked down yet).
  """

  @region "us-east-1"
  @service "s3"

  def sign(method, url, headers, body) do
    # callers pass Finch atoms (:put/:get/:post/:delete) — canonical
    # requests need the uppercase verb as a string, never ":put"
    method = method |> to_string() |> String.upcase()

    now = DateTime.utc_now() |> DateTime.truncate(:second)
    amz_date = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    date_stamp = Calendar.strftime(now, "%Y%m%d")
    payload_hash = :crypto.hash(:sha256, body || "") |> Base.encode16(case: :lower)

    %{host: host, path: path, query: query} = parse_url(url)

    headers =
      headers
      |> put_header("host", host)
      |> put_header("x-amz-date", amz_date)
      |> put_header("x-amz-content-sha256", payload_hash)

    signed_names =
      headers
      |> Enum.map(fn {k, _} -> String.downcase(k) end)
      |> Enum.sort()

    canonical_headers =
      headers
      |> Enum.map(fn {k, v} -> {String.downcase(k), String.trim(v)} end)
      |> Enum.sort_by(fn {k, _} -> k end)
      |> Enum.map_join("\n", fn {k, v} -> "#{k}:#{v}" end)
      |> Kernel.<>("\n")

    signed_headers = Enum.join(signed_names, ";")
    canonical_query = canonical_query(query)
    canonical_uri = encode_path(path)

    canonical_request =
      Enum.join(
        [method, canonical_uri, canonical_query, canonical_headers, signed_headers, payload_hash],
        "\n"
      )

    scope = "#{date_stamp}/#{@region}/#{@service}/aws4_request"

    string_to_sign =
      Enum.join(
        [
          "AWS4-HMAC-SHA256",
          amz_date,
          scope,
          :crypto.hash(:sha256, canonical_request) |> Base.encode16(case: :lower)
        ],
        "\n"
      )

    signature =
      :crypto.mac(:hmac, :sha256, signing_key(date_stamp), string_to_sign)
      |> Base.encode16(case: :lower)

    auth =
      "AWS4-HMAC-SHA256 Credential=#{access_key()}/#{scope}, " <>
        "SignedHeaders=#{signed_headers}, Signature=#{signature}"

    put_header(headers, "authorization", auth)
  end

  def configured? do
    cfg = Application.get_env(:phoenix_lake, :s3, [])
    is_binary(Keyword.get(cfg, :access_key_id)) and Keyword.get(cfg, :access_key_id) != ""
  end

  defp signing_key(date_stamp) do
    k_date = :crypto.mac(:hmac, :sha256, "AWS4" <> secret_key(), date_stamp)
    k_region = :crypto.mac(:hmac, :sha256, k_date, @region)
    k_service = :crypto.mac(:hmac, :sha256, k_region, @service)
    :crypto.mac(:hmac, :sha256, k_service, "aws4_request")
  end

  defp access_key, do: Application.get_env(:phoenix_lake, :s3, []) |> Keyword.fetch!(:access_key_id)
  defp secret_key, do: Application.get_env(:phoenix_lake, :s3, []) |> Keyword.fetch!(:secret_access_key)

  defp parse_url(url) do
    # URI.host EXCLUDES the port; the Host header (and weed's canonical
    # computation) includes it — host:8334 vs host mismatches signatures
    uri = URI.parse(url)

    host =
      case uri.port do
        nil -> uri.host || ""
        port -> "#{uri.host}:#{port}"
      end

    %{host: host, path: uri.path || "/", query: uri.query || ""}
  end

  # SigV4 canonical query: keys/values re-encoded with the unreserved set
  # ([A-Za-z0-9-._~], space = %20), sorted by key then value. "uploads"
  # (no value) encodes as "uploads=".
  defp canonical_query(query) do
    query
    |> String.split("&", trim: true)
    |> Enum.map(fn pair ->
      case String.split(pair, "=", parts: 2) do
        [k, v] -> {aws_encode(k), aws_encode(v)}
        [k] -> {aws_encode(k), ""}
      end
    end)
    |> Enum.sort()
    |> Enum.map_join("&", fn {k, v} -> "#{k}=#{v}" end)
  end

  defp encode_path(path) do
    # preserve the "/" separators; encode each segment per SigV4
    path
    |> String.split("/", trim: false)
    |> Enum.map_join("/", &aws_encode/1)
    |> Kernel.<>("")
    |> String.replace_suffix("", "")
  end

  defp aws_encode(value) do
    value
    |> URI.encode(&unreserved?/1)
  end

  defp unreserved?(char) when char in ~c"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~",
    do: true

  defp unreserved?(_), do: false

  defp put_header(headers, name, value) do
    case Enum.find_index(headers, fn {k, _} -> String.downcase(k) == name end) do
      nil -> headers ++ [{name, value}]
      idx -> List.replace_at(headers, idx, {Enum.at(headers, idx) |> elem(0), value})
    end
  end
end
