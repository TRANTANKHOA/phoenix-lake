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

  # ------------------------------------------------------- identity management
  # The admin API surface (Batch B): mint least-privilege integration
  # identities instead of sharing the seeded admin master token. Admin
  # ROLE creation deliberately stays outside the API — an API that can
  # mint admins would defeat its own least-privilege point.

  @identity_roles ~w(editor viewer)

  @doc """
  Create a non-admin identity with its grants atomically. `grants` is a
  list of %{"database" => d, "permission" => "read|write"} (table defaults
  to `*`). Admin roles are rejected — seeds only.
  """
  def create_identity(attrs) when is_map(attrs) do
    role = attrs["role"]
    grants = attrs["grants"] || []

    cond do
      role not in @identity_roles ->
        {:error, {:bad_role, "role must be editor or viewer — admin identities are seed-only"}}

      blank?(attrs["email"]) or blank?(attrs["name"]) ->
        {:error, :bad_request}

      not valid_grants?(grants) ->
        {:error, :bad_request}

      true ->
        Repo.transaction(fn ->
          case %User{}
               |> User.changeset(%{
                 "email" => attrs["email"],
                 "name" => attrs["name"],
                 "role" => role,
                 "active" => true
               })
               |> Repo.insert() do
            {:ok, user} ->
              for g <- grants do
                %Grant{}
                |> Grant.changeset(%{
                  "user_id" => user.id,
                  "database" => g["database"],
                  "table" => g["table"] || "*",
                  "permission" => g["permission"]
                })
                |> Repo.insert!()
              end

              Repo.preload(user, grants: [])

            {:error, changeset} ->
              # Repo.insert! would raise out of the transaction; rollback
              # carries the changeset back as {:error, reason}
              Repo.rollback({:email_taken, changeset})
          end
        end)
        |> case do
          {:ok, user} -> {:ok, user}
          {:error, {:email_taken, _changeset}} = taken -> taken
          {:error, reason} -> {:error, reason}
        end
    end
  end

  def create_identity(_), do: {:error, :bad_request}

  def get_user_by_email(email) when is_binary(email) do
    case Repo.get_by(User, email: email) do
      nil -> nil
      user -> Repo.preload(user, grants: [])
    end
  end

  @doc "Identities with their grants, for the admin listing. No token material."
  def list_identities do
    Repo.all(from(u in User, order_by: u.id, preload: [grants: []]))
  end

  @doc "Token metadata for the admin listing — prefix only, never key or hash."
  def list_tokens do
    Repo.all(
      from t in Token,
        join: u in assoc(t, :user),
        order_by: [desc: t.inserted_at],
        select: %{
          id: t.id,
          name: t.name,
          key_prefix: t.key_prefix,
          scopes: t.scopes,
          expires_at: t.expires_at,
          last_used_at: t.last_used_at,
          inserted_at: t.inserted_at,
          user_email: u.email
        }
    )
  end

  def get_token(id) when is_integer(id) do
    case Repo.get(Token, id) do
      nil -> {:error, :not_found}
      token -> {:ok, token}
    end
  end

  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_), do: true

  defp valid_grants?(grants) when is_list(grants) do
    Enum.all?(grants, fn
      %{"database" => db, "permission" => perm}
      when is_binary(db) and perm in ~w(read write) ->
        db != ""

      _ ->
        false
    end)
  end

  defp valid_grants?(_), do: false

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
