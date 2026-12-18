defmodule PhoenixLake.Schemas.Job do
  @moduledoc """
  The API-facing job registry. One row per /v1/query (and later /v1/ingest)
  job, regardless of which queue executes it. Oban drives execution; this
  table carries the contract surface: stable string id, contract status
  vocabulary, result payload, and the DuckDB-service-side job handle used
  for real cancellation.
  """

  use Ecto.Schema

  @primary_key {:id, :string, autogenerate: false}

  schema "jobs" do
    field :kind, :string, default: "query"
    field :status, :string, default: "queued"
    field :queue, :string, default: "interactive"
    field :sql, :string
    field :database, :string
    field :result, :map
    field :error, :string
    field :service_job_id, :string
    field :oban_job_id, :integer
    field :table_name, :string
    field :source_key, :string
    field :read_only, :boolean, default: false

    timestamps(type: :utc_datetime, inserted_at: :created_at)
  end

  def changeset(job, attrs) do
    job
    |> Ecto.Changeset.cast(attrs, [
      :id,
      :kind,
      :status,
      :queue,
      :sql,
      :database,
      :result,
      :error,
      :service_job_id,
      :oban_job_id,
      :table_name,
      :source_key,
      :read_only
    ])
    |> Ecto.Changeset.validate_required([:id, :status, :queue])
  end
end
