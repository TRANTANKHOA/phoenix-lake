#!/usr/bin/env python3
"""Integration tests for Phoenix Lake API.

Usage:
    # Start backend first
    docker-compose up -d

    # Run all tests
    python3 tests/test_api.py

    # Run specific group
    python3 tests/test_api.py -k database
    python3 tests/test_api.py -k query
    python3 tests/test_api.py -k ingest
    python3 tests/test_api.py -k table
    python3 tests/test_api.py -k job
    python3 tests/test_api.py -k health

    # Base URL override
    BASE_URL=http://localhost:4000/v1 python3 tests/test_api.py
"""

import os
import sys
import json
import time
import tempfile
import struct
import pytest
import requests

BASE_URL = os.environ.get("BASE_URL", "http://localhost:4000/v1")
TIMEOUT = int(os.environ.get("TIMEOUT", "10"))

# M2 auth: seeded dev identities (app/priv/repo/seeds.exs keeps the literals
# in sync). Dev trust domain only — never production credentials.
ADMIN_TOKEN = "pk_live_4dm1n000dev-only-token-not-secret-00000000000000000000000000000000000000"
EDITOR_TOKEN = "pk_live_3d1t0r00dev-only-token-not-secret-11111111111111111111111111111111111111"
VIEWER_TOKEN = "pk_live_v13w3r00dev-only-token-not-secret-22222222222222222222222222222222222222"
EXPIRED_TOKEN = "pk_live_3xpyr3d0dev-only-token-not-secret-33333333333333333333333333333333333333"
AUTH_TOKEN = os.environ.get("AUTH_TOKEN", ADMIN_TOKEN)


def api(method, path, auth=..., **kwargs):
    """Make an authenticated API request and return (status_code, json).

    auth=... (default) sends the suite token (ADMIN via AUTH_TOKEN); pass a
    token string to act as another identity, or None for no credentials.
    """
    url = f"{BASE_URL}{path}"
    kwargs.setdefault("timeout", TIMEOUT)
    headers = dict(kwargs.pop("headers", {}) or {})
    if auth is ...:
        auth = AUTH_TOKEN
    if auth is not None:
        headers.setdefault("Authorization", f"Bearer {auth}")
    if headers:
        kwargs["headers"] = headers
    r = requests.request(method, url, **kwargs)
    try:
        body = r.json()
    except Exception:
        body = r.text
    return r.status_code, body


def create_dummy_parquet(num_rows=10):
    """Create a minimal Parquet file in /tmp."""
    # Use pyarrow if available, otherwise create a raw binary stub
    try:
        import pyarrow as pa
        import pyarrow.parquet as pq

        table = pa.table({
            "id": pa.array(range(num_rows), type=pa.int64()),
            "name": pa.array([f"row_{i}" for i in range(num_rows)], type=pa.string()),
            "value": pa.array([i * 1.5 for i in range(num_rows)], type=pa.float64()),
        })
        path = tempfile.mktemp(suffix=".parquet")
        pq.write_table(table, path)
        return path
    except ImportError:
        return None


# ============================================================
# Health
# ============================================================

class TestHealth:
    # id: API-001
    def test_health_returns_200(self):
        status, body = api("GET", "/health")
        assert status == 200
        assert body["status"] == "healthy"

    # id: API-002
    def test_health_reports_services(self):
        status, body = api("GET", "/health")
        assert status == 200
        for key in ["duckdb", "postgres", "s3"]:
            assert key in body, f"Health response missing '{key}'"
            assert body[key] in ("connected", "healthy", "ok")


# ============================================================
# Databases
# ============================================================

class TestDatabases:
    # id: API-003
    def test_list_databases(self):
        status, body = api("GET", "/databases")
        assert status == 200
        assert "databases" in body
        assert isinstance(body["databases"], list)

    # id: API-004
    def test_get_database(self):
        status, body = api("GET", "/databases/landing")
        assert status == 200
        assert body["name"] == "landing"

    # id: API-005
    def test_get_nonexistent_database(self):
        status, body = api("GET", "/databases/does_not_exist")
        assert status == 404

    # id: API-006
    def test_create_database(self):
        status, body = api("POST", "/databases", json={
            "name": "test_db",
            "description": "Integration test database"
        })
        assert status == 201
        assert body["name"] == "test_db"

        # Cleanup
        api("DELETE", "/databases/test_db")

    # id: API-007
    def test_create_database_missing_name(self):
        status, body = api("POST", "/databases", json={"description": "no name"})
        assert status == 400

    # id: API-008
    def test_update_database(self):
        # Create first
        api("POST", "/databases", json={"name": "update_test"})

        status, body = api("PUT", "/databases/update_test", json={
            "description": "updated description"
        })
        assert status == 200
        assert body["description"] == "updated description"

        # Cleanup
        api("DELETE", "/databases/update_test")

    # id: API-009
    def test_delete_database(self):
        api("POST", "/databases", json={"name": "delete_test"})
        status, body = api("DELETE", "/databases/delete_test")
        assert status == 200
        assert body["status"] == "deleted"

    # id: API-010
    def test_delete_nonexistent_database(self):
        status, body = api("DELETE", "/databases/ghost_db")
        assert status == 404


# ============================================================
# Tables
# ============================================================

class TestTables:
    # id: API-011
    def test_list_tables(self):
        status, body = api("GET", "/table")
        assert status == 200
        assert "tables" in body
        assert isinstance(body["tables"], list)

    # id: API-012
    def test_list_tables_filter_by_database(self):
        status, body = api("GET", "/table?database=landing")
        assert status == 200
        for table in body["tables"]:
            assert table["database"] == "landing"

    # id: API-013
    def test_create_table(self):
        status, body = api("POST", "/table", json={
            "name": "test_users",
            "database": "landing",
            "columns": [
                {"name": "id", "type": "BIGINT", "nullable": False},
                {"name": "email", "type": "VARCHAR", "nullable": True},
            ]
        })
        assert status == 201
        assert body["name"] == "test_users"
        assert body["database"] == "landing"
        assert len(body["columns"]) == 2

        # Cleanup
        api("DELETE", "/table/landing/test_users")

    # id: API-014
    def test_get_table_with_schema(self):
        # Create first
        api("POST", "/table", json={
            "name": "schema_test",
            "database": "landing",
            "columns": [
                {"name": "id", "type": "BIGINT"},
                {"name": "name", "type": "VARCHAR"},
            ]
        })

        status, body = api("GET", "/table/landing/schema_test")
        assert status == 200
        assert body["name"] == "schema_test"
        assert "columns" in body
        assert len(body["columns"]) >= 2

        # Cleanup
        api("DELETE", "/table/landing/schema_test")

    # id: API-015
    def test_get_nonexistent_table(self):
        status, body = api("GET", "/table/landing/ghost_table")
        assert status == 404

    # id: API-016
    def test_update_table(self):
        api("POST", "/table", json={
            "name": "update_table_test",
            "database": "landing",
            "columns": [{"name": "id", "type": "BIGINT"}]
        })

        status, body = api("PUT", "/table/landing/update_table_test", json={
            "description": "updated table"
        })
        assert status == 200
        assert body["description"] == "updated table"

        # Cleanup
        api("DELETE", "/table/landing/update_table_test")

    # id: API-017
    def test_delete_table(self):
        api("POST", "/table", json={
            "name": "delete_table_test",
            "database": "landing",
            "columns": [{"name": "id", "type": "BIGINT"}]
        })

        status, body = api("DELETE", "/table/landing/delete_table_test")
        assert status == 200
        assert body["status"] == "deleted"

    # id: API-018
    def test_delete_nonexistent_table(self):
        status, body = api("DELETE", "/table/landing/ghost")
        assert status == 404

    # id: API-019
    def test_create_table_missing_columns(self):
        status, body = api("POST", "/table", json={
            "name": "bad_table",
            "database": "landing"
        })
        assert status == 400


