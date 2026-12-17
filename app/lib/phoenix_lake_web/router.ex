defmodule PhoenixLakeWeb.Router do
  use PhoenixLakeWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :api_auth do
    plug PhoenixLakeWeb.Plugs.Auth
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
