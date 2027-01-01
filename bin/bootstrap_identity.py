#!/usr/bin/env python3
"""Bootstrap a least-privilege ingest identity and print a fresh token.

Service identities (Batch B): the lake seeder and other integration
feeds should NOT run as the shared admin master token. This script uses
the ADMIN token (one-time bootstrap) to create — or reuse — a
svc_ingest_feed identity scoped to landing read+write only, then mints
a token and prints the plaintext to stdout.

    FEED_TOKEN=$(python3 bin/bootstrap_identity.py)
    python3 bin/seed_lake.py --token "$FEED_TOKEN" ...

Idempotent on the identity (email-exists → mint for the existing user);
each run mints a NEW token, so captured output never reuses a leaked
one. The admin token is a bootstrap credential only.
"""

import argparse
import json
import os
import sys
import urllib.error
import urllib.request

DEFAULT_BASE_URL = "http://localhost:4012/v1"
DEFAULT_ADMIN_TOKEN = "pk_live_4dm1n000dev-only-token-not-secret-00000000000000000000000000000000000000"
IDENTITY_EMAIL = "svc_ingest_feed@phoenix-lake.dev"


def api(base, token, method, path, body=None):
    req = urllib.request.Request(
        base + path, method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"content-type": "application/json", "authorization": "Bearer " + token})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read() or b"null")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"null")
        except ValueError:
            return e.code, None


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--base-url", default=os.environ.get("BASE_URL", DEFAULT_BASE_URL))
    ap.add_argument("--admin-token", default=os.environ.get("ADMIN_TOKEN", DEFAULT_ADMIN_TOKEN))
    args = ap.parse_args()

    status, body = api(args.base_url, args.admin_token, "GET", "/health")
    if status != 200:
        sys.exit(f"stack not healthy at {args.base_url}: {status}")

    status, body = api(args.base_url, args.admin_token, "POST", "/user", {
        "email": IDENTITY_EMAIL,
        "name": "Ingest feed",
        "role": "editor",
        "grants": [
            {"database": "landing", "permission": "read"},
            {"database": "landing", "permission": "write"},
        ],
    })
    if status == 409:
        pass  # identity exists from a previous bootstrap — mint for it
    elif status != 201:
        sys.exit(f"identity create failed: {status} {body}")

    status, body = api(args.base_url, args.admin_token, "POST", "/token", {
        "email": IDENTITY_EMAIL, "name": "feed-key", "ttl_days": 30})
    if status != 201 or not body.get("token"):
        sys.exit(f"token mint failed: {status} {body}")

    print(body["token"])


if __name__ == "__main__":
    main()
