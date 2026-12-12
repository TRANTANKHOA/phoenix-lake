defmodule PhoenixLake.Catalog do
  @moduledoc """
  Metadata CRUD for databases and tables — the control-plane side of the
  catalog. All data-plane effects (DuckLake ATTACH, Parquet) happen in the
  DuckDB service; this context owns Postgres metadata only.
  """

  import Ecto.Query
  alias PhoenixLake.Repo
  alias PhoenixLake.Schemas.{Database, Table}

  # ---------------------------------------------------------------- databases

  def list_databases do
    Repo.all(from d in Database, order_by: d.name)
  end

  def get_database(name) when is_binary(name) do
    case Repo.get_by(Database, name: name) do
      nil -> {:error, :not_found}
      db -> {:ok, db}
    end
  end

  def create_database(attrs) do
    %Database{}
    |> Database.changeset(attrs)
    |> Repo.insert()
  end

  def update_database(%Database{} = db, attrs) do
    db
    |> Database.changeset(attrs)
    |> Repo.update()
  end

  def delete_database(%Database{} = db) do
    Repo.delete(db)
  end

  # ------------------------------------------------------------------- tables

  def list_tables(opts \\ []) do
    database_id = opts[:database] && database_id_by_name(opts[:database])

    from(t in Table, preload: :database, order_by: [asc: t.name])
    |> filter_database(database_id)
    |> limit_rows(opts[:limit])
    |> Repo.all()
  end

  def get_table(database_name, table_name) do
    query =
      from t in Table,
        join: d in assoc(t, :database),
        where: d.name == ^database_name and t.name == ^table_name,
        preload: [database: d]

    case Repo.one(query) do
      nil -> {:error, :not_found}
      table -> {:ok, table}
    end
  end

  def create_table(attrs) when is_map(attrs) do
    columns = attrs["columns"]

    cond do
      # validate_length can't catch these: it only fires on changed fields,
      # and an absent param produces no change
      is_nil(columns) or columns == [] ->
        {:error, :bad_request}

      is_nil(attrs["database"]) or attrs["database"] == "" ->
        {:error, :bad_request}

      true ->
        with {:ok, db} <- get_database(attrs["database"]) do
          %Table{database_id: db.id}
          |> Table.changeset(attrs)
          |> Repo.insert()
          |> preload_database()
        end
    end
  end

  def update_table(%Table{} = table, attrs) do
    table
    |> Table.changeset(attrs)
    |> Repo.update()
  end

  def delete_table(%Table{} = table) do
    Repo.delete(table)
  end

  # ------------------------------------------------------------------ private

  defp database_id_by_name(name) do
    case Repo.get_by(Database, name: name) do
      nil -> :none
      db -> db.id
    end
  end

  defp filter_database(query, nil), do: query
  # unknown database name filters to an empty list, not an error
  defp filter_database(query, :none), do: where(query, false)
  defp filter_database(query, database_id) do
    where(query, [t], t.database_id == ^database_id)
  end

  defp limit_rows(query, nil), do: query
  defp limit_rows(query, limit) when is_integer(limit) and limit > 0 do
    limit(query, ^limit)
  end
  defp limit_rows(query, _), do: query

  defp preload_database({:ok, table}) do
    {:ok, Repo.preload(table, :database)}
  end
  defp preload_database(other), do: other
end
