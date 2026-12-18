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

  # HTML (M4): login/logout dead views
  def html_controller do
    quote do
      use Phoenix.Controller,
        formats: [:html],
        layouts: [html: {PhoenixLakeWeb.Layouts, :app}]

      import Plug.Conn
      import Plug.CSRFProtection, only: [get_csrf_token: 0]

      use Phoenix.VerifiedRoutes, endpoint: PhoenixLakeWeb.Endpoint, router: PhoenixLakeWeb.Router
    end
  end

  # Phoenix 1.7 HTML view module: embeds templates living beside the
  # matching <name>_html.ex module
  def html_templates do
    quote do
      use Phoenix.Template
      import Phoenix.Template
      import Plug.CSRFProtection, only: [get_csrf_token: 0]
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView,
        layout: {PhoenixLakeWeb.Layouts, :app}

      import Plug.CSRFProtection, only: [get_csrf_token: 0]

      use Phoenix.VerifiedRoutes, endpoint: PhoenixLakeWeb.Endpoint, router: PhoenixLakeWeb.Router
    end
  end

  def router do
    quote do
      use Phoenix.Router
      import Phoenix.LiveView.Router
    end
  end

  @doc """
  When used, dispatch to the controller/router functions defined above.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
