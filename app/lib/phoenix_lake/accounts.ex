defmodule PhoenixLake.Accounts do
  @moduledoc """
  Accounts: token authentication (prefix lookup + bcrypt verify, AUTH_MODULE
  D1/D2) and grant authorization with wildcard semantics.
  """

  import Ecto.Query
  alias PhoenixLake.Accounts.{Grant, Token, User}
  alias PhoenixLake.Repo

  # ------------------------------------------------------------ token issuing

  @doc """
  Create a token for a user. Returns `{key, token}` — the plaintext key is
  shown exactly once; only its hash is persisted.
  """
  def create_token(%User{} = user, name, opts \\ []) do
    key = Token.generate_key()
    ttl_days = Keyword.get(opts, :ttl_days, 90)

    attrs = %{
      user_id: user.id,
      name: name,
      key_hash: Bcrypt.hash_pwd_salt(key),
      key_prefix: Token.prefix_for(key),
      expires_at:
        case ttl_days do
          nil -> nil
          days -> DateTime.add(DateTime.utc_now(), days, :day) |> DateTime.truncate(:second)
        end
    }

    with {:ok, token} <- %Token{} |> Token.changeset(attrs) |> Repo.insert() do
      {:ok, key, token}
    end
  end

  @doc "Drop a token row — revocation is deletion (AUTH_MODULE security table)."
  def revoke_token(%Token{} = token), do: Repo.delete(token)

  # -------------------------------------------------------------- validating

  @doc """
  Authenticate a `pk_live_…` key: prefix lookup, constant-time bcrypt
  verify, expiry (D2), user-active check. Touches last_used_at (D5) without
  blocking the caller on failure.
  """
  def authenticate(key) when is_binary(key) do
    case Token.prefix_for(key) do
      nil ->
        :error

      prefix ->
        case Repo.get_by(Token, key_prefix: prefix) do
          nil ->
            :error

          token ->
            if Bcrypt.verify_pass(key, token.key_hash) and not expired?(token) do
              user = Repo.preload(token, :user).user

              if user.active do
                touch_last_used(token)
                {:ok, user, token}
              else
                :error
              end
            else
              :error
            end
        end
    end
  end

  def authenticate(_), do: :error

  defp expired?(%Token{expires_at: nil}), do: false

  defp expired?(%Token{expires_at: expires_at}) do
    DateTime.compare(expires_at, DateTime.utc_now()) == :lt
  end

  defp touch_last_used(%Token{} = token) do
    Task.start(fn ->
      token
      |> Token.changeset(%{last_used_at: DateTime.utc_now() |> DateTime.truncate(:second)})
      |> Repo.update()
    end)
  end

  # --------------------------------------------------------------- authorizing

  @doc """
  Wildcard grant check: admin role bypasses; otherwise a matching grant row
  must exist where the grant's database/table equal the request's (or are
  `*`) and the permission satisfies the request.
  """
  def granted?(%User{role: :admin}, _permission, _database, _table), do: true

  def granted?(%User{id: user_id}, permission, database, table) do
    granted?(user_id, permission, database, table) or
      granted?(user_id, :admin, database, table)
  end

  def granted?(user_id, permission, database, table)
      when is_integer(user_id) and is_atom(permission) do
    needs = [:admin | permission_escalation(permission)]

    query =
      from g in Grant,
        where:
          g.user_id == ^user_id and
            (g.database in [^database, "*"]) and
            (g.table in [^table, "*"]) and
            g.permission in ^needs

    Repo.exists?(query)
  end

  @doc """
  Databases a user can read — `:all` for admins or wildcard grants, else
  the granted names. Backs the SPEC-062 scoping of the unified job listing.
  """
  def readable_databases(%User{role: :admin}), do: :all

  def readable_databases(%User{id: id}) do
    rows =
      Repo.all(
        from g in Grant,
          where: g.user_id == ^id and g.permission in [:read, :write, :admin],
          select: g.database
      )

    databases = Enum.uniq(rows)
    if "*" in databases, do: :all, else: databases
  end

  # write implies read; admin implies everything
  defp permission_escalation(:read), do: [:read, :write]
  defp permission_escalation(:write), do: [:write]
  defp permission_escalation(:admin), do: []

  # ------------------------------------------------------------------- users

  def get_user(id), do: Repo.get(User, id)
end
