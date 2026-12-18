# Copies the LiveView client bundles from deps into priv/static/assets.
# Run via `mix assets.vendor` (after deps.get / on dep bumps).
dest = "priv/static/assets"
File.mkdir_p!(dest)

files = [
  {"deps/phoenix/priv/static/phoenix.min.js", "#{dest}/phoenix.min.js"},
  {"deps/phoenix_live_view/priv/static/phoenix_live_view.js", "#{dest}/phoenix_live_view.js"}
]

for {src, out} <- files do
  File.cp!(src, out)
  IO.puts("vendored #{src} -> #{out}")
end
