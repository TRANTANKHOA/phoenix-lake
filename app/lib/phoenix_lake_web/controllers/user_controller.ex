defmodule PhoenixLakeWeb.UserController do
  @moduledoc """
  /v1/user — admin-only identity management (Batch B): mint
  least-privilege integration identities instead of sharing the seeded
  admin master token. Admin ROLE creation is rejected here by design.
  """

  use PhoenixLakeWeb, :controller

  alias PhoenixLake.Accounts

  action_fallback PhoenixLakeWeb.FallbackController
  plug PhoenixLakeWeb.Plugs.Authorize, [admin_only: true]

  def index(conn, _params) do
    users =
      Accounts.list_identities()
      |> Enum.map(&data/1)

    json(conn, %{users: users})
  end

  def create(conn, params) do
    case Accounts.create_identity(params) do
      {:ok, user} ->
        conn
        |> put_status(:created)
        |> json(%{user: data(user)})

      {:error, {:bad_role, message}} ->
        conn
        |> put_status(:bad_request)
        |> json(%{errors: %{detail: message}})

      {:error, {:email_taken, _changeset}} ->
        conn
        |> put_status(:conflict)
        |> json(%{errors: %{detail: "email already exists"}})

      {:error, :bad_request} ->
        {:error, :bad_request}
    end
  end

  defp data(user) do
    %{
      id: user.id,
      email: user.email,
      name: user.name,
      role: user.role,
      active: user.active,
      grants:
        Enum.map(user.grants, fn g ->
          %{database: g.database, table: g.table, permission: g.permission}
        end),
      created_at: user.inserted_at
    }
  end
end
