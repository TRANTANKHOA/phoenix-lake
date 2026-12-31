# M1 Task 5 — real service build. Multi-stage: builder compiles the bundled
# DuckDB amalgamation (slow) in a Cargo.lock-keyed layer so source-only
# changes recompile just the service crate; runtime stays slim.
FROM rust:1-slim AS builder

RUN apt-get update && apt-get install -y cmake pkg-config build-essential && rm -rf /var/lib/apt/lists/*

WORKDIR /app
# Layer 1 (expensive, keyed ONLY on Cargo.lock): build every dependency
# against a stub main — the bundled DuckDB amalgamation compiles here,
# ~10-15 min cold, and source-only changes never bust this layer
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
