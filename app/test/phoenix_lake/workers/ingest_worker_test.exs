defmodule PhoenixLake.Workers.IngestWorkerTest do
  use PhoenixLakeWeb.ConnCase, async: false
  use Oban.Testing, repo: PhoenixLake.Repo

  @moduledoc """
  Batch-polish: poison files are quarantined (SPEC-080). Runs the real
  worker against the live gateway + duckdb service — deterministic
  failures (invalid parquet) move the staged bytes to quarantine/,
  release the dedup claim, mark the registry failed, and cancel the
  Oban job instead of burning retries on content that can never load.
  """

  alias PhoenixLake.{Jobs, Repo, S3}
  alias PhoenixLake.Schemas.Job

  test "invalid parquet is quarantined, not retried" do
    table = "poison_" <> Integer.to_string(System.unique_integer([:positive]))
    poison = :crypto.strong_rand_bytes(2048)

    {:ok, job} = Jobs.enqueue_ingest(table)
    key = S3.staging_key(job.id, "poison.parquet")
    :ok = S3.put_object(key, poison)

    sha = Base.encode16(:crypto.hash(:sha256, poison), case: :lower)
    {:ok, job} = Jobs.attach_source_and_dispatch(job, key, %{"sha256" => sha, "byte_size" => 2048})

    assert {:cancel, :quarantined} =
             perform_job(PhoenixLake.Workers.IngestWorker, %{
               "job_id" => job.id,
               "sha256" => sha,
               "byte_size" => 2048
             })

    # registry: failed, error names the quarantine home
    job = Repo.get!(Job, job.id)
    assert job.status == "failed"
    assert job.error =~ "No magic bytes" or job.error =~ "Parser" or job.error =~ "incompatible"
    assert job.error =~ "quarantine/"

    # bytes moved: staging gone, quarantine holds the poison
    qkey = String.replace_prefix(key, "staging/", "quarantine/")
    assert {:error, _} = S3.get_object(key)
    assert {:ok, ^poison} = S3.get_object(qkey)

    # dedup claim released — a corrected re-post is not a false duplicate
    assert {:error, :not_found} =
             PhoenixLake.Catalog.find_loaded_file("landing", table, sha)

    S3.delete_object(qkey)
  end
end
