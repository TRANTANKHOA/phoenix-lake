defmodule PhoenixLake.Schemas.Database do
  @moduledoc """
  App-metadata row for a database (a DuckLake catalog: landing, refining,
  reporting — or a user-created one). Metadata only; data lives on S3 via
  the DuckLake catalog.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "databases" do
    field :name, :string
    field :description, :string
    field :snapshot_count, :integer, default: 0

    timestamps(type: :utc_datetime, inserted_at: :created_at)
  end

  def changeset(database, attrs) do
    database
    |> cast(attrs, [:name, :description])
    |> validate_required([:name])
    |> unique_constraint(:name)
  end
end
