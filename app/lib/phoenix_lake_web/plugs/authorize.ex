defmodule PhoenixLakeWeb.Plugs.Authorize do
  @moduledoc """
  Role/grant authorization (AUTH_MODULE Flow 3). Mounted per controller
  action with `when action in [...]`; resolves the target database/table
  from path/query params or a static value, then defers to
  `PhoenixLake.Accounts.granted?/4` (admin bypass, wildcard `*`).

  Opts:
    * `:permission` — :read | :write (admin actions just check the role)
    * `:database` — :path | :query | static string | :any (default :any)
    * `:table` — :path | :query | static string (default "*")
    * `:admin_only` — restrict the action to the admin role
  """

  import Plug.Conn

  def init(opts), do: opts

  def call(conn, opts) do
    user = conn.assigns[:current_user]

    cond do
      Keyword.get(opts, :admin_only, false) ->
        if user.role == :admin, do: conn, else: forbidden(conn)

      PhoenixLake.Accounts.granted?(user, Keyword.get(opts, :permission, :read), database(conn, opts), table(conn, opts)) ->
        conn

      true ->
        forbidden(conn)
    end
  end

  @doc """
  Job-surface authorization (SPEC-062): show needs read, cancel/retry need
  write — on the job's OWN database, since neither path params nor body
  carry one at fetch time.
  """
  def authorize_job(user, job, permission) do
    if PhoenixLake.Accounts.granted?(user, permission, job.database || "landing", "*") do
      :ok
    else
      {:error, {:forbidden, "Insufficient permissions"}}
    end
  end

  # body_params is %Plug.Conn.Unfetched{} when no parser matched the
  # content type — treat as absent rather than raising
  defp body_param(conn, key) do
    case conn.body_params do
      %Plug.Conn.Unfetched{} -> nil
      params -> params[key]
    end
  end

  defp database(conn, opts) do
    case Keyword.get(opts, :database, :any) do
      :any -> "*"
      :path -> conn.path_params["database"] || "landing"
      :body -> body_param(conn, "database") || "landing"
      :query -> conn.query_params["database"] || "*"
      {:static, value} -> value
      value when is_binary(value) -> value
    end
  end

  defp table(conn, opts) do
    case Keyword.get(opts, :table, "*") do
      :path -> conn.path_params["table"] || body_param(conn, "table") || "*"
      :query -> conn.query_params["table"] || body_param(conn, "table") || "*"
      :body -> body_param(conn, "table") || "*"
      value when is_binary(value) -> value
    end
  end

  defp forbidden(conn) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(403, Jason.encode!(%{error: %{code: "forbidden", message: "Insufficient permissions"}}))
    |> halt()
  end
end
