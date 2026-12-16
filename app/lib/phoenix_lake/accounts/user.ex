defmodule PhoenixLake.Accounts.User do
  @moduledoc "Human (IdP, M3) or service (admin-created) identity. No passwords, ever."

  use Ecto.Schema

  @roles [:admin, :editor, :viewer]

  schema "users" do
    field :email, :string
    field :name, :string
    field :role, Ecto.Enum, values: @roles, default: :viewer
    field :provider, :string
    field :provider_uid, :string
    field :active, :boolean, default: true

    has_many :tokens, PhoenixLake.Accounts.Token
    has_many :grants, PhoenixLake.Accounts.Grant

    timestamps()
  end

  def changeset(user, attrs) do
    user
    |> Ecto.Changeset.cast(attrs, [:email, :name, :role, :provider, :provider_uid, :active])
    |> Ecto.Changeset.validate_required([:email, :role])
    |> Ecto.Changeset.unique_constraint(:email)
    |> Ecto.Changeset.unique_constraint([:provider, :provider_uid])
  end
end
