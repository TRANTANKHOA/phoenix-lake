defmodule PhoenixLake.S3Test do
  use ExUnit.Case, async: false

  @moduledoc """
  Batch C: streaming uploads against the live gateway (same requirement
  as the ingest controller tests — the endpoint comes from config).
  Round-trips verify the multipart path byte-for-byte via sha256.
  """

  @tag :s3_integration
  test "small file round-trips as a single PUT" do
    body = :crypto.strong_rand_bytes(1024 * 64)
    key = "staging/test/#{System.unique_integer()}/small.bin"

    assert :ok = PhoenixLake.S3.stream_upload(key, write_tmp(body))
    assert {:ok, ^body} = PhoenixLake.S3.get_object(key)
    assert :ok = PhoenixLake.S3.delete_object(key)
  end

  @tag :s3_integration
  test "large file goes multipart and round-trips byte-for-byte" do
    # 8MiB chunk size + threshold: 3 parts worth, plus a ragged last part
    body = :crypto.strong_rand_bytes(8 * 1024 * 1024 * 2 + 123_456)
    key = "staging/test/#{System.unique_integer()}/large.bin"
    path = write_tmp(body)

    assert :ok = PhoenixLake.S3.stream_upload(key, path)
    assert {:ok, up} = PhoenixLake.S3.get_object(key)
    assert :crypto.hash(:sha256, up) == :crypto.hash(:sha256, body)
    assert :ok = PhoenixLake.S3.delete_object(key)
  end

  @tag :s3_integration
  test "hash_file matches a whole-file digest without loading it" do
    body = :crypto.strong_rand_bytes(5 * 1024 * 1024 + 7)
    path = write_tmp(body)

    assert {:ok, sha, size} = PhoenixLake.S3.hash_file(path)
    assert size == byte_size(body)
    assert sha == Base.encode16(:crypto.hash(:sha256, body), case: :lower)
  end

  defp write_tmp(body) do
    path = Path.join(System.tmp_dir!(), "s3_test_#{System.unique_integer()}.bin")
    File.write!(path, body)
    path
  end
end
