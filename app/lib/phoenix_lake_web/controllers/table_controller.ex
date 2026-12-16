defmodule PhoenixLakeWeb.TableController do
  use PhoenixLakeWeb, :controller

  alias PhoenixLake.Catalog

  action_fallback PhoenixLakeWeb.FallbackController
  plug PhoenixLakeWeb.Plugs.Authorize, [database: :query, permission: :read] when action in [:index]
  plug PhoenixLakeWeb.Plugs.Authorize, [database: :path, permission: :read] when action in [:show]
  plug PhoenixLakeWeb.Plugs.Authorize, [database: :body, table: :body, permission: :write] when action in [:create]
  plug PhoenixLakeWeb.Plugs.Authorize, [database: :path, table: :path, permission: :write] when action in [:update, :delete]

  def index(conn, params) do
    opts = [
      database: params["database"],
      limit: parse_limit(params["limit"])
    ]

    json(conn, %{tables: Enum.map(Catalog.list_tables(opts), &data/1)})
  end

  def create(conn, params) do
    with {:ok, table} <- Catalog.create_table(params) do
      conn
      |> put_status(:created)
      |> json(data(table))
    end
  end

  def show(conn, %{"database" => database, "table" => table}) do
    with {:ok, table} <- Catalog.get_table(database, table) do
      json(conn, data(table))
    end
  end

  def update(conn, %{"database" => database, "table" => name} = params) do
    with {:ok, table} <- Catalog.get_table(database, name),
         {:ok, table} <- Catalog.update_table(table, params) do
      json(conn, data(table))
    end
  end

  def delete(conn, %{"database" => database, "table" => name}) do
    with {:ok, table} <- Catalog.get_table(database, name),
         {:ok, _table} <- Catalog.delete_table(table) do
      json(conn, %{status: "deleted"})
    end
  end

  defp data(table) do
    %{
      name: table.name,
      database: table.database && table.database.name,
      description: table.description,
      row_count: table.row_count,
      size_bytes: table.size_bytes,
      snapshot_id: table.snapshot_id,
      partition_columns: table.partition_columns,
      columns: table.columns,
      created_at: table.created_at,
      updated_at: table.updated_at
    }
  end

  defp parse_limit(nil), do: nil

  defp parse_limit(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _rest} when n > 0 -> n
      _other -> nil
    end
  end

  defp parse_limit(_), do: nil
end
