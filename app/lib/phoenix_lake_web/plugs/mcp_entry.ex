defmodule PhoenixLakeWeb.Plugs.MCPEntry do
  @moduledoc """
  Entry plug for POST /v1/mcp: method guards chained in front of the
  hermes Streamable HTTP plug.

  hermes 0.14.1 routes JSON-RPC responses through a standalone SSE GET
  stream when one is open, answering the POST with `202 Accepted`. The
  official MCP SDKs reject 202 for requests (correctly — the response to
  a request must ride the POST). Returning 405 for GET — explicitly
  allowed by the Streamable HTTP spec — keeps every client on plain
  inline-JSON POSTs, which is the mode the pytest suite verifies.

  A second guard answers requests for methods hermes does not implement
  (e.g. the 2026-07-28 `server/discover` negotiation probe ZCode sends
  before `initialize`) inline with -32601 — the spec-mandated reply for
  unknown methods. Without it hermes accepts such POSTs with 202 and
  never answers, so probe-first clients time out and mark the server
  failed. Drop this guard when hermes grows native coverage.
  """

  use Plug.Builder

  @known_methods MapSet.new([
                   "initialize",
                   "ping",
                   "tools/list",
                   "tools/call",
                   "completion/complete",
                   "prompts/list",
                   "prompts/get",
                   "resources/list",
                   "resources/templates/list",
                   "resources/read",
                   "resources/subscribe",
                   "resources/unsubscribe",
                   "logging/setLevel"
                 ])

  plug :reject_get
  plug :answer_unknown_methods
  plug Hermes.Server.Transport.StreamableHTTP.Plug, server: PhoenixLake.MCP.Server

  defp reject_get(%Plug.Conn{method: "GET"} = conn, _opts) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(405, Jason.encode!(%{error: "GET /v1/mcp not supported in v1; POST only"}))
    |> halt()
  end

  defp reject_get(conn, _opts), do: conn

  # Only requests (message carries an id) are intercepted — notifications
  # and anything not shaped like a single JSON-RPC message pass through,
  # as do batch arrays, which stay hermes' problem.
  defp answer_unknown_methods(%Plug.Conn{method: "POST"} = conn, _opts) do
    case conn.params do
      %{"jsonrpc" => _, "method" => method, "id" => id} when is_binary(method) ->
        if MapSet.member?(@known_methods, method) do
          conn
        else
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(
            200,
            Jason.encode!(%{
              jsonrpc: "2.0",
              id: id,
              error: %{code: -32_601, message: "Method not found"}
            })
          )
          |> halt()
        end

      _ ->
        conn
    end
  end
end
