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

  def login(conn, params) do
    if conn.assigns[:current_user] do
      redirect(conn, to: "/query")
    else
      # UI_DESIGN.md page 6: signed-out ack is an info notice, distinct
      # from the alert-styled invalid-token error
      notice = if params["logged_out"], do: "Signed out.", else: nil
      render(conn, :login, error: nil, notice: notice, token: "")
    end
  end

  def create(conn, %{"token" => token}) when is_binary(token) and token != "" do
    case Accounts.authenticate(String.trim(token)) do
      {:ok, user, token_row} ->
        conn
        |> put_session(:user_id, user.id)
        |> put_session(:token_id, token_row.id)
        # UX review founder pass: land on the workbench, not the
        # near-empty dashboard a first-time user would otherwise see
        |> redirect(to: "/query")

      :error ->
        render(conn, :login,
          error: "Invalid or expired token",
          notice: nil,
          token: ""
        )
    end
  end

  def create(conn, _params),
    do: render(conn, :login, error: "Token required", notice: nil, token: "")

  # GET logout (v1 scope cut: no ujs for method spoofing; logout-CSRF is
  # an accepted dev-grade tradeoff — token revocation is the real control)
  def delete(conn, _params) do
    conn
    |> clear_session()
    |> redirect(to: "/login?logged_out=1")
  end
end
