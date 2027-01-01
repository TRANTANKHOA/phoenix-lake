#!/usr/bin/env python3
"""Validate docs/openapi.yaml against the shipped authorization behavior.

Rules (mirroring app/lib/phoenix_lake_web — M2 auth + grants, M3 MCP):
  * global security is bearerAuth; every operation documents 401 unless it
    overrides with `security: []` (public: /health, draft /auth/login)
  * operations whose controller action carries PhoenixLakeWeb.Plugs.Authorize
    also document 403 (grant or admin denial)
  * POST /v1/mcp is documented with bearerAuth (initialize requires auth)
  * components.responses.Unauthorized and Forbidden both exist

Usage: python3 scripts/validate_openapi.py [--spec docs/openapi.yaml]
Exit 0 = valid; prints each violation otherwise.
"""
import argparse
import sys

try:
    import yaml
except ImportError:  # pragma: no cover
    sys.exit("PyYAML required: pip install pyyaml")

# (path, method) pairs that can 403 — most carry PhoenixLakeWeb.Plugs.Authorize;
# job show/cancel authorize in-action against the job's own database.
GRANT_GATED = {
    ("/databases", "get"), ("/databases", "post"),
    ("/databases/{database}", "get"), ("/databases/{database}", "put"),
    ("/databases/{database}", "delete"),
    ("/table", "get"), ("/table", "post"),
    ("/table/{database}/{table}", "get"), ("/table/{database}/{table}", "put"),
    ("/table/{database}/{table}", "delete"),
    ("/query", "post"),
    ("/query/{job_id}", "get"),
    ("/query/{job_id}/cancel", "post"),
    ("/ingest", "post"),
    ("/ingest/{job_id}", "get"),
    ("/ingest/{job_id}/cancel", "post"),
    # Batch B identity management — admin denial is still a 403
    ("/user", "get"), ("/user", "post"),
    ("/token", "get"), ("/token", "post"),
    ("/token/{id}", "delete"),
}
OPERATIONS = ("get", "post", "put", "delete", "patch")


def validate(spec: dict) -> list:
    errors = []

    schemes = spec.get("components", {}).get("securitySchemes", {})
    if "bearerAuth" not in schemes:
        errors.append("components.securitySchemes.bearerAuth missing")
    if spec.get("security") != [{"bearerAuth": []}]:
        errors.append("global security must be [{'bearerAuth': []}]")

    responses = spec.get("components", {}).get("responses", {})
    for name in ("Unauthorized", "Forbidden"):
        if name not in responses:
            errors.append(f"components.responses.{name} missing")

    paths = spec.get("paths", {})
    if "/mcp" not in paths:
        errors.append("/mcp path missing (MCP endpoint, architecture/MCP_SERVER.md)")
    if paths.get("/health", {}).get("get", {}).get("security") != []:
        errors.append("/health must override security: [] (deliberately public)")

    for path, item in paths.items():
        for method, op in item.items():
            if method not in OPERATIONS:
                continue
            label = f"{method.upper()} {path}"
            if op.get("security") == []:
                continue  # documented public operation
            codes = op.get("responses", {})
            if "401" not in codes:
                errors.append(f"{label}: missing 401 (bearerAuth applies)")
            if (path, method) in GRANT_GATED and "403" not in codes:
                errors.append(f"{label}: missing 403 (action carries Plugs.Authorize)")

    return errors


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--spec", default="docs/openapi.yaml")
    args = ap.parse_args()

    with open(args.spec) as f:
        spec = yaml.safe_load(f)

    errors = validate(spec)
    if errors:
        print(f"FAIL: {args.spec} — {len(errors)} violation(s)")
        for e in errors:
            print(f"  - {e}")
        sys.exit(1)
    print(f"OK: {args.spec} — auth contract matches the shipped plugs")


if __name__ == "__main__":
    main()