# ============================================================
# Query
# ============================================================

class TestQuery:
    # id: API-020
    def test_sync_query(self):
        status, body = api("POST", "/query", json={
            "sql": "SELECT 1 as num, 'hello' as msg",
            "database": "landing",
            "timeout_ms": 10000
        })
        assert status == 200
        assert "columns" in body
        assert "rows" in body
        assert body["row_count"] >= 1

    # id: API-021
    def test_async_query_returns_202(self):
        status, body = api("POST", "/query", json={
            "sql": "SELECT * FROM generate_series(1, 1000000)",
            "database": "landing",
            "timeout_ms": 1  # Force timeout -> async
        })
        assert status == 202
        assert "job_id" in body

    # id: API-022
    def test_query_missing_sql(self):
        status, body = api("POST", "/query", json={"database": "landing"})
        assert status == 400

    # id: API-023
    def test_get_async_query_results(self):
        # Start async query
        status, body = api("POST", "/query", json={
            "sql": "SELECT * FROM generate_series(1, 1000000)",
            "database": "landing",
            "timeout_ms": 1
        })
        if status == 202:
            job_id = body["job_id"]
            # Poll until done (max 30s)
            for _ in range(30):
                time.sleep(1)
                s, b = api("GET", f"/query/{job_id}")
                assert s == 200
                if b.get("status") in ("succeed", "failed"):
                    break
            assert b["status"] == "succeed"
            assert "result" in b

    # id: API-024
    def test_cancel_query(self):
        # Start async query
        status, body = api("POST", "/query", json={
            "sql": "SELECT * FROM generate_series(1, 10000000)",
            "database": "landing",
            "timeout_ms": 1
        })
        if status == 202:
            job_id = body["job_id"]
            time.sleep(0.5)
            s, b = api("POST", f"/query/{job_id}/cancel")
            assert s == 200
            assert b["status"] == "cancelled"

    # id: API-025
    def test_get_nonexistent_query(self):
        status, body = api("GET", "/query/nonexistent-id")
        assert status == 404


# ============================================================
# Ingest
# ============================================================

class TestIngest:
    # id: API-026
    def test_upload_parquet(self):
        path = create_dummy_parquet(10)
        if path is None:
            pytest.skip("pyarrow not installed, skipping parquet upload test")

        with open(path, "rb") as f:
            status, body = api("POST", "/ingest", files={
                "file": ("test_data.parquet", f, "application/octet-stream")
            }, data={"table": "test_ingest_table"})
        assert status == 202
        assert "job_id" in body

        os.unlink(path)

    # id: API-027
    def test_upload_missing_file(self):
        status, body = api("POST", "/ingest", json={})
        assert status in (400, 422)

    # id: API-028
    def test_get_ingest_status(self):
        path = create_dummy_parquet(5)
        if path is None:
            pytest.skip("pyarrow not installed")

        with open(path, "rb") as f:
            s, b = api("POST", "/ingest", files={
                "file": ("test.parquet", f, "application/octet-stream")
            }, data={"table": "status_test"})

        if s == 202:
            job_id = b["job_id"]
            # Poll until done
            for _ in range(30):
                time.sleep(1)
                s2, b2 = api("GET", f"/ingest/{job_id}")
                assert s2 == 200
                if b2.get("status") in ("succeed", "failed"):
                    break

        os.unlink(path)

    # id: API-029
    def test_cancel_ingest(self):
        # large enough that the load is still running at cancel time
        path = create_dummy_parquet(10_000_000)
        if path is None:
            pytest.skip("pyarrow not installed")

        with open(path, "rb") as f:
            s, b = api("POST", "/ingest", files={
                "file": ("large.parquet", f, "application/octet-stream")
            }, data={"table": "cancel_test"})

        if s == 202:
            job_id = b["job_id"]
            time.sleep(0.5)
            s2, b2 = api("POST", f"/ingest/{job_id}/cancel")
            assert s2 == 200
            assert b2["status"] == "cancelled"

        os.unlink(path)

    # id: API-030
    def test_get_nonexistent_ingest(self):
        status, body = api("GET", "/ingest/nonexistent-id")
        assert status == 404


# ============================================================
# Jobs
# ============================================================

class TestJobs:
    # id: API-031
    def test_list_jobs(self):
        status, body = api("GET", "/job")
        assert status == 200
        assert "jobs" in body
        assert isinstance(body["jobs"], list)

    # id: API-032
    def test_list_jobs_filter_by_status(self):
        status, body = api("GET", "/job?status=failed")
        assert status == 200
        for job in body["jobs"]:
            assert job["status"] == "failed"

    # id: API-033
    def test_list_jobs_filter_by_queue(self):
        status, body = api("GET", "/job?queue=ingest")
        assert status == 200
        for job in body["jobs"]:
            assert job["queue"] == "ingest"

    # id: API-034
    def test_get_job(self):
        # Create a job first (via query)
        s, b = api("POST", "/query", json={
            "sql": "SELECT * FROM generate_series(1, 1000000)",
            "database": "landing",
            "timeout_ms": 1
        })
        if s == 202:
            job_id = b["job_id"]
            s2, b2 = api("GET", f"/job/{job_id}")
            assert s2 == 200
            assert b2["id"] == job_id
            assert b2["status"] in ("queued", "running", "succeed", "failed")

    # id: API-035
    def test_get_nonexistent_job(self):
        status, body = api("GET", "/job/nonexistent-id")
        assert status == 404

    # id: API-036
    def test_cancel_job(self):
        s, b = api("POST", "/query", json={
            "sql": "SELECT * FROM generate_series(1, 10000000)",
            "database": "landing",
            "timeout_ms": 1
        })
        if s == 202:
            job_id = b["job_id"]
            time.sleep(0.5)
            s2, b2 = api("POST", f"/job/{job_id}/cancel")
            assert s2 == 200
            assert b2["status"] == "cancelled"

    # id: API-037
    def test_retry_job(self):
        # This test assumes there's a failed job in the system
        # In practice, you'd create one via a failing query
        s, b = api("POST", "/query", json={
            "sql": "SELECT * FROM nonexistent_table_xyz",
            "database": "landing",
            "timeout_ms": 1
        })
        if s == 202:
            job_id = b["job_id"]
            # Wait for it to fail
            for _ in range(15):
                time.sleep(1)
                s2, b2 = api("GET", f"/job/{job_id}")
                if b2.get("status") == "failed":
                    break
            if b2.get("status") == "failed":
                s3, b3 = api("POST", f"/job/{job_id}/retry")
                assert s3 == 200
                assert b3["status"] == "retrying"


