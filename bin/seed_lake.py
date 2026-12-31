#!/usr/bin/env python3
"""Seed the LAKE with a demo company dataset on a running phoenix-lake stack.

The control plane (identities, catalog databases) is seeded by
app/priv/repo/seeds.exs via `mix ecto.setup`. This script seeds the
DATA plane the same way a real client would — no direct DB/S3 access:

    1. generate parquet locally (pyarrow)
    2. POST /v1/ingest          (the same path the UI and tests use)
    3. poll GET /v1/job/:id     to terminal state
    4. POST /v1/table           register the schema in the catalog
    5. PUT  /v1/table           write the true row count

The dataset simulates a debt-collection agency ("Meridian Recovery") —
debtors, agents, placed accounts, payments, and contact attempts with
consistent cross-references and a status funnel (active → promised →
settled/paid/uncollectable). Deterministic (seed 42).

Idempotent: a table already registered is skipped; a duckdb table that
exists but was never registered (e.g. ingested via tests) is reconciled
by registration alone, no re-ingest. Re-run any time.

Usage:
    python3 bin/seed_lake.py
    python3 bin/seed_lake.py --base-url http://localhost:4010/v1
    python3 bin/seed_lake.py --token pk_live_...

The default token is the seeded DEV admin identity (dev/CI trust domain
only — same posture as seeds.exs, not a secret). Requires pyarrow.
"""

import argparse
import datetime as dt
import decimal
import json
import random
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid

DEFAULT_BASE_URL = "http://localhost:4012/v1"
DEFAULT_TOKEN = "pk_live_4dm1n000dev-only-token-not-secret-00000000000000000000000000000000000000"
JOB_POLL_SECONDS = 90
JOB_POLL_INTERVAL = 1.0
DATABASE = "landing"


def api(base, token, method, path, body=None, raw=None, content_type="application/json"):
    """One JSON (or raw multipart) request. Returns (status, parsed)."""
    data = raw if raw is not None else (
        json.dumps(body).encode() if body is not None else None)
    req = urllib.request.Request(
        base + path, method=method, data=data,
        headers={"authorization": "Bearer " + token, **(
            {"content-type": content_type} if data is not None else {})})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read() or b"null")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"null")
        except ValueError:
            return e.code, None


def multipart_upload(base, token, table, filename, content):
    """POST /v1/ingest with a hand-rolled multipart body (stdlib only)."""
    boundary = "----phoenixlakeseed" + uuid.uuid4().hex
    parts = [
        (f'--{boundary}\r\ncontent-disposition: form-data; name="table"\r\n\r\n'
         f'{table}\r\n').encode(),
        (f'--{boundary}\r\ncontent-disposition: form-data; name="file"; '
         f'filename="{filename}"\r\ncontent-type: application/octet-stream\r\n\r\n'
         ).encode(),
        content,
        f'\r\n--{boundary}--\r\n'.encode(),
    ]
    return api(base, token, "POST", "/ingest",
               raw=b"".join(parts),
               content_type=f"multipart/form-data; boundary={boundary}")


def query_one(base, token, sql):
    status, body = api(base, token, "POST", "/query",
                       {"database": DATABASE, "sql": sql, "timeout_ms": 10_000})
    if status != 200:
        return None
    return body.get("rows", [])


def duckdb_columns(base, token, table):
    """Introspect the table's ACTUAL duckdb types (schema 'main')."""
    rows = query_one(base, token,
        "SELECT column_name, data_type, is_nullable FROM information_schema.columns "
        f"WHERE table_schema='main' AND table_name='{table}' "
        "ORDER BY ordinal_position")
    return [{"name": r[0], "type": r[1].upper(), "nullable": r[2] == "YES"}
            for r in (rows or [])]


# ------------------------------------------------------------ the company story
# A debt-collection agency: creditors place portfolios of accounts; agents
# work them by call/sms/email/letter; some debtors promise, some pay in
# full, some settle, some go uncollectable. Payments are time-ordered and
# sum consistently against each account's status.

FIRST_NAMES = ["Ava", "Liam", "Noah", "Mia", "Lucas", "Isla", "Jack", "Zoe",
               "Owen", "Ruby", "Ethan", "Chloe", "Max", "Ella", "Sam", "Grace",
               "Leo", "Layla", "Theo", "Nina", "Hugo", "Ivy", "Ryan", "Sofia"]
LAST_NAMES = ["Nguyen", "Tran", "Smith", "Jones", "Kelly", "Wang", "Patel",
              "Brown", "Wilson", "Taylor", "Marsden", "Vu", "Campbell",
              "Reyes", "Novak", "Okafor", "Le", "Dimitriou", "Hall", "Chen",
              "Kaur", "Silva", "Moretti", "Fischer"]
