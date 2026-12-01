# Placeholder so `docker compose up` (and `--profile scale`) builds succeed
# before the real service lands. The previous Dockerfile targeted an abandoned
# pg_wire / Postgres-wire-protocol design on 5432; the architecture specifies
# an HTTP (Axum) service on 6321 — see architecture/FIRST_GREEN_RUN.md Task 5,
# which replaces this with a multi-stage Rust build.
FROM alpine:3.20
CMD ["sleep", "infinity"]
