defmodule PhoenixLake.Schemas.Table do
  @moduledoc """
  App-metadata row for a table. `columns` embeds the schema as a list of
  %{name, type, nullable} maps (jsonb[]), matching the openapi Table object.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "tables" do
    field :name, :string
    field :description, :string
    field :row_count, :integer, default: 0
    field :size_bytes, :integer, default: 0
    field :snapshot_id, :integer
    field :partition_columns, {:array, :string}, default: []
    field :columns, {:array, :map}, default: []

    belongs_to :database, PhoenixLake.Schemas.Database

    timestamps(type: :utc_datetime, inserted_at: :created_at)
  end

  def changeset(table, attrs) do
    table
    |> cast(attrs, [:name, :description, :partition_columns, :columns, :row_count, :size_bytes, :snapshot_id])
    |> validate_required([:name])
    |> validate_length(:columns, min: 1)
    |> unique_constraint([:database_id, :name])
  end
end
