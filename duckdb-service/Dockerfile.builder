# Prebuilt builder stage for the duckdb-service image. Carries the
# expensive part of the build — every dependency INCLUDING the bundled
# DuckDB amalgamation (~10-15 min of C++ compile) — against a stub main.
#
# Published to GHCR by .github/workflows/duckdb-builder-image.yml,
# tagged `lock-<sha256(Cargo.lock)[:12]>` + `latest`, so CI runners
# (and forks, and a fresh machine) PULL this instead of compiling the
# engine. Keyed on the lockfile: bump duckdb and this rebuilds once,
# everything else links against it.
#
# Local fallback (no GHCR access):
#   docker build -f Dockerfile.builder -t phoenix-lake-duckdb-builder:local .
#   BUILDER_IMAGE=phoenix-lake-duckdb-builder:local docker compose build duckdb-1
FROM rust:1-slim

RUN apt-get update && apt-get install -y cmake pkg-config build-essential && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY Cargo.toml Cargo.lock ./
RUN mkdir -p src && echo 'fn main() {}' > src/main.rs \
    && cargo build --release && rm -rf src

# keep /app/target + the cargo registry: the service Dockerfile FROMs
# this image, re-creates the same stub (cargo cache hit, seconds), then
# compiles only the small service crate on top