STATES = [("NSW", 31), ("VIC", 25), ("QLD", 20), ("WA", 10),
          ("SA", 6), ("TAS", 3), ("ACT", 3), ("NT", 2)]
CREDITORS = ["CardOne Bank", "TeleWave Mobile", "Metro General Hospital",
             "BrightEnergy", "FinLoan Co", "UniFee Assist"]
TEAMS = ["recovery_a", "recovery_b", "skip_trace"]
PAYMENT_METHODS = [("ach", 45), ("card", 30), ("check", 15), ("bpay", 10)]
CHANNELS = [("call", 50), ("sms", 25), ("email", 15), ("letter", 10)]

NOW = None  # set in company_dataset


def utcnow():
    return dt.datetime.now(dt.timezone.utc).replace(tzinfo=None, microsecond=0)


def weighted(rng, pairs):
    """Pick from [(value, weight)] — deterministic given rng."""
    total = sum(w for _, w in pairs)
    pick = rng.uniform(0, total)
    upto = 0
    for value, w in pairs:
        upto += w
        if pick <= upto:
            return value
    return pairs[-1][0]


def money(rng, lo, hi):
    return decimal.Decimal(str(round(rng.uniform(lo, hi), 2)))


def spread(rng, start, end, n):
    """n datetimes spread evenly across (start, end], plus jitter."""
    span = (end - start).total_seconds()
    step = span / max(n, 1)
    return [start + dt.timedelta(seconds=int(i * step) + rng.randrange(0, max(int(step), 1)))
            for i in range(1, n + 1)]


