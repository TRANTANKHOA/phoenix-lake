defmodule PhoenixLakeWeb.LiveUserAuth do
  @moduledoc """
  LiveView mount hook: resolve the browser session into assigns, mirroring
  Plugs.BrowserAuth. Token row re-checked every mount — revocation (row
  deletion) kills live sessions on next connect/refresh.
  """

  import Phoenix.Component
  alias PhoenixLake.Accounts.Token
  alias PhoenixLake.Repo

  def on_mount(:cont, _params, session, socket) do
    with user_id when not is_nil(user_id) <- session["user_id"],
         token_id when not is_nil(token_id) <- session["token_id"],
         %Token{user_id: ^user_id} = token <- Repo.get(Token, token_id),
         user <- PhoenixLake.Accounts.get_user(user_id),
         true <- not is_nil(user) and user.active do
      {:cont,
       socket
       |> assign(:current_user, user)
       |> assign(:current_token, token)}
    else
      _ ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/login")}
    end
  end
end
