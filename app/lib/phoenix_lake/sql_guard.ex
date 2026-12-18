defmodule PhoenixLake.SqlGuard do
  @moduledoc """
  Statement-level query safety shared by the REST and MCP read paths.

  The data plane stays the trust boundary for read_only enforcement (a
  write statement is rejected by the duckdb-service itself); this guard
  covers what the service cannot see — SQL that word-bounded references
  a catalog other than the one the call was authorized for, escaping the
  grant check that only covers the database ARGUMENT.
  """

  @doc """
  {:ok, :ok} unless `sql` references a catalog in `catalogs` other than
  `database`; otherwise `{:error, message}` naming the first offender.
  """
  def reject_cross_database(sql, database, catalogs) do
    others =
      catalogs
      |> Enum.map(&to_string/1)
      |> List.delete(database)

    case Enum.filter(others, &contains_database_reference?(sql, &1)) do
      [] -> :ok
      [first | _] -> {:error, "forbidden: SQL references database '#{first}' outside the granted '#{database}'"}
    end
  end

  # Matches `<identifier>.<identifier>` segments and compares the qualifier —
  # `landing.t` and `landing . t` hit, `landing_alias(i)` does not.
  def contains_database_reference?(sql, db) do
    down = String.downcase(sql)

    Regex.scan(~r/[a-z_][a-z0-9_]*\s*\.\s*[a-z_"']/u, down)
    |> Enum.any?(fn [match | _] ->
      match |> String.trim_trailing() |> String.split(~r/\s*\.\s*/) |> hd() == db
    end)
  end
end