# ============================================================
# Error Handling
# ============================================================

class TestErrors:
    # id: API-038
    def test_invalid_json(self):
        status, body = api("POST", "/query",
            data="not json",
            headers={"Content-Type": "application/json"})
        assert status == 400

    # id: API-039
    def test_unknown_path(self):
        status, body = api("GET", "/nonexistent/path")
        assert status == 404


# ============================================================
# Run
# ============================================================

if __name__ == "__main__":
    print(f"Testing against: {BASE_URL}")
    print(f"Timeout: {TIMEOUT}s")
    print()
    pytest.main([__file__, "-v", "--tb=short", "-x"] + sys.argv[1:])


# ============================================================
# Auth (M2)
# ============================================================

class TestAuth:
    def test_missing_token_returns_401(self):
        # id: API-040
        status, body = api("GET", "/databases", auth=None)
        assert status == 401
        assert body["error"]["code"] == "unauthorized"

    def test_invalid_token_returns_401(self):
        # id: API-041
        status, body = api("GET", "/job", auth="pk_live_wrong0000000000000000000000000000000000000000000")
        assert status == 401

    def test_malformed_token_returns_401(self):
        # id: API-042
        status, body = api("GET", "/job", auth="x")
        assert status == 401

    def test_expired_token_returns_401(self):
        # id: API-043
        status, body = api("GET", "/databases", auth=EXPIRED_TOKEN)
        assert status == 401

    def test_admin_token_authenticates(self):
        # id: API-044
        status, body = api("GET", "/databases", auth=ADMIN_TOKEN)
        assert status == 200
        assert isinstance(body["databases"], list)

    def test_health_stays_public(self):
        # id: API-045
        status, body = api("GET", "/health", auth=None)
        assert status == 200
        assert body["status"] == "healthy"


# ============================================================
# Grants (M2)
# ============================================================

class TestGrants:
    def test_viewer_can_query_granted_database(self):
        # id: API-046
        status, body = api("POST", "/query", auth=VIEWER_TOKEN, json={
            "sql": "SELECT 1 as n", "database": "landing", "timeout_ms": 10000,
        })
        assert status == 200
        assert body["row_count"] >= 1

    def test_viewer_cannot_query_ungranted_database(self):
        # id: API-047
        status, body = api("POST", "/query", auth=VIEWER_TOKEN, json={
            "sql": "SELECT 1 as n", "database": "refining", "timeout_ms": 10000,
        })
        assert status == 403
        assert body["error"]["code"] == "forbidden"

    def test_viewer_cannot_create_databases(self):
        # id: API-048
        status, body = api("POST", "/databases", auth=VIEWER_TOKEN,
                           json={"name": "nope"})
        assert status == 403

    def test_viewer_cannot_ingest(self):
        # id: API-049
        status, body = api("POST", "/ingest", auth=VIEWER_TOKEN,
                           data={"table": "nope"})
        assert status == 403

    def test_editor_write_passes_authorization(self):
        # id: API-050
        # editor holds write on landing: the authorize plug lets it through
        # to normal validation (400 missing file), never 401/403
        status, body = api("POST", "/ingest", auth=EDITOR_TOKEN,
                           data={"table": "x"})
        assert status in (400, 422)


# ============================================================
# MCP (POST /v1/mcp, architecture/MCP_SERVER.md)
# ============================================================

MCP_HEADERS = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
_mcp_sessions = {}


def mcp_session(token=AUTH_TOKEN):
    """Initialize handshake for a token (cached) and return the session id."""
    if token in _mcp_sessions:
        return _mcp_sessions[token]
    r = requests.post(f"{BASE_URL}/mcp", timeout=TIMEOUT,
                      headers={"Authorization": f"Bearer {token}", **MCP_HEADERS},
                      json={"jsonrpc": "2.0", "id": 1, "method": "initialize",
                            "params": {"protocolVersion": "2025-03-26", "capabilities": {},
                                       "clientInfo": {"name": "pytest", "version": "0"}}})
    sid = r.headers.get("mcp-session-id")
    requests.post(f"{BASE_URL}/mcp", timeout=TIMEOUT,
                  headers={"Authorization": f"Bearer {token}", "Mcp-Session-Id": sid, **MCP_HEADERS},
                  json={"jsonrpc": "2.0", "method": "notifications/initialized"})
    _mcp_sessions[token] = sid
    return sid


def mcp_request(payload, token=AUTH_TOKEN, sid="...", raw_headers=None):
    """POST one JSON-RPC message; sid='...' uses (and caches) the token's session."""
    if sid == "...":
        sid = mcp_session(token)
    headers = {"Authorization": f"Bearer {token}", **MCP_HEADERS}
    if sid is not None:
        headers["Mcp-Session-Id"] = sid
    if raw_headers:
        headers.update(raw_headers)
    r = requests.post(f"{BASE_URL}/mcp", timeout=60, headers=headers, json=payload)
    try:
        body = r.json()
    except Exception:
        body = r.text
    return r.status_code, body


def mcp_tool(name, arguments, token=AUTH_TOKEN):
    return mcp_request({"jsonrpc": "2.0", "id": 99, "method": "tools/call",
                        "params": {"name": name, "arguments": arguments}}, token=token)


def tool_text(body):
    inner = body["result"]["content"][0]["text"]
    return json.loads(inner) if inner.strip().startswith(("{", "[")) else inner


