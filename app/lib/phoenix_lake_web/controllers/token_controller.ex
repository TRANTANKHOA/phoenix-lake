defmodule PhoenixLakeWeb.TokenController do
  @moduledoc """
  /v1/token — admin-only token lifecycle (Batch B). POST returns the
  plaintext key EXACTLY ONCE (only its bcrypt hash is stored); the
  listing exposes prefixes only; DELETE is revocation (the app checks
  it per request).
  """

  use PhoenixLakeWeb, :controller

  alias PhoenixLake.Accounts

  action_fallback PhoenixLakeWeb.FallbackController
  plug PhoenixLakeWeb.Plugs.Authorize, [admin_only: true]

  def index(conn, _params) do
    json(conn, %{tokens: Enum.map(Accounts.list_tokens(), &data/1)})
  end

  def create(conn, %{"user_id" => user_id} = params) when is_integer(user_id) do
    user = Accounts.get_user(user_id)

    mint(conn, user, params)
  end

  # convenience for bootstrap flows: mint by email instead of numeric id
  def create(conn, %{"email" => email} = params) when is_binary(email) do
    mint(conn, Accounts.get_user_by_email(email), params)
  end

  def create(_conn, _params), do: {:error, :bad_request}

  def revoke(conn, %{"id" => id}) do
    with {id, _} <- Integer.parse(id),
         {:ok, token} <- Accounts.get_token(id),
         {:ok, _} <- Accounts.revoke_token(token) do
      json(conn, %{status: "revoked"})
    else
      :error -> {:error, :bad_request}
      {:error, :not_found} -> {:error, :not_found}
    end
  end

  defp mint(_conn, nil, _params), do: {:error, :not_found}

  defp mint(conn, user, params) do
    ttl_days =
      case params["ttl_days"] do
        nil -> nil
        n when is_integer(n) -> n
        n when is_binary(n) ->
          case Integer.parse(n) do
            {days, ""} -> days
            _ -> :invalid
          end
        _ -> :invalid
      end

    with :ok <- validate_ttl(ttl_days),
         {:ok, key, token} <- Accounts.create_token(user, params["name"] || "api", ttl_days: ttl_days) do
      conn
      |> put_status(:created)
      |> json(%{
        # plaintext shown exactly once — store it now or lose it
        token: key,
        id: token.id,
        name: token.name,
        expires_at: token.expires_at,
        user_email: user.email
      })
    end
  end

  defp validate_ttl(nil), do: :ok

  defp validate_ttl(days) when is_integer(days), do: :ok

  defp validate_ttl(:invalid), do: {:error, :bad_request}

  defp data(token) do
    %{
      id: token.id,
      name: token.name,
      key_prefix: token.key_prefix,
      scopes: token.scopes,
      expires_at: token.expires_at,
      last_used_at: token.last_used_at,
      user_email: token.user_email,
      created_at: token.inserted_at
    }
  end
end
