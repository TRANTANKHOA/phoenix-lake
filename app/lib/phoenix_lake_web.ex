defmodule PhoenixLakeWeb do
  @moduledoc """
  The entrypoint for defining the web interface of Phoenix Lake.
  A JSON API only — no HTML views, no layouts.
  """

  def controller do
    quote do
      use Phoenix.Controller, formats: [:json]

      import Plug.Conn

      alias PhoenixLakeWeb.Router.Helpers, as: Routes
    end
  end

  def router do
    quote do
      use Phoenix.Router
    end
  end

  @doc """
  When used, dispatch to the controller/router functions defined above.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
