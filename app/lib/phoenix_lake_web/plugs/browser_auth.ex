defmodule PhoenixLakeWeb.Plugs.BrowserAuth do
  @moduledoc """
  Session authentication for the M4 UI. Complements Plugs.Auth (which is
  Bearer-only for /v1): the session stores {user_id, token_id}, and BOTH
  are re-verified on every request — deleting the token row kills the
  session (revocation is deletion, same as the API).
  """

  import Plug.Conn
  alias PhoenixLake.Accounts.Token
  alias PhoenixLake.Repo

  def init(opts), do: opts

  def call(conn, _opts) do
    with user_id when not is_nil(user_id) <- get_session(conn, :user_id),
         token_id when not is_nil(token_id) <- get_session(conn, :token_id),
         %Token{} = token <- Repo.get(Token, token_id),
         true <- token.user_id == user_id,
         user <- PhoenixLake.Accounts.get_user(user_id),
         true <- not is_nil(user) and user.active do
      conn
      |> assign(:current_user, user)
      |> assign(:current_token, token)
    else
      _ ->
        # dead session (revoked/expired) → drop it and bounce to login
        conn
        |> clear_session()
        |> Phoenix.Controller.redirect(to: "/login")
        |> halt()
    end
  end
end
