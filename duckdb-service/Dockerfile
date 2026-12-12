# M1 Task 5 — real service build. Multi-stage: builder compiles the bundled
# DuckDB amalgamation (slow, cached by layer), runtime stays slim.
FROM rust:1-slim AS builder

RUN apt-get update && apt-get install -y cmake pkg-config build-essential && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY Cargo.toml Cargo.lock ./
COPY src ./src
RUN cargo build --release

FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y ca-certificates && rm -rf /var/lib/apt/lists/*

COPY --from=builder /app/target/release/duckdb-service /usr/local/bin/duckdb-service

EXPOSE 6321
CMD ["duckdb-service"]