class TestMCP:
    def test_initialize_handshake(self):
        # id: API-051
        status, body = mcp_request({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                                    "params": {"protocolVersion": "2025-03-26", "capabilities": {},
                                               "clientInfo": {"name": "pytest", "version": "0"}}})
        assert status == 200
        assert body["result"]["serverInfo"]["name"] == "phoenix-lake"
        assert "tools" in body["result"]["capabilities"]

    def test_initialize_requires_auth(self):
        # id: API-052
        status, body = mcp_request({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                                    "params": {"protocolVersion": "2025-03-26", "capabilities": {},
                                               "clientInfo": {"name": "pytest", "version": "0"}}},
                                   token=None)
        assert status == 401
        assert body["error"]["code"] == "unauthorized"

    def test_tools_list_advertises_catalog(self):
        # id: API-053
        status, body = mcp_request({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        names = {t["name"] for t in body["result"]["tools"]}
        assert names == {"list_databases", "list_tables", "describe_table", "table_stats",
                         "list_snapshots", "query", "query_explain", "get_job", "list_jobs"}
        assert all(t["annotations"]["read_only"] for t in body["result"]["tools"])

    def test_list_databases(self):
        # id: API-054
        status, body = mcp_tool("list_databases", {})
        assert status == 200
        names = {d["name"] for d in tool_text(body)["databases"]}
        assert "landing" in names

    def test_viewer_list_tables_denied_on_ungranted(self):
        # id: API-055
        status, body = mcp_tool("list_tables", {"database": "refining"}, token=VIEWER_TOKEN)
        assert body["result"]["isError"] is True
        assert "read grant" in body["result"]["content"][0]["text"]

    def test_query_success(self):
        # id: API-056
        status, body = mcp_tool("query", {"sql": "SELECT i, i * 2 AS doubled FROM range(3) t(i)",
                                          "database": "landing"})
        data = tool_text(body)
        assert data["rows"] == [[0, 0], [1, 2], [2, 4]]
        assert data["truncated"] is False

    def test_query_row_cap(self):
        # id: API-057
        status, body = mcp_tool("query", {"sql": "SELECT i FROM range(50) t(i)",
                                          "database": "landing", "row_limit": 5})
        data = tool_text(body)
        assert data["returned_rows"] == 5
        assert data["total_rows"] == 50
        assert data["truncated"] is True

    def test_query_cell_truncation(self):
        # id: API-058
        status, body = mcp_tool("query", {"sql": "SELECT repeat('x', 10000) AS big",
                                          "database": "landing"})
        data = tool_text(body)
        assert len(data["rows"][0][0]) < 5000
        assert "truncated" in data["rows"][0][0]

    def test_query_write_rejected(self):
        # id: API-059
        status, body = mcp_tool("query", {"sql": "DELETE FROM landing.sensor_readings",
                                          "database": "landing"})
        assert body["result"]["isError"] is True
        assert "read-only" in body["result"]["content"][0]["text"]

    def test_query_viewer_grant_and_get_job_scoping(self):
        # id: API-060
        # viewer can query landing (read grant); get_job is scoped to a
        # read grant on the job's database (same rule as REST /v1/job) —
        # unknown job ids fail as not-found, no role gate in front
        status, body = mcp_tool("query", {"sql": "SELECT count(*) AS n FROM range(10) t(i)",
                                          "database": "landing"}, token=VIEWER_TOKEN)
        assert tool_text(body)["rows"][0][0] == 10

        status, body = mcp_tool("get_job", {"job_id": "whatever"}, token=VIEWER_TOKEN)
        assert body["result"]["isError"] is True
        assert "not found" in body["result"]["content"][0]["text"]

    def test_query_cross_database_sql_rejected(self):
        # id: API-062
        # grant check covers the database ARG; SQL fully-qualifying into
        # another catalog must not escape it (review P0, MCP-facing)
        status, body = mcp_tool("query", {
            "sql": "SELECT count(*) AS n FROM refining.pg_tables",
            "database": "landing"}, token=VIEWER_TOKEN)
        assert body["result"]["isError"] is True
        assert "outside the granted" in body["result"]["content"][0]["text"]

        # sanity: a landing-flavored alias without cross-db dots passes
        status, body = mcp_tool("query", {
            "sql": "SELECT i FROM range(3) AS landing_alias(i)",
            "database": "landing"}, token=VIEWER_TOKEN)
        assert body["result"]["isError"] is False

    def test_get_job_on_ingest_job(self):
        # id: API-063
        # ingest results have a different shape than query results —
        # get_job must return them verbatim, not crash the transport
        path = create_dummy_parquet(5)
        if path is None:
            pytest.skip("pyarrow not installed")
        try:
            with open(path, "rb") as f:
                status, body = api("POST", "/ingest", files={
                    "file": ("mcp_ingest.parquet", f, "application/octet-stream")
                }, data={"table": "mcp_ingest_kind_check"})
            assert status == 202
            ingest_id = body["job_id"]

            for _ in range(30):
                s, b = api("GET", f"/ingest/{ingest_id}")
                if b.get("status") in ("succeed", "failed"):
                    break
                time.sleep(1)
            assert b["status"] == "succeed"

            status, body = mcp_tool("get_job", {"job_id": ingest_id})
            data = tool_text(body)
            assert data["status"] == "succeed"
            assert data["result"]["table"] == "mcp_ingest_kind_check"
        finally:
            os.unlink(path)

    def test_async_flip_and_poll(self):
        # id: API-061
        # heavy query exceeds the 4s sync budget: returns a job_id, then
        # get_job (admin) eventually reports succeed with shaped rows
        status, body = mcp_tool("query", {"sql": "SELECT sum(a + b) AS s FROM range(60000) a, range(60000) b",
                                          "database": "landing"})
        data = tool_text(body)
        assert data.get("async") is True
        job_id = data["job_id"]

        terminal = None
        for _ in range(40):
            s, b = mcp_tool("get_job", {"job_id": job_id})
            polled = tool_text(b)
            if polled["status"] in ("succeed", "failed"):
                terminal = polled
                break
            time.sleep(1)
        assert terminal is not None
        assert terminal["status"] == "succeed"
        assert terminal["rows"][0][0] == 215996400000000

    def test_unknown_method_answered_inline_not_202(self):
        # id: API-068
        # SPEC-063: unknown request methods (e.g. ZCode's 2026-07-28
        # server/discover negotiation probe) must get a synchronous
        # -32601 on the POST, not hermes' 202-then-stream which no
        # inline-JSON client ever receives
        status, body = mcp_request({"jsonrpc": "2.0", "id": "probe-1",
                                    "method": "server/discover", "params": {}})
        assert status == 200
        assert body["id"] == "probe-1"
        assert body["error"]["code"] == -32601

    def test_known_method_still_reaches_hermes(self):
        # id: API-069
        # SPEC-063 companion: the guard must not shadow real methods —
        # ping is known and reaches hermes even without a session
        status, body = mcp_request({"jsonrpc": "2.0", "id": 7,
                                    "method": "ping"})
        assert status == 200
        assert "error" not in body or body["error"]["code"] != -32601

    def test_list_jobs_admin_filters_by_kind(self):
        # id: API-070
        # SPEC-064: admin lists jobs across databases, kind-filterable,
        # with the bounded listing shape
        status, body = mcp_tool("list_jobs", {"kind": "ingest", "limit": 10})
        data = tool_text(body)
        assert status == 200
        assert data["returned"] <= 10
        assert all(j["kind"] == "ingest" for j in data["jobs"])
        assert all({"job_id", "kind", "status", "database"} <= set(j) for j in data["jobs"])

    def test_list_jobs_scoped_to_readable_databases(self):
        # id: API-071
        # SPEC-064: the viewer (landing read only) never sees jobs from
        # other databases; the admin's database filter narrows within
        # its own scope
        s, b = api("POST", "/query", json={"sql": "SELECT 42 AS x", "database": "refining",
                                           "timeout_ms": 1})
        assert s == 202
        refining_job = b["job_id"]

        status, body = mcp_tool("list_jobs", {"limit": 200}, token=VIEWER_TOKEN)
        jobs = tool_text(body)["jobs"]
        assert all(j["database"] == "landing" for j in jobs)

        status, body = mcp_tool("list_jobs", {"database": "refining"})
        assert any(j["job_id"] == refining_job for j in tool_text(body)["jobs"])

    def test_get_job_scoped_to_job_database(self):
        # id: API-072
        # SPEC-065: get_job mirrors REST /v1/job — a read grant on the
        # job's database is enough; the viewer may poll landing jobs but
        # not a refining one
        s, b = api("POST", "/query", json={"sql": "SELECT 42 AS x", "database": "refining",
                                           "timeout_ms": 1})
        refining_job = b["job_id"]

        status, body = mcp_tool("get_job", {"job_id": refining_job}, token=VIEWER_TOKEN)
        assert body["result"]["isError"] is True
        assert "no read grant on database 'refining'" in body["result"]["content"][0]["text"]

        # ingest jobs live in landing — the viewer can poll one
        path = create_dummy_parquet(5)
        with open(path, "rb") as f:
            s, b = api("POST", "/ingest", files={"file": ("s.parquet", f, "application/octet-stream")},
                       data={"table": "get_job_scope_test"})
        os.unlink(path)
        status, body = mcp_tool("get_job", {"job_id": b["job_id"]}, token=VIEWER_TOKEN)
        assert body["result"]["isError"] is False
        assert tool_text(body)["status"] in ("queued", "running", "succeed", "failed")

    def test_table_stats_reads_data_plane(self):
        # id: API-073
        # SPEC-066: stats come from DuckDB, not the registry — ingest a
        # fresh table (with a NULL cell) and read live counts back. The
        # table name is unique per run: ingest APPENDS, so a fixed name
        # would accumulate rows across runs.
        import pyarrow as pa, pyarrow.parquet as pq, tempfile, uuid
        tname = f"t_stats_{uuid.uuid4().hex[:12]}"
        table = pa.table({
            "id": pa.array([1, 2, 3], type=pa.int64()),
            "note": pa.array(["a", None, "c"], type=pa.string()),
        })
        path = tempfile.mktemp(suffix=".parquet")
        pq.write_table(table, path)
        with open(path, "rb") as f:
            s, b = api("POST", "/ingest", files={"file": ("stats_src.parquet", f, "application/octet-stream")},
                       data={"table": tname})
        os.unlink(path)
        for _ in range(30):
            s2, b2 = api("GET", f"/ingest/{b['job_id']}")
            if b2.get("status") in ("succeed", "failed"):
                break
            time.sleep(1)
        assert b2.get("status") == "succeed"

        status, body = mcp_tool("table_stats", {"database": "landing", "table": tname})
        data = tool_text(body)
        assert data["table"] == tname
        assert data["row_count"] == 3
        cols = {c["name"]: c for c in data["columns"]}
        assert cols["note"]["type"] == "VARCHAR"
        assert cols["note"]["null_count"] == 1
        assert cols["id"]["null_count"] == 0

    def test_table_stats_guards(self):
        # id: API-074
        # read-grant scoping + identifier validation before any SQL is
        # interpolated
        status, body = mcp_tool("table_stats", {"database": "refining", "table": "anything"},
                                token=VIEWER_TOKEN)
        assert body["result"]["isError"] is True
        assert "no read grant" in body["result"]["content"][0]["text"]

        status, body = mcp_tool("table_stats", {"database": "landing", "table": 'x" OR 1=1 --'})
        assert body["result"]["isError"] is True
        assert "plain identifier" in body["result"]["content"][0]["text"]

    def test_list_snapshots_and_time_travel(self):
        # id: API-075
        # SPEC-066: snapshot history from the DuckLake catalog, then
        # time-travel to the commit that created payments via plain
        # query syntax
        status, body = mcp_tool("list_snapshots", {"database": "landing"})
        data = tool_text(body)
        ids = [s["snapshot_id"] for s in data["snapshots"]]
        assert ids[0] == 0                      # catalog creation
        assert ids == sorted(ids)
        assert all("T" in s["committed_at"] for s in data["snapshots"])

        payments_snap = next(s["snapshot_id"] for s in data["snapshots"]
                             if "payments" in s["tables_touched"])
        status, body = mcp_tool("query", {"sql": "SELECT count(*) AS n FROM landing.payments",
                                          "database": "landing"})
        now = tool_text(body)["rows"][0][0]
        status, body = mcp_tool("query", {
            "sql": f"SELECT count(*) AS n FROM landing.payments AT (VERSION => {payments_snap})",
            "database": "landing"})
        assert tool_text(body)["rows"][0][0] == now

    def test_explain_analyze_write_is_rejected(self):
        # id: API-076
        # SPEC-055 companion: DuckDB EXECUTES the statement behind
        # EXPLAIN ANALYZE — the data-plane guard classifies the payload,
        # so a DELETE hidden there is rejected and rows survive
        import pyarrow as pa, pyarrow.parquet as pq, tempfile, uuid
        tname = f"t_ea_guard_{uuid.uuid4().hex[:10]}"
        table = pa.table({"id": pa.array([1, 2, 3], type=pa.int64())})
        path = tempfile.mktemp(suffix=".parquet")
        pq.write_table(table, path)
        with open(path, "rb") as f:
            s, b = api("POST", "/ingest", files={"file": ("ea.parquet", f, "application/octet-stream")},
                       data={"table": tname})
        os.unlink(path)
        for _ in range(30):
            s2, b2 = api("GET", f"/ingest/{b['job_id']}")
            if b2.get("status") in ("succeed", "failed"):
                break
            time.sleep(1)
        assert b2.get("status") == "succeed"

        status, body = mcp_tool("query", {
            "sql": f"EXPLAIN ANALYZE DELETE FROM landing.{tname}", "database": "landing"})
        assert body["result"]["isError"] is True
        assert "behind EXPLAIN ANALYZE" in body["result"]["content"][0]["text"]

        status, body = mcp_tool("query", {"sql": f"SELECT count(*) AS n FROM landing.{tname}",
                                          "database": "landing"})
        assert tool_text(body)["rows"][0][0] == 3      # nothing was executed

    def test_query_explain_returns_plan(self):
        # id: API-077
        # SPEC-067: the plan without executing; inner SQL obeys the
        # same cross-database rule as query
        status, body = mcp_tool("query_explain", {
            "sql": "SELECT count(*) FROM landing.payments WHERE amount > 100",
            "database": "landing"})
        data = tool_text(body)
        assert [r[0] for r in data["rows"]] == ["physical_plan"]

        status, body = mcp_tool("query_explain", {
            "sql": "SELECT * FROM landing.payments p JOIN refining.x r ON 1=1",
            "database": "landing"})
        assert body["result"]["isError"] is True
        assert "outside the granted" in body["result"]["content"][0]["text"]

    def test_retry_preserves_read_only_posture(self):
        # id: API-078
        # SPEC-068: the M3 P1 "read_only lost on retry" — the guarantee
        # lives on the job ROW (retried Oban args omit it), and the job
        # payload exposes it so the posture is observable end to end
        s, b = api("POST", "/query", json={"sql": "SELECT sum(a + b) AS s FROM range(60000) a, range(60000) b",
                                           "timeout_ms": 1})
        assert s == 202
        job_id = b["job_id"]
        assert b["read_only"] is True

        # heavy SQL: the job stays alive long enough to cancel mid-run
        s, b = api("POST", f"/job/{job_id}/cancel")
        assert s == 200
        s, b = api("GET", f"/job/{job_id}")
        assert b["status"] == "cancelled"
        assert b["read_only"] is True

        s, b = api("POST", f"/job/{job_id}/retry")
        assert s == 200
        for _ in range(30):
            s, b = api("GET", f"/job/{job_id}")
            if b["status"] in ("succeed", "failed"):
                break
            time.sleep(1)
        assert b["status"] == "succeed"
        assert b["read_only"] is True          # survived the retry re-enqueue

    def test_concurrent_mcp_sessions(self):
        # id: API-079
        # SPEC-069: interleaved MCP sessions with independent
        # initialize handshakes hammering mixed tools — no cross-session
        # errors, no deadlock, no guard regressions under concurrency
        import threading

        errors = []

        def session_worker(n):
            try:
                token = VIEWER_TOKEN if n % 2 else AUTH_TOKEN
                sid = mcp_session(token)
                for i in range(4):
                    status, body = mcp_request(
                        {"jsonrpc": "2.0", "id": 100 + i, "method": "tools/call",
                         "params": {"name": "query",
                                    "arguments": {"sql": "SELECT count(*) AS n FROM landing.payments",
                                                  "database": "landing"}}},
                        token=token, sid=sid)
                    assert status == 200, f"session {n} iter {i}: {status}"
                    assert body["result"]["isError"] is False
                    status, body = mcp_request(
                        {"jsonrpc": "2.0", "id": 200 + i, "method": "tools/call",
                         "params": {"name": "list_tables",
                                    "arguments": {"database": "landing"}}},
                        token=token, sid=sid)
                    assert status == 200
            except Exception as e:  # noqa: BLE001 — collect, assert below
                errors.append(f"session {n}: {e!r}")

        threads = [threading.Thread(target=session_worker, args=(n,)) for n in range(4)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=120)
        assert not errors, errors
        # every worker finished (a hang surfaces as a join timeout + short errors list)
        assert not any(t.is_alive() for t in threads)


class TestQueryGuard:
    """SPEC-060..062 — the REST query surface is read-only and database-scoped."""

    def test_viewer_write_via_query_rejected(self):
        # id: API-064
        status, body = api("POST", "/query", auth=VIEWER_TOKEN, json={
            "database": "landing",
            "sql": "CREATE TABLE landing.guard_violation AS SELECT 42 AS x"})
        assert status == 403
        assert body["error"]["code"] == "forbidden"

        # the statement must not have executed
        status, body = api("POST", "/query", auth=VIEWER_TOKEN, json={
            "database": "landing",
            "sql": "SELECT count(*) FROM landing.guard_violation"})
        assert status == 400
        assert "guard_violation" in body["errors"]["detail"]

    def test_admin_write_via_query_rejected(self):
        # id: API-065
        status, body = api("POST", "/query", json={
            "database": "landing",
            "sql": "CREATE TABLE landing.guard_admin AS SELECT 1 AS x"})
        assert status == 403
        assert body["error"]["code"] == "forbidden"

        status, body = api("POST", "/query", json={
            "database": "landing",
            "sql": "SELECT count(*) FROM landing.guard_admin"})
        assert status == 400

    def test_query_cross_database_reference_rejected(self):
        # id: API-066
        status, body = api("POST", "/query", auth=VIEWER_TOKEN, json={
            "database": "landing",
            "sql": "SELECT count(*) AS n FROM reporting.pg_tables"})
        assert status == 403
        assert body["error"]["code"] == "forbidden"
        assert "reporting" in body["error"]["message"]

        # references to the granted database are unaffected
        status, body = api("POST", "/query", auth=VIEWER_TOKEN, json={
            "database": "landing",
            "sql": "SELECT count(*) AS n FROM landing.test_ingest_table"})
        assert status == 200

    def test_job_access_scoped_to_jobs_database(self):
        # id: API-067
        # row-yielding and >1ms so the sync budget deterministically trips
        # (sub-1024-row queries can legitimately finish inside 1ms)
        status, body = api("POST", "/query", json={
            "database": "reporting",
            "sql": "SELECT md5(i::TEXT) AS h FROM range(200000) AS t(i)",
            "timeout_ms": 1})
        assert status == 202
        jid = body["job_id"]

        try:
            status, body = api("GET", f"/job/{jid}", auth=VIEWER_TOKEN)
            assert status == 403
            assert body["error"]["code"] == "forbidden"

            status, _ = api("POST", f"/job/{jid}/cancel", auth=VIEWER_TOKEN)
            assert status == 403

            # a principal granted on the job's database still reaches it
            # (the unified /job surface keys the id as "id", unlike the
            # /query/:job_id alias)
            status, body = api("GET", f"/job/{jid}")
            assert status == 200
            assert body["id"] == jid

            # the unified listing hides jobs outside readable databases
            status, body = api("GET", "/job", auth=VIEWER_TOKEN)
            assert status == 200
            assert all(j.get("database") != "reporting" for j in body["jobs"])
            status, body = api("GET", "/job")
            assert any(j.get("database") == "reporting" for j in body["jobs"])
        finally:
            api("POST", f"/job/{jid}/cancel")


class TestIngestHardening:
    """Batch A — idempotent loads, auto-registration, additive evolution,
    breaking-change rejection (SPEC-070..073). Each test builds its own
    uniquely-named table so reruns never hit stale dedup claims."""

    @staticmethod
    def _parquet(table_spec, rows):
        """table_spec: list of (name, pyarrow type). rows: list of tuples."""
        import pyarrow as pa
        import pyarrow.parquet as pq

        cols = {
            name: pa.array([r[i] for r in rows], type=ptype)
            for i, (name, ptype) in enumerate(table_spec)
        }
        path = tempfile.mktemp(suffix=".parquet")
        pq.write_table(pa.table(cols), path)
        return path

    @staticmethod
    def _wait_job(job_id):
        for _ in range(40):
            s, b = api("GET", f"/job/{job_id}")
            if b.get("status") in ("succeed", "failed", "cancelled"):
                return b
            time.sleep(1)
        return {"status": "timeout"}

    def test_duplicate_upload_is_noop(self):
        # id: API-080
        # SPEC-070: same content, same table -> 202 duplicate:true with
        # the ORIGINAL job id; the table is not loaded twice
        import uuid
        table = "idem_" + uuid.uuid4().hex[:8]

        path = self._parquet(
            [("id", __import__("pyarrow").int64()), ("name", __import__("pyarrow").string())],
            [(i, f"r{i}") for i in range(5)])
        if path is None:
            pytest.skip("pyarrow not installed")

        with open(path, "rb") as f:
            s1, b1 = api("POST", "/ingest", files={
                "file": ("dup.parquet", f, "application/octet-stream")
            }, data={"table": table})
        assert s1 == 202
        assert self._wait_job(b1["job_id"])["status"] == "succeed"

        with open(path, "rb") as f:
            s2, b2 = api("POST", "/ingest", files={
                "file": ("dup.parquet", f, "application/octet-stream")
            }, data={"table": table})
        assert s2 == 202
        assert b2.get("duplicate") is True
        assert b2["job_id"] == b1["job_id"]

        s, q = api("POST", "/query", json={
            "database": "landing", "sql": f"SELECT count(*) AS n FROM landing.{table}",
            "timeout_ms": 10000})
        assert q["rows"] == [[5]]

    def test_first_ingest_auto_registers(self):
        # id: API-081
        # SPEC-071: the ingest IS the registration event — catalog row
        # with live columns, row_count, snapshot_id
        import uuid
        import pyarrow as pa
        table = "auto_" + uuid.uuid4().hex[:8]

        path = self._parquet(
            [("id", pa.int64()), ("label", pa.string())],
            [(i, f"L{i}") for i in range(7)])
        with open(path, "rb") as f:
            s, b = api("POST", "/ingest", files={
                "file": ("auto.parquet", f, "application/octet-stream")
            }, data={"table": table})
        assert s == 202
        assert self._wait_job(b["job_id"])["status"] == "succeed"

        s, t = api("GET", f"/table/landing/{table}")
        assert s == 200
        assert [c["name"] for c in t["columns"]] == ["id", "label"]
        assert all(c["type"] for c in t["columns"])
        assert t["row_count"] == 7
        assert t["snapshot_id"] is not None

    def test_additive_evolution_appends(self):
        # id: API-082
        # SPEC-072: new columns ALTER-ADD, rows append, registry follows
        import uuid
        import pyarrow as pa
        table = "evo_" + uuid.uuid4().hex[:8]

        base = self._parquet(
            [("id", pa.int64()), ("name", pa.string())],
            [(i, f"n{i}") for i in range(5)])
        with open(base, "rb") as f:
            s, b = api("POST", "/ingest", files={
                "file": ("v1.parquet", f, "application/octet-stream")
            }, data={"table": table})
        assert self._wait_job(b["job_id"])["status"] == "succeed"

        evolved = self._parquet(
            [("id", pa.int64()), ("name", pa.string()), ("score", pa.float64())],
            [(5 + i, f"n{5+i}", float(i)) for i in range(5)])
        with open(evolved, "rb") as f:
            s, b = api("POST", "/ingest", files={
                "file": ("v2.parquet", f, "application/octet-stream")
            }, data={"table": table})
        assert s == 202
        assert self._wait_job(b["job_id"])["status"] == "succeed"

        s, t = api("GET", f"/table/landing/{table}")
        assert [c["name"] for c in t["columns"]] == ["id", "name", "score"]
        assert t["row_count"] == 10
        s, q = api("POST", "/query", json={
            "database": "landing",
            "sql": f"SELECT count(*), count(score) FROM landing.{table}",
            "timeout_ms": 10000})
        assert q["rows"] == [[10, 5]]

    def test_breaking_schema_rejected(self):
        # id: API-083
        # SPEC-073: dropped column / type change fails loudly BEFORE
        # any write — the table is untouched
        import uuid
        import pyarrow as pa
        table = "brk_" + uuid.uuid4().hex[:8]

        base = self._parquet(
            [("id", pa.int64()), ("name", pa.string()), ("score", pa.float64())],
            [(i, f"n{i}", float(i)) for i in range(5)])
        with open(base, "rb") as f:
            s, b = api("POST", "/ingest", files={
                "file": ("v1.parquet", f, "application/octet-stream")
            }, data={"table": table})
        assert self._wait_job(b["job_id"])["status"] == "succeed"

        # drops `score` AND changes id's type
        breaking = self._parquet(
            [("id", pa.string()), ("name", pa.string())],
            [(f"s{i}", f"n{i}") for i in range(3)])
        with open(breaking, "rb") as f:
            s, b = api("POST", "/ingest", files={
                "file": ("v3.parquet", f, "application/octet-stream")
            }, data={"table": table})
        assert s == 202
        final = self._wait_job(b["job_id"])
        assert final["status"] == "failed"
        assert "incompatible schema" in final["error"]

        s, q = api("POST", "/query", json={
            "database": "landing", "sql": f"SELECT count(*) FROM landing.{table}",
            "timeout_ms": 10000})
        assert q["rows"] == [[5]]


class TestIdentities:
    """Batch B — admin identity management (SPEC-074..077). Rerun-safe:
    unique emails per run; the minted tokens die with their tests."""

    ADMIN = "pk_live_4dm1n000dev-only-token-not-secret-00000000000000000000000000000000000000"
    VIEWER = "pk_live_v13w3r00dev-only-token-not-secret-22222222222222222222222222222222222222"

    @staticmethod
    def _identity_email():
        import uuid
        return f"svc_test_{uuid.uuid4().hex[:10]}@phoenix-lake.dev"

    @staticmethod
    def _mint(email, name="t", ttl_days=None):
        body = {"email": email, "name": name}
        if ttl_days is not None:
            body["ttl_days"] = ttl_days
        return api("POST", "/token", json=body, auth=TestIdentities.ADMIN)

    def test_admin_surface_is_admin_only(self):
        # id: API-084
        # SPEC-074: the identity API is admin-only — a scoped viewer is
        # 403 on every route; unauthenticated is 401
        for method, path in (("GET", "/user"), ("POST", "/user"), ("GET", "/token")):
            s, _ = api(method, path, auth=VIEWER_TOKEN)
            assert s == 403, f"{method} {path}"
        s, _ = api("GET", "/user", auth="pk_live_nope")
        assert s == 401

    def test_create_identity_and_limits(self):
        # id: API-085
        # SPEC-074: 201 with echoed grants; duplicate email 409; the
        # admin role is rejected — seed-only
        email = self._identity_email()
        s, b = api("POST", "/user", json={
            "email": email, "name": "Feed", "role": "editor",
            "grants": [{"database": "landing", "permission": "read"},
                       {"database": "landing", "permission": "write"}]},
            auth=self.ADMIN)
        assert s == 201
        assert b["user"]["role"] == "editor"
        assert {g["permission"] for g in b["user"]["grants"]} == {"read", "write"}

        s, b = api("POST", "/user", json={
            "email": email, "name": "Feed2", "role": "editor"}, auth=self.ADMIN)
        assert s == 409

        s, b = api("POST", "/user", json={
            "email": self._identity_email(), "name": "r", "role": "admin"},
            auth=self.ADMIN)
        assert s == 400
        assert "seed-only" in b["errors"]["detail"]

    def test_least_privilege_scoping(self):
        # id: API-086
        # SPEC-075/076: plaintext shown exactly once (never in the
        # listing); the identity reads landing but not refining, and
        # cannot reach the admin surface
        email = self._identity_email()
        s, b = api("POST", "/user", json={
            "email": email, "name": "Feed", "role": "editor",
            "grants": [{"database": "landing", "permission": "read"},
                       {"database": "landing", "permission": "write"}]},
            auth=self.ADMIN)
        assert s == 201

        s, t = self._mint(email, "feed-key", 30)
        assert s == 201 and t["token"].startswith("pk_live_")
        plaintext = t["token"]

        s, b = api("GET", "/token", auth=self.ADMIN)
        assert s == 200
        listed = [t2 for t2 in b["tokens"] if t2["name"] == "feed-key" and t2["user_email"] == email]
        assert listed and plaintext not in json.dumps(b)  # prefix only

        s, b = api("POST", "/query", json={
            "database": "landing", "sql": "SELECT count(*) AS n FROM landing.payments",
            "timeout_ms": 10000}, auth=plaintext)
        assert s == 200 and b["rows"][0][0] >= 1

        s, _ = api("POST", "/query", json={
            "database": "refining", "sql": "SELECT 1", "timeout_ms": 5000},
            auth=plaintext)
        assert s == 403
        s, _ = api("POST", "/user", json={
            "email": self._identity_email(), "name": "x", "role": "viewer"},
            auth=plaintext)
        assert s == 403

    def test_expiry_rejects_immediately(self):
        # id: API-087
        # SPEC-077: a negative TTL mints an already-expired token — 401
        email = self._identity_email()
        api("POST", "/user", json={
            "email": email, "name": "Feed", "role": "viewer",
            "grants": [{"database": "landing", "permission": "read"}]},
            auth=self.ADMIN)
        s, t = self._mint(email, "stale", -1)
        assert s == 201
        s, _ = api("GET", "/table?database=landing", auth=t["token"])
        assert s == 401

    def test_revocation_rejects_immediately(self):
        # id: API-088
        # SPEC-077: revocation is deletion — the token works until the
        # DELETE lands, then 401 on the very next use
        email = self._identity_email()
        api("POST", "/user", json={
            "email": email, "name": "Feed", "role": "viewer",
            "grants": [{"database": "landing", "permission": "read"}]},
            auth=self.ADMIN)
        s, t = self._mint(email, "doomed")
        assert s == 201

        s, _ = api("GET", "/table?database=landing", auth=t["token"])
        assert s == 200

        s, b = api("DELETE", f"/token/{t['id']}", auth=self.ADMIN)
        assert s == 200

        s, _ = api("GET", "/table?database=landing", auth=t["token"])
        assert s == 401


class TestStreamingIngest:
    """Batch C — constant-memory ingest (SPEC-078). Files above the 8MiB
    threshold travel the S3 multipart path; the API contract is unchanged."""

    def test_large_file_ingests_via_multipart(self):
        # id: API-089
        # SPEC-078: a >8MiB parquet (multipart path) ingests exactly like
        # a small one — 202, succeed, true row count — and the same bytes
        # re-posted are a duplicate no-op (dedup holds at any size)
        import io
        import random
        import uuid

        import pyarrow as pa
        import pyarrow.parquet as pq

        table = "big_" + uuid.uuid4().hex[:8]
        rng = random.Random(42)
        n = 300_000
        # 40-char hex strings defeat compression: pushes the parquet
        # past the 8MiB multipart threshold
        t = pa.table({
            "id": pa.array(range(n), type=pa.int64()),
            "blob": pa.array([f"{rng.getrandbits(160):040x}" for _ in range(n)]),
        })
        buf = io.BytesIO()
        pq.write_table(t, buf)
        payload = buf.getvalue()
        assert len(payload) > 8 * 1024 * 1024, f"fixture too small: {len(payload)}"

        s, b = api("POST", "/ingest", files={
            "file": ("big.parquet", io.BytesIO(payload), "application/octet-stream")
        }, data={"table": table})
        assert s == 202
        job_id = b["job_id"]

        for _ in range(120):
            s, b = api("GET", f"/job/{job_id}")
            if b.get("status") in ("succeed", "failed"):
                break
            time.sleep(1)
        assert b["status"] == "succeed", b.get("error")

        s, q = api("POST", "/query", json={
            "database": "landing", "sql": f"SELECT count(*) AS n FROM landing.{table}",
            "timeout_ms": 30000})
        assert q["rows"] == [[n]]

        # same bytes again -> duplicate no-op (staged but never loaded)
        s, b = api("POST", "/ingest", files={
            "file": ("big.parquet", io.BytesIO(payload), "application/octet-stream")
        }, data={"table": table})
        assert s == 202
        assert b.get("duplicate") is True
        assert b["job_id"] == job_id

        s, q = api("POST", "/query", json={
            "database": "landing", "sql": f"SELECT count(*) AS n FROM landing.{table}",
            "timeout_ms": 30000})
        assert q["rows"] == [[n]]


@pytest.mark.xfail(reason="SPEC-040 IdP interactive login not implemented (phase 2)",
                   strict=False)
class TestIdPLogin:
    """Contract tests for the phase-2 interactive login (SPEC-040).

    Written test-first against the proposed /v1/auth flow; endpoint names are
    the proposal and move freely when the real design lands. They run against
    the seeded dev service with no IdP configured, so they xfail on 404 until
    the OAuth2/OIDC callback flow exists — un-xfail as part of that work.
    """

    def test_login_redirects_to_idp(self):
        # id: API-090
        r = requests.get(f"{BASE_URL}/auth/login", allow_redirects=False,
                         timeout=TIMEOUT)
        assert r.status_code in (302, 303)
        location = r.headers.get("Location", "")
        assert "authorize" in location

    def test_callback_creates_user_from_idp_identity(self):
        # id: API-091
        s = requests.Session()
        r = s.get(f"{BASE_URL}/auth/callback",
                  params={"code": "stub-code", "state": "stub-state"},
                  allow_redirects=False, timeout=TIMEOUT)
        assert r.status_code in (302, 303)

        # the user record was found or created from the IdP identity
        r = s.get(f"{BASE_URL}/user/me", timeout=TIMEOUT)
        assert r.status_code == 200
        assert r.json()["user"]["email"]

    def test_session_cookie_authenticates_subsequent_requests(self):
        # id: API-092
        s = requests.Session()
        s.get(f"{BASE_URL}/auth/callback",
              params={"code": "stub-code", "state": "stub-state"},
              timeout=TIMEOUT)

        # the cookie authenticates the next request without a bearer token
        r = s.get(f"{BASE_URL}/user/me", timeout=TIMEOUT)
        assert r.status_code == 200

        # and without it the same surface is unauthenticated
        r = requests.get(f"{BASE_URL}/user/me", timeout=TIMEOUT)
        assert r.status_code == 401
