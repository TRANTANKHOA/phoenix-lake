defmodule PhoenixLakeWeb.DatabaseController do
  use PhoenixLakeWeb, :controller

  alias PhoenixLake.Catalog

  action_fallback PhoenixLakeWeb.FallbackController
  plug PhoenixLakeWeb.Plugs.Authorize, [database: :path, permission: :read] when action in [:index, :show]
  plug PhoenixLakeWeb.Plugs.Authorize, [admin_only: true] when action in [:create, :update, :delete]

  def index(conn, _params) do
    json(conn, %{databases: Enum.map(Catalog.list_databases(), &data/1)})
  end

  def show(conn, %{"database" => name}) do
    with {:ok, db} <- Catalog.get_database(name) do
      json(conn, data(db))
    end
  end

  def create(conn, params) do
    with {:ok, db} <- Catalog.create_database(params) do
      conn
      |> put_status(:created)
      |> json(data(db))
    end
  end

  def update(conn, %{"database" => name} = params) do
    with {:ok, db} <- Catalog.get_database(name),
         {:ok, db} <- Catalog.update_database(db, params) do
      json(conn, data(db))
    end
  end

  def delete(conn, %{"database" => name}) do
    with {:ok, db} <- Catalog.get_database(name),
         {:ok, _db} <- Catalog.delete_database(db) do
      json(conn, %{status: "deleted"})
    end
  end

  defp data(db) do
    %{
      name: db.name,
      description: db.description,
      snapshot_count: db.snapshot_count,
      created_at: db.created_at,
      updated_at: db.updated_at
    }
  end
end
