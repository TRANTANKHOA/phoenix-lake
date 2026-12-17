defmodule PhoenixLakeWeb.Plugs.MCPEntry do
  @moduledoc """
  Entry plug for POST /v1/mcp: a method guard chained in front of the
  hermes Streamable HTTP plug.

  hermes 0.14.1 routes JSON-RPC responses through a standalone SSE GET
  stream when one is open, answering the POST with `202 Accepted`. The
  official MCP SDKs reject 202 for requests (correctly — the response to
  a request must ride the POST). Returning 405 for GET — explicitly
  allowed by the Streamable HTTP spec — keeps every client on plain
  inline-JSON POSTs, which is the mode the pytest suite verifies.
  """

  use Plug.Builder

  plug :reject_get
  plug Hermes.Server.Transport.StreamableHTTP.Plug, server: PhoenixLake.MCP.Server

  defp reject_get(%Plug.Conn{method: "GET"} = conn, _opts) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(405, Jason.encode!(%{error: "GET /v1/mcp not supported in v1; POST only"}))
    |> halt()
  end

  defp reject_get(conn, _opts), do: conn
end
