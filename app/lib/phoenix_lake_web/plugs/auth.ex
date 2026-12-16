defmodule PhoenixLakeWeb.Plugs.Auth do
  @moduledoc """
  Authentication for the /v1 API (AUTH_MODULE Flow 2). Bearer tokens only
  in M2; the session-cookie branch (IdP login) arrives with M3 — the
  doc's three-branch cond keeps its shape then.
  """

  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    case extract_bearer_token(conn) do
      nil ->
        unauthorized(conn, "Missing credentials")

      token ->
        case PhoenixLake.Accounts.authenticate(token) do
          {:ok, user, token} ->
            conn
            |> assign(:current_user, user)
            |> assign(:current_token, token)
            |> assign(:auth_method, :token)

          :error ->
            unauthorized(conn, "Invalid or expired credentials")
        end
    end
  end

  defp extract_bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> key] -> String.trim(key)
      _other -> nil
    end
  end

  defp unauthorized(conn, message) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(401, Jason.encode!(%{error: %{code: "unauthorized", message: message}}))
    |> halt()
  end
end
