# Seeds the three DuckLake catalog databases (landing, refining, reporting)
# referenced throughout the architecture docs. The S3 prefixes for these are
# created by the DuckLake ATTACH at duckdb-service boot (M1 Task 5).
alias PhoenixLake.Repo

catalogs = [
  %{name: "landing", description: "Raw ingested data — staging files land here"},
  %{name: "refining", description: "Cleaned and transformed datasets (dbt models)"},
  %{name: "reporting", description: "Final curated marts exposed to consumers"}
]

now = DateTime.utc_now() |> DateTime.truncate(:second)

for catalog <- catalogs do
  Repo.insert_all(
    "databases",
    [Map.merge(catalog, %{snapshot_count: 0, created_at: now, updated_at: now})],
    on_conflict: :nothing
  )
end
