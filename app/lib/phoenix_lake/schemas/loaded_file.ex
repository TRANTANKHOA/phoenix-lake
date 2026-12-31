defmodule PhoenixLake.Schemas.LoadedFile do
  @moduledoc """
  Content-addressed idempotency ledger for ingests: one row per
  (database, table, sha256) actually loaded. See the migration for the
  claim/release lifecycle.
  """

  use Ecto.Schema

  schema "loaded_files" do
    field :database, :string, default: "landing"
    field :table_name, :string
    field :content_sha256, :string
    field :byte_size, :integer, default: 0
    field :job_id, :string

    timestamps()
  end

  def changeset(loaded_file, attrs) do
    loaded_file
    |> Ecto.Changeset.cast(attrs, [:database, :table_name, :content_sha256, :byte_size, :job_id])
    |> Ecto.Changeset.validate_required([:database, :table_name, :content_sha256, :job_id])
    |> Ecto.Changeset.unique_constraint([:database, :table_name, :content_sha256],
      name: :loaded_files_database_table_name_content_sha256_index
    )
  end
end
