defmodule PhoenixLakeWeb.Router do
  use PhoenixLakeWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :api_auth do
    plug PhoenixLakeWeb.Plugs.Auth
  end

  # M4 UI — browser session auth (UI_DESIGN.md). IdP/OAuth is future
  # work; login is API-token based (architecture/M4_UI.md scope cuts).
  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :protect_from_forgery
    plug :put_root_layout, {PhoenixLakeWeb.Layouts, :root}
  end

  pipeline :browser_auth do
    plug PhoenixLakeWeb.Plugs.BrowserAuth
  end

  scope "/", PhoenixLakeWeb do
    pipe_through [:browser]

    get "/login", SessionController, :login
    post "/login", SessionController, :create
    get "/logout", SessionController, :delete
  end

  scope "/", PhoenixLakeWeb do
    pipe_through [:browser, :browser_auth]

    # the mount hook re-resolves the session for the websocket leg (the
    # plug only covers the initial HTTP render)
    live_session :authenticated, on_mount: {PhoenixLakeWeb.LiveUserAuth, :cont} do
      live "/", DashboardLive
      live "/query", QueryLive
      live "/datasets", DatasetsLive
      live "/datasets/:database/:table", TableLive
      live "/jobs", JobsLive
      live "/ingest", IngestLive
    end

    # browser twin of the API ingest (IngestPageController moduledoc)
    post "/ingest", IngestPageController, :create
  end

  # liveness probe — deliberately unauthenticated (SPEC-038)
  scope "/v1", PhoenixLakeWeb do
    pipe_through :api

    get "/health", HealthController, :show
  end

  scope "/v1", PhoenixLakeWeb do
    pipe_through [:api, :api_auth]

    get "/databases", DatabaseController, :index
    post "/databases", DatabaseController, :create
    get "/databases/:database", DatabaseController, :show
    put "/databases/:database", DatabaseController, :update
    delete "/databases/:database", DatabaseController, :delete

    get "/table", TableController, :index
    post "/table", TableController, :create
    get "/table/:database/:table", TableController, :show
    put "/table/:database/:table", TableController, :update
    delete "/table/:database/:table", TableController, :delete

    post "/query", QueryController, :create
    get "/query/:job_id", QueryController, :show
    post "/query/:job_id/cancel", QueryController, :cancel

    get "/job", JobController, :index
    get "/job/:id", JobController, :show
    post "/job/:id/cancel", JobController, :cancel
    post "/job/:id/retry", JobController, :retry

    post "/ingest", IngestController, :create
    get "/ingest/:job_id", IngestController, :show
    post "/ingest/:job_id/cancel", IngestController, :cancel

    # identity management (Batch B) — admin-only, mounted after the
    # api_auth plug with admin_only in the controllers
    get "/user", UserController, :index
    post "/user", UserController, :create
    get "/token", TokenController, :index
    post "/token", TokenController, :create
    delete "/token/:id", TokenController, :revoke
  end

  # MCP endpoint (architecture/MCP_SERVER.md): initialize requires auth
  # like everything else on /v1. Plugs.MCPEntry chains a method guard
  # (GET → 405) in front of hermes' plug — see its moduledoc for why the
  # standalone SSE stream must stay closed. A local module target also
  # sidesteps scope-alias expansion of forwarded plugs.
  scope "/v1" do
    pipe_through [:api, :api_auth]

    forward "/mcp", PhoenixLakeWeb.Plugs.MCPEntry
  end
end