def company_dataset(rng):
    """Build all tables in dependency order. Returns [(name, pyarrow_table)]."""
    import pyarrow as pa

    global NOW
    NOW = utcnow()
    ts = pa.timestamp("us")

    # --- debtors -------------------------------------------------------
    n_debtors = 800
    debtors = pa.table({
        "debtor_id": pa.array(range(1, n_debtors + 1), type=pa.int64()),
        "first_name": pa.array(rng.choice(FIRST_NAMES) for _ in range(n_debtors)),
        "last_name": pa.array(rng.choice(LAST_NAMES) for _ in range(n_debtors)),
        "state": pa.array(weighted(rng, STATES) for _ in range(n_debtors)),
        "credit_band": pa.array(
            weighted(rng, [("prime", 20), ("near-prime", 35), ("subprime", 45)])
            for _ in range(n_debtors)),
        "created_at": pa.array(spread(rng, NOW - dt.timedelta(days=1100), NOW, n_debtors), type=ts),
    })

    # --- agents --------------------------------------------------------
    n_agents = 12
    agents = pa.table({
        "agent_id": pa.array(range(1, n_agents + 1), type=pa.int64()),
        "name": pa.array(f"{rng.choice(FIRST_NAMES)} {rng.choice(LAST_NAMES)}"
                         for _ in range(n_agents)),
        "team": pa.array(weighted(rng, [(t, 1) for t in TEAMS]) for _ in range(n_agents)),
        "hired_at": pa.array(spread(rng, NOW - dt.timedelta(days=900), NOW - dt.timedelta(days=60), n_agents), type=ts),
    })

    # --- accounts (the placed portfolios) -------------------------------
    n_accounts = 1500
    statuses = [("active", 44), ("promise_to_pay", 16), ("paid_full", 18),
                ("settled", 12), ("uncollectable", 10)]
    account_ids = list(range(100_000, 100_000 + n_accounts))
    acc_status, acc_creditor, acc_original = [], [], []
    acc_current, acc_placed, acc_debtor, acc_rate = [], [], [], []
    for i in range(n_accounts):
        status = weighted(rng, statuses)
        original = money(rng, 320, 24_000)
        acc_status.append(status)
        acc_creditor.append(rng.choice(CREDITORS))
        acc_original.append(original)
        acc_debtor.append(rng.randrange(1, n_debtors + 1))
        acc_rate.append(decimal.Decimal(str(round(rng.uniform(0, 12), 2))))
        # placements arrive in monthly portfolio batches over 18 months
        acc_placed.append(NOW - dt.timedelta(
            days=rng.randrange(20, 550) + rng.randrange(0, 28)))
        # current balance follows the status story. active accounts start
        # at original — the real balance is recomputed from the ACTUAL
        # payments after they are generated (single source of truth)
        if status in ("paid_full", "settled"):
            acc_current.append(decimal.Decimal("0.00"))
        else:  # active / promise_to_pay / uncollectable
            acc_current.append(original)
    # (the accounts arrow table is built AFTER the payments so the
    # recomputed active balances are included — see below)

    # --- payments (consistent with each account's status) ---------------
    payment_rows = {"payment_id": [], "account_id": [], "amount": [], "method": [], "paid_at": []}
    pid = 500_000
    for idx in range(n_accounts):
        status, original, placed = acc_status[idx], acc_original[idx], acc_placed[idx]
        if status == "paid_full":
            n_pay = rng.randrange(3, 13)
            shares = sorted(rng.uniform(0.05, 0.5) for _ in range(n_pay - 1))
            cuts = [0] + shares + [1]
            amounts = [round(float(original) * (cuts[k + 1] - cuts[k]), 2)
                       for k in range(n_pay)]
            amounts[-1] = float(original) - sum(amounts[:-1])  # exact payoff
        elif status == "settled":
            n_pay = rng.randrange(1, 4)
            total = float(original) * rng.uniform(0.55, 0.65)  # settled for less
            amounts = [round(total / n_pay, 2) for _ in range(n_pay)]
            amounts[-1] = round(total - sum(amounts[:-1]), 2)
        elif status == "active" and rng.random() < 0.30:
            n_pay = rng.randrange(1, 5)
            total = float(original) * rng.uniform(0.05, 0.35)
            amounts = [round(total / n_pay, 2) for _ in range(n_pay)]
        else:
            continue  # promised/uncollectable/paying-nothing: no payments
        when = spread(rng, placed, min(NOW, placed + dt.timedelta(days=420)), n_pay)
        for amount, paid_at in zip(amounts, when):
            pid += 1
            payment_rows["payment_id"].append(pid)
            payment_rows["account_id"].append(account_ids[idx])
            payment_rows["amount"].append(
                decimal.Decimal(str(amount)).quantize(decimal.Decimal("0.01")))
            payment_rows["method"].append(weighted(rng, PAYMENT_METHODS))
            payment_rows["paid_at"].append(paid_at)
    # active balances: recompute from the actual payments so
    # current + paid == original holds exactly (consistency-checked)
    paid_sum = {}
    for acc_id, amt in zip(payment_rows["account_id"], payment_rows["amount"]):
        paid_sum[acc_id] = paid_sum.get(acc_id, decimal.Decimal("0.00")) + amt
    for idx in range(n_accounts):
        if acc_status[idx] == "active":
            acc_current[idx] = acc_original[idx] - paid_sum.get(
                account_ids[idx], decimal.Decimal("0.00"))

    accounts = pa.table({
        "account_id": pa.array(account_ids, type=pa.int64()),
        "debtor_id": pa.array(acc_debtor, type=pa.int64()),
        "creditor": pa.array(acc_creditor),
        "original_balance": pa.array(acc_original, type=pa.decimal128(12, 2)),
        "current_balance": pa.array(acc_current, type=pa.decimal128(12, 2)),
        "interest_rate": pa.array(acc_rate, type=pa.decimal128(5, 2)),
        "status": pa.array(acc_status),
        "placed_at": pa.array(acc_placed, type=ts),
    })

    payments = pa.table({
        "payment_id": pa.array(payment_rows["payment_id"], type=pa.int64()),
        "account_id": pa.array(payment_rows["account_id"], type=pa.int64()),
        "amount": pa.array(payment_rows["amount"], type=pa.decimal128(12, 2)),
        "method": pa.array(payment_rows["method"]),
        "paid_at": pa.array(payment_rows["paid_at"], type=ts),
    })

    # --- contact attempts (the work funnel) ------------------------------
    outcome_by_status = {
        "active": ([("contacted", 30), ("no_answer", 40), ("voicemail", 20), ("invalid_number", 10)], (2, 7)),
        "promise_to_pay": ([("no_answer", 35), ("voicemail", 20), ("contacted", 30), ("sms_replied", 15)], (4, 11)),
        "paid_full": ([("contacted", 45), ("no_answer", 30), ("voicemail", 25)], (1, 6)),
        "settled": ([("contacted", 55), ("no_answer", 30), ("voicemail", 15)], (2, 6)),
        "uncollectable": ([("no_answer", 45), ("invalid_number", 25), ("disconnected", 20), ("contacted", 10)], (6, 16)),
    }
    attempt_rows = {"attempt_id": [], "account_id": [], "agent_id": [],
                    "channel": [], "outcome": [], "attempted_at": []}
    aid = 900_000
    for idx in range(n_accounts):
        status, placed = acc_status[idx], acc_placed[idx]
        outcomes, (lo, hi) = outcome_by_status[status]
        n_att = rng.randrange(lo, hi + 1)
        when = spread(rng, placed, min(NOW, placed + dt.timedelta(days=200)), n_att)
        for k, attempt_at in enumerate(when):
            # the LAST attempt on a promise account is the promise itself
            if status == "promise_to_pay" and k == n_att - 1:
                outcome = "promised"
            else:
                outcome = weighted(rng, outcomes)
            aid += 1
            attempt_rows["attempt_id"].append(aid)
            attempt_rows["account_id"].append(account_ids[idx])
            attempt_rows["agent_id"].append(rng.randrange(1, n_agents + 1))
            attempt_rows["channel"].append(weighted(rng, CHANNELS))
            attempt_rows["outcome"].append(outcome)
            attempt_rows["attempted_at"].append(attempt_at)
    contact_attempts = pa.table({
        "attempt_id": pa.array(attempt_rows["attempt_id"], type=pa.int64()),
        "account_id": pa.array(attempt_rows["account_id"], type=pa.int64()),
        "agent_id": pa.array(attempt_rows["agent_id"], type=pa.int64()),
        "channel": pa.array(attempt_rows["channel"]),
        "outcome": pa.array(attempt_rows["outcome"]),
        "attempted_at": pa.array(attempt_rows["attempted_at"], type=ts),
    })

    return [
        ("debtors", debtors),
        ("agents", agents),
        ("accounts", accounts),
        ("payments", payments),
        ("contact_attempts", contact_attempts),
    ]


