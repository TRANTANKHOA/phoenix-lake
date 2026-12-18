defmodule PhoenixLakeWeb.SessionController do
  @moduledoc """
  Login/logout (M4). Token-based: paste an API token (pk_live_…). The
  IdP/OAuth browser flow is deliberate future work — it needs real
  provider credentials (M4 scope cut, architecture/M4_UI.md).
  """

  use PhoenixLakeWeb, :html_controller

  # login renders bare (root layout only) — the app layout's navbar
  # expects an authenticated @current_user
  plug :put_layout, false

  alias PhoenixLake.Accounts

  def login(conn, _params) do
    if conn.assigns[:current_user] do
      redirect(conn, to: "/")
    else
      render(conn, :login, error: nil, token: "")
    end
  end

  def create(conn, %{"token" => token}) when is_binary(token) and token != "" do
    case Accounts.authenticate(String.trim(token)) do
      {:ok, user, token_row} ->
        conn
        |> put_session(:user_id, user.id)
        |> put_session(:token_id, token_row.id)
        |> redirect(to: "/")

      :error ->
        render(conn, :login,
          error: "Invalid or expired token",
          token: ""
        )
    end
  end

  def create(conn, _params), do: render(conn, :login, error: "Token required", token: "")

  # GET logout (v1 scope cut: no ujs for method spoofing; logout-CSRF is
  # an accepted dev-grade tradeoff — token revocation is the real control)
  def delete(conn, _params) do
    conn
    |> clear_session()
    |> redirect(to: "/login")
  end
end
