defmodule PhoenixLakeWeb.Router do
  use PhoenixLakeWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/v1", PhoenixLakeWeb do
    pipe_through :api

    get "/health", HealthController, :show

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
  end
end
