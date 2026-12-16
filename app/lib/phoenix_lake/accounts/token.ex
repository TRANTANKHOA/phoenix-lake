defmodule PhoenixLake.Accounts.Token do
  @moduledoc """
  API token (pk_live_<48 random chars>). Only the bcrypt hash is stored;
  key_prefix (first 8 chars of the random part) identifies the row for
  lookup, then verify_pass confirms — see AUTH_MODULE D1.
  """

  use Ecto.Schema

  @key_prefix_length 8
  @random_length 48

  schema "tokens" do
    field :key_hash, :string
    field :key_prefix, :string
    field :name, :string
    field :scopes, {:array, :string}, default: ["read", "write"]
    field :expires_at, :utc_datetime
    field :last_used_at, :utc_datetime

    belongs_to :user, PhoenixLake.Accounts.User

    timestamps()
  end

  def changeset(token, attrs) do
    token
    |> Ecto.Changeset.cast(attrs, [:user_id, :key_hash, :key_prefix, :name, :scopes, :expires_at])
    |> Ecto.Changeset.validate_required([:user_id, :key_hash, :key_prefix])
    |> Ecto.Changeset.unique_constraint(:key_prefix)
  end

  @doc "Generate a fresh key: `pk_live_<48 random chars>`. Hash and store it via the changeset."
  def generate_key do
    random =
      :crypto.strong_rand_bytes(@random_length)
      |> Base.url_encode64(padding: false)
      |> binary_part(0, @random_length)

    "pk_live_" <> random
  end

  @doc "Lookup prefix: first #{@key_prefix_length} chars of the random part."
  def prefix_for("pk_live_" <> random) when byte_size(random) >= @key_prefix_length do
    binary_part(random, 0, @key_prefix_length)
  end

  def prefix_for(_), do: nil
end
