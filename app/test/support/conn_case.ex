defmodule PhoenixLakeWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  It sets up the connection, adds JSON helpers,
  and provides shared setup for API tests.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      import Plug.Conn
      # keep the stricter local json_response below (also asserts non-empty
      # body); build_conn is shadowed to authenticate every request
      import Phoenix.ConnTest, except: [json_response: 2, build_conn: 0]
      import Phoenix.VerifiedRoutes

      import PhoenixLakeWeb.Router.Helpers

      @endpoint PhoenixLakeWeb.Endpoint
      @router PhoenixLakeWeb.Router

      defp json_response(conn, status) do
        assert conn.status == status
        assert conn.resp_body != ""
        Jason.decode!(conn.resp_body)
      end

      defp build_conn do
        Phoenix.ConnTest.build_conn()
        |> Plug.Conn.put_req_header(
          "authorization",
          "Bearer pk_live_4dm1n000dev-only-token-not-secret-00000000000000000000000000000000000000"
        )
      end

      defp post_json(conn, path, body \\ %{}) do
        conn
        |> put_req_header("content-type", "application/json")
        |> post(path, Jason.encode!(body))
      end

      defp put_json(conn, path, body \\ %{}) do
        conn
        |> put_req_header("content-type", "application/json")
        |> put(path, Jason.encode!(body))
      end
    end
  end

  setup tags do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(PhoenixLake.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)

    # M2: every controller test authenticates as the seeded dev admin
    # (seeds run in the test alias; the token row already exists)
    conn =
      Phoenix.ConnTest.build_conn()
      |> Plug.Conn.put_req_header(
        "authorization",
        "Bearer pk_live_4dm1n000dev-only-token-not-secret-00000000000000000000000000000000000000"
      )

    {:ok, conn: conn}
  end
end
