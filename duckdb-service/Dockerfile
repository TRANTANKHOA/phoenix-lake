# M1 Task 5 — real service build. Multi-stage: the builder stage FROMs
# the PREBUILT deps image (Dockerfile.builder, published to GHCR keyed
# on the Cargo.lock hash by duckdb-builder-image.yml) so runners never
# compile the bundled DuckDB amalgamation. The stub build below is a
# cargo cache hit when the image matches the lockfile; only if the
# image is stale/absent does it fall back to the full local compile.
ARG BUILDER_IMAGE=ghcr.io/trantankhoa/phoenix-lake-duckdb-builder:latest
FROM ${BUILDER_IMAGE} AS builder

WORKDIR /app
COPY Cargo.toml Cargo.lock ./
RUN mkdir -p src && echo 'fn main() {}' > src/main.rs \
    && cargo build --release && rm -rf src

# Layer 2 (cheap): the real crate — recompiles in seconds against the
# cached dependency artifacts
COPY src ./src
RUN touch src/main.rs && cargo build --release

# runtime must match the builder's glibc (rust:1-slim is on trixie;
# bookworm's glibc 2.36 cannot load the built binary)
FROM debian:trixie-slim

RUN apt-get update && apt-get install -y ca-certificates libstdc++6 && rm -rf /var/lib/apt/lists/*

COPY --from=builder /app/target/release/duckdb-service /usr/local/bin/duckdb-service

EXPOSE 6321
CMD ["duckdb-service"]
