# Stage 1: Build Elixir release
# dated hexpm snapshots get pruned — refresh via
# https://hub.docker.com/v2/repositories/hexpm/elixir/tags?name=-debian-bookworm
FROM hexpm/elixir:1.18.6-erlang-27.3.4.21-debian-bookworm-20261123 AS builder

# build-essential: bcrypt_elixir compiles a NIF (make + gcc) — a bare
# builder fails at mix deps.compile
RUN apt-get update && apt-get install -y git build-essential && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY app/mix.exs app/mix.lock ./
RUN mix deps.get --only prod && mix deps.compile

COPY app/config ./config
COPY app/lib ./lib
COPY app/priv ./priv
# scripts/vendor_assets.exs runs at the assets.vendor step below
COPY app/scripts ./scripts

# refresh the vendored LiveView client JS into priv/static (no node
# here). Run via plain elixir — mix would demand dev-only deps
# (phoenix_live_reload) or, under MIX_ENV=prod, DATABASE_URL via
# runtime.exs; the script is pure stdlib File.cp!
RUN elixir scripts/vendor_assets.exs

ENV MIX_ENV=prod
RUN mix release

# Stage 2: Runtime — Phoenix + stateless Oban workers. No DuckDB binary
# here: workers talk to the duckdb-service over HTTP (:6321).
FROM python:3.12-slim-bookworm

RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    ca-certificates \
    git \
    && rm -rf /var/lib/apt/lists/*

# dbt lands with Phase 7; kept here so later phases don't need a rebuild
RUN pip install --no-cache-dir dbt-core dbt-postgres

# Install Elixir runtime from builder (WORKDIR first: COPY ./app is
# relative to it — this bit us once, the release landed in /)
ENV HOME=/home/app
RUN useradd -m -d /home/app app
WORKDIR /home/app

COPY --from=builder /app/_build/prod/rel/phoenix_lake ./app
RUN chown -R app:app /home/app
USER app

EXPOSE 4000

CMD ["app/bin/phoenix_lake", "start"]