# ------------------------------------------------------------------------ driver

def seed_table(base, token, name, arrow_table):
    status, body = api(base, token, "GET", f"/table/{DATABASE}/{name}")
    if status == 200:
        print(f"  {name}: already registered (row_count={body.get('row_count')}) — skip")
        return True

    # ingested earlier but never registered (tests/manual runs)? reconcile
    cols = duckdb_columns(base, token, name)
    if not cols:
        import pyarrow.parquet as pq
        with tempfile.NamedTemporaryFile(suffix=".parquet", delete=False) as f:
            pq.write_table(arrow_table, f.name)
            blob = open(f.name, "rb").read()
            path = f.name
        try:
            status, body = multipart_upload(base, token, name,
                                            f"seed_{name}.parquet", blob)
        finally:
            import os
            os.unlink(path)
        if status != 202:
            print(f"  {name}: ingest failed {status} {body}")
            return False
        job_id = body["job_id"]
        print(f"  {name}: ingesting as {job_id}…")
        deadline = time.monotonic() + JOB_POLL_SECONDS
        final = None
        while time.monotonic() < deadline:
            s2, j = api(base, token, "GET", f"/job/{job_id}")
            final = j.get("status") if s2 == 200 else None
            if final in ("succeed", "failed", "cancelled"):
                break
            time.sleep(JOB_POLL_INTERVAL)
        if final != "succeed":
            print(f"  {name}: ingest ended {final}")
            return False

        # Batch A: a successful ingest AUTO-REGISTERS the table (with live
        # schema, row_count, snapshot_id) — our manual registration is
        # only the fallback for stacks predating that
        status, body = api(base, token, "GET", f"/table/{DATABASE}/{name}")
        if status == 200:
            print(f"  {name}: auto-registered (row_count={body.get('row_count')}) — done")
            return True

        cols = duckdb_columns(base, token, name)

    if not cols:
        print(f"  {name}: no columns to register — ingest failed?")
        return False
    status, _ = api(base, token, "POST", "/table",
                    {"name": name, "database": DATABASE, "columns": cols})
    if status != 201:
        print(f"  {name}: registration failed {status}")
        return False

    rows = query_one(base, token, f"SELECT count(*) FROM {DATABASE}.{name}")
    api(base, token, "PUT", f"/table/{DATABASE}/{name}", {"row_count": rows[0][0]})
    print(f"  {name}: registered ({len(cols)} cols, {rows[0][0]} rows)")
    return True


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--base-url", default=DEFAULT_BASE_URL)
    ap.add_argument("--token", default=DEFAULT_TOKEN)
    args = ap.parse_args()

    status, body = api(args.base_url, args.token, "GET", "/health")
    if status != 200:
        sys.exit(f"stack not healthy at {args.base_url}: {status} {body}")

    dataset = company_dataset(random.Random(42))  # deterministic company
    print(f"seeding lake at {args.base_url} — debt-collection agency, "
          f"{sum(t.num_rows for _, t in dataset)} rows across {len(dataset)} tables")

    ok = all(seed_table(args.base_url, args.token, name, table)
             for name, table in dataset)
    print("done" if ok else "FAILED — see above")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
