defmodule PhoenixLake.Accounts.Grant do
  @moduledoc """
  Row-level access: database ("landing" | … | "*"), table (name | "*"),
  permission (:read | :write | :admin). Wildcard matches any value on that
  dimension.
  """

  use Ecto.Schema

  schema "grants" do
    field :database, :string
    field :table, :string, default: "*"
    field :permission, Ecto.Enum, values: [:read, :write, :admin]

    belongs_to :user, PhoenixLake.Accounts.User

    timestamps()
  end

  def changeset(grant, attrs) do
    grant
    |> Ecto.Changeset.cast(attrs, [:user_id, :database, :table, :permission])
    |> Ecto.Changeset.validate_required([:user_id, :database, :permission])
    |> Ecto.Changeset.unique_constraint([:user_id, :database, :table, :permission])
  end
end
