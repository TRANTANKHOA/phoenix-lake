defmodule PhoenixLake.Health do
  @moduledoc """
  Per-plane connectivity probes shared by /v1/health and the M4 dashboard.
  """

  alias PhoenixLake.Repo

  @probe_timeout_ms 500

  def services do
    %{
      postgres: check_postgres(),
      duckdb: check_tcp(duckdb_host(), duckdb_port()),
      s3: check_tcp(s3_host(), s3_port())
    }
  end

  defp check_postgres do
    case Repo.query("SELECT 1") do
      {:ok, _result} -> "connected"
      {:error, _} -> "unreachable"
    end
  end

  defp duckdb_host, do: Keyword.get(duckdb_config(), :host, "localhost")
  defp duckdb_port, do: Keyword.get(duckdb_config(), :port, 6321)
  defp duckdb_config, do: Application.get_env(:phoenix_lake, :duckdb_service, [])

  defp s3_host, do: s3_config() |> Keyword.get(:endpoint, "http://localhost:8333") |> URI.parse() |> Map.get(:host)

  defp s3_port do
    case s3_config() |> Keyword.get(:endpoint, "http://localhost:8333") |> URI.parse() do
      %{port: port} when is_integer(port) -> port
      _ -> 8333
    end
  end

  defp s3_config, do: Application.get_env(:phoenix_lake, :s3, [])

  defp check_tcp(host, port) when is_binary(host) and is_integer(port) do
    case :gen_tcp.connect(String.to_charlist(host), port, [], @probe_timeout_ms) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        "connected"

      {:error, _reason} ->
        "unreachable"
    end
  end
end
