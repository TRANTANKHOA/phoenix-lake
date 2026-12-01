defmodule PhoenixLakeWeb.Router do
  use PhoenixLakeWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/v1", PhoenixLakeWeb do
    pipe_through :api

    get "/health", HealthController, :show
  end
end
