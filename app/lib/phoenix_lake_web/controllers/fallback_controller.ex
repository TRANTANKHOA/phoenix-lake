defmodule PhoenixLakeWeb.FallbackController do
  @moduledoc """
  Translates context results into API responses:
  {:error, :not_found} -> 404, {:error, :bad_request} -> 400,
  {:error, {:forbidden, msg}} -> 403, invalid %Ecto.Changeset{} -> 400.
  """

  use PhoenixLakeWeb, :controller

  def call(conn, {:error, :not_found}) do
    conn
    |> put_status(:not_found)
    |> json(%{errors: %{detail: "Not Found"}})
  end

  def call(conn, {:error, {:forbidden, message}}) do
    conn
    |> put_status(:forbidden)
    |> json(%{error: %{code: "forbidden", message: message}})
  end

  def call(conn, {:error, :bad_request}) do
    conn
    |> put_status(:bad_request)
    |> json(%{errors: %{detail: "Bad Request"}})
  end

  def call(conn, {:error, %Ecto.Changeset{} = changeset}) do
    conn
    |> put_status(:bad_request)
    |> json(%{errors: %{detail: "Invalid parameters", fields: fields(changeset)}})
  end

  defp fields(changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} ->
      %{field => message}
    end)
  end
end
