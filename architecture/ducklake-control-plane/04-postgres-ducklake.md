<!-- Single-sourced: this file generates docs/postgres.html via scripts/render_docs.py.
     Raw HTML (diagrams incl. two html-only ones, spec-row groups, callouts,
     write-through sync options, reading list) ported from the hand page
     2026-12-19. Edit HERE, never in docs/. -->
# 04 — Postgres & DuckLake catalog

One Postgres instance — **PostgreSQL 16, single instance** — serves two roles:
the application database and the DuckLake catalog. Every project gets three
DuckLake catalogs (landing, refining, reporting). Keeping them together is a
deliberate simplification. (16 is the pinned major version; a single instance is
the locked deployment shape — see [07 — Scaling boundaries](07-scaling-boundaries.md).)

<div class="diagram">
  <p class="diagram-title">One Postgres, two logical concerns</p>
  <svg viewBox="0 0 800 260" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowPg" markerWidth="8" markerHeight="6" refX="4" refY="3" orient="auto">
        <polygon points="0 0, 8 3, 0 6" fill="#64748b"/>
      </marker>
      <marker id="arrowPurple" markerWidth="8" markerHeight="6" refX="4" refY="3" orient="auto">
        <polygon points="0 0, 8 3, 0 6" fill="#7c3aed"/>
      </marker>
      <marker id="arrowBlue" markerWidth="8" markerHeight="6" refX="4" refY="3" orient="auto">
        <polygon points="0 0, 8 3, 0 6" fill="#1d4ed8"/>
      </marker>
      <marker id="arrowGreen" markerWidth="8" markerHeight="6" refX="4" refY="3" orient="auto">
        <polygon points="0 0, 8 3, 0 6" fill="#065f46"/>
      </marker>
    </defs>

    <!-- Postgres box -->
    <rect x="220" y="20" width="360" height="160" rx="10" fill="#fff" stroke="#be185d" stroke-width="2"/>
    <text x="400" y="42" font-size="12" fill="#be185d" text-anchor="middle" font-weight="700">POSTGRES</text>
    <text x="400" y="56" font-size="8" fill="#94a3b8" text-anchor="middle">PostgreSQL 16 · single instance</text>

    <!-- App metadata -->
    <rect x="240" y="70" width="150" height="95" rx="6" fill="#ede9fe" stroke="#7c3aed" stroke-width="1.5"/>
    <text x="315" y="90" font-size="9" fill="#6d28d9" text-anchor="middle" font-weight="600">App Metadata</text>
    <text x="315" y="108" font-size="7" fill="#6d28d9" text-anchor="middle">Users, sessions, roles</text>
    <text x="315" y="122" font-size="7" fill="#6d28d9" text-anchor="middle">Grants, datasets, tables</text>
    <text x="315" y="136" font-size="7" fill="#6d28d9" text-anchor="middle">Query history, results</text>
    <text x="315" y="150" font-size="7" fill="#7c3aed" text-anchor="middle">Oban job rows</text>

    <!-- DuckLake catalog -->
    <rect x="410" y="70" width="150" height="95" rx="6" fill="#dbeafe" stroke="#3b82f6" stroke-width="1.5"/>
    <text x="485" y="90" font-size="9" fill="#1d4ed8" text-anchor="middle" font-weight="600">DuckLake Catalog</text>
    <text x="485" y="108" font-size="7" fill="#1d4ed8" text-anchor="middle">Table definitions + schemas</text>
    <text x="485" y="122" font-size="7" fill="#1d4ed8" text-anchor="middle">Snapshot versions</text>
    <text x="485" y="136" font-size="7" fill="#1d4ed8" text-anchor="middle">Parquet file lists + stats</text>
    <text x="485" y="150" font-size="7" fill="#3b82f6" text-anchor="middle">Partition info for pruning</text>

    <!-- Phoenix (left) -->
    <rect x="20" y="75" width="120" height="45" rx="6" fill="#7c3aed"/>
    <text x="80" y="96" font-size="9" fill="white" text-anchor="middle" font-weight="600">Phoenix</text>
    <text x="80" y="110" font-size="7" fill="rgba(255,255,255,0.7)" text-anchor="middle">reads app metadata</text>

    <!-- Arrow: Phoenix → Postgres -->
    <line x1="140" y1="97" x2="240" y2="97" stroke="#7c3aed" stroke-width="1.5" marker-end="url(#arrowPurple)"/>

    <!-- DuckDB (right) -->
    <rect x="660" y="75" width="120" height="45" rx="6" fill="#1d4ed8"/>
    <text x="720" y="96" font-size="9" fill="white" text-anchor="middle" font-weight="600">DuckDB</text>
    <text x="720" y="110" font-size="7" fill="rgba(255,255,255,0.7)" text-anchor="middle">reads catalog</text>

    <!-- Arrow: DuckDB ← Postgres -->
    <line x1="560" y1="97" x2="660" y2="97" stroke="#1d4ed8" stroke-width="1.5" marker-end="url(#arrowBlue)"/>
    <text x="610" y="90" font-size="7" fill="#1d4ed8" text-anchor="middle">reads</text>

    <!-- Workers (bottom center) -->
    <rect x="280" y="200" width="240" height="28" rx="4" fill="#065f46"/>
    <text x="400" y="218" font-size="8" fill="white" text-anchor="middle">Oban Workers → DuckDB → commits catalog</text>

    <!-- Arrow: Workers → DuckDB -->
    <line x1="400" y1="200" x2="720" y2="120" stroke="#065f46" stroke-width="1" stroke-dasharray="3" marker-end="url(#arrowGreen)"/>

    <!-- Legend -->
    <rect x="20" y="240" width="8" height="8" rx="1" fill="#7c3aed"/>
    <text x="34" y="248" font-size="7" fill="#7c3aed">Phoenix reads app metadata</text>
    <rect x="200" y="240" width="8" height="8" rx="1" fill="#1d4ed8"/>
    <text x="214" y="248" font-size="7" fill="#1d4ed8">DuckDB reads catalog</text>
    <rect x="380" y="240" width="8" height="8" rx="1" fill="#065f46"/>
    <text x="394" y="248" font-size="7" fill="#065f46">Workers commit via DuckDB</text>
  </svg>
</div>

## App metadata

<table style="width:100%;border-collapse:collapse;font-size:13px;">
    <thead>
      <tr style="border-bottom:2px solid #e2e8f0;">
        <th style="text-align:left;padding:8px;color:#64748b;width:30px;">#</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Issue</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Decision</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Why</th>
      </tr>
    </thead>
    <tbody>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#ef4444;">D1</td>
        <td style="padding:8px;">One Postgres vs separate catalog service</td>
        <td style="padding:8px;">One Postgres for both</td>
        <td style="padding:8px;color:#64748b;">Transaction consistency between data and catalog. Fewer components to deploy.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#f59e0b;">D2</td>
        <td style="padding:8px;">DuckLake vs Iceberg catalog</td>
        <td style="padding:8px;">DuckLake</td>
        <td style="padding:8px;color:#64748b;">Native DuckDB integration, simpler setup. Tradeoff: less ecosystem maturity.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#3b82f6;">D3</td>
        <td style="padding:8px;">Three databases vs one with schemas</td>
        <td style="padding:8px;">Three DuckLake databases</td>
        <td style="padding:8px;color:#64748b;">Independent retention, compaction, and access control per layer.</td>
      </tr>
      <tr>
        <td style="padding:8px;font-weight:600;color:#22c55e;">D4</td>
        <td style="padding:8px;">Catalog in SQL vs object-store manifests</td>
        <td style="padding:8px;">SQL (Postgres)</td>
        <td style="padding:8px;color:#64748b;">ACID transactions, point-in-time recovery, familiar tooling.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#ec4899;">D5</td>
        <td style="padding:8px;">Registry sync: polling vs write-through</td>
        <td style="padding:8px;">Write-through, same transaction</td>
        <td style="padding:8px;color:#64748b;">DuckDB service writes to both DuckLake catalog and Phoenix registry in one Postgres transaction. No polling, no events, no eventual consistency.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#f59e0b;">D6</td>
        <td style="padding:8px;">Query cost: extra query vs middleware</td>
        <td style="padding:8px;">Axum middleware in DuckDB service</td>
        <td style="padding:8px;color:#64748b;">Capture timing + DuckDB stats in the Rust execution wrapper. No extra Postgres round-trips. Store in query_history.</td>
      </tr>
    </tbody>
  </table>

<table style="width:100%;border-collapse:collapse;font-size:11px;color:#475569;margin:6px 0;">
        <tr style="background:#f1f5f9;"><th style="text-align:left;padding:4px 6px;">Postgres schema</th><th style="text-align:left;padding:4px 6px;">Catalog</th></tr>
        <tr><td style="padding:4px 6px;"><code>ducklake_landing</code></td><td style="padding:4px 6px;">landing</td></tr>
        <tr><td style="padding:4px 6px;"><code>ducklake_refining</code></td><td style="padding:4px 6px;">refining</td></tr>
        <tr><td style="padding:4px 6px;"><code>ducklake_reporting</code></td><td style="padding:4px 6px;">reporting</td></tr>
      </table>

<div class="info info-green">No overlap with DuckLake catalog. DuckLake manages its own internal tables (snapshots, data_files, etc.) — Phoenix never reads or writes them directly. Clean separation.</div>

The control-plane state described in [02](02-phoenix-app.md). Phoenix owns these
tables; DuckLake's catalog tables (snapshots, data files, …) are managed
internally by the extension and are never read or written by Phoenix — clean
separation, no overlap. This is read and written by Phoenix on every request and
job.

**Users & Auth** (canonical schema in [AUTH_MODULE](../AUTH_MODULE.md))

- `users` — `email` (unique, indexed), `name` (from IdP or admin), `role`
  (admin | editor | viewer), `provider` (google | workos | okta | local),
  `provider_uid` (IdP's unique user ID), `active` (default: true).
- `tokens` — `key_hash` (bcrypt, never plaintext), `key_prefix` (first 8 chars
  for prefix lookup), `name` ("CI pipeline", "dbt runner"), `scopes`
  (["read", "write"]), `expires_at` (default TTL 90 days; nil = no expiry),
  `last_used_at` (updated on each validation), `user_id` → `users`.
- `grants` — `database` ("landing" | "refining" | "reporting" | "*"), `table`
  (table name or "*" for all), `permission` (read | write | admin),
  `user_id` → `users`.

**Dataset & Table registry**

- `datasets` — `name` (unique display name), `description` (optional),
  `database` (landing | refining | reporting), `created_by` → `users`.
- `tables` — `dataset_id` → `datasets`, `table_name` (unique per dataset),
  `schema_json` (jsonb column definitions), `row_count`, `size_bytes`,
  `updated_at`.

**Query & Results metadata**

- `query_history` — `user_id` → `users`, `sql` (submitted SQL), `database`
  (target database), `status` (pending | running | completed | failed),
  `duration_ms`, `row_count`, `started_at`, `completed_at`.
- `query_results` — `query_id` → `query_history`, `result_url` (S3 presigned URL
  to Parquet), `column_types` (jsonb column-type info), `row_count`,
  `size_bytes`. Actual data lives in S3, not Postgres.

**Oban (built-in)**

- `oban_jobs` — `queue` (interactive | ingest | transform | maintenance),
  `state` (available | executing | completed | retryable), `args` (jsonb job
  arguments), `errors` (jsonb error history), `attempts`, `scheduled_at`.
  Managed by the Oban library; unique constraint on `project_id` for the
  transform queue (one dbt run per project at a time — see
  [03](03-duckdb-service.md)).

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">duration_ms</span><span class="spec-val">wall clock</span><span>End - start timestamp. Primary cost metric.</span></div>
    <div class="spec-row"><span class="spec-key">rows_scanned</span><span class="spec-val">I/O</span><span>Total rows read from Parquet files (before filtering).</span></div>
    <div class="spec-row"><span class="spec-key">rows_returned</span><span class="spec-val">output</span><span>Rows in final result set.</span></div>
    <div class="spec-row"><span class="spec-key">bytes_scanned</span><span class="spec-val">I/O</span><span>Bytes read from storage. Direct proxy for S3 cost.</span></div>
    <div class="spec-row"><span class="spec-key">cpu_time_us</span><span class="spec-val">compute</span><span>CPU microseconds. Useful for comparing query efficiency.</span></div>
    <div class="spec-row"><span class="spec-key">memory_peak_bytes</span><span class="spec-val">memory</span><span>Peak memory during execution. Detects OOM risk.</span></div>
  </div>

## DuckLake catalog

DuckLake stores lakehouse metadata in a SQL database (the *catalog database*)
rather than in object-store manifest files. In this design the catalog database
is the same Postgres that holds app metadata. Every project gets three DuckLake
catalogs with a fixed naming convention — landing, refining, reporting — created
automatically by the platform. Each is a separate `ATTACH`:

```sql
-- ⚠ verify exact ATTACH parameters against the current DuckLake (v1.x) syntax.
-- Each catalog stores its metadata in a distinct Postgres schema (METADATA_SCHEMA)
-- so the three catalogs share one Postgres instance without colliding.
ATTACH 'ducklake:postgres:dbname=phoenix_lake' AS landing
  (DATA_PATH 's3://<bucket>/landing/',   METADATA_SCHEMA 'ducklake_landing');
ATTACH 'ducklake:postgres:dbname=phoenix_lake' AS refining
  (DATA_PATH 's3://<bucket>/refining/',  METADATA_SCHEMA 'ducklake_refining');
ATTACH 'ducklake:postgres:dbname=phoenix_lake' AS reporting
  (DATA_PATH 's3://<bucket>/reporting/', METADATA_SCHEMA 'ducklake_reporting');
```

Each catalog holds:

- Table definitions and their schema, including schema-evolution history.
- Snapshots — each a consistent version of a table at a point in time.
- The list of Parquet files (and their statistics) that make up each snapshot.
- Partition information used for pruning.

A query resolves a table to its current snapshot by reading the appropriate
catalog, which tells DuckDB exactly which S3 files to scan.

### Catalog physical schema (proposed — ⚠ verify against DuckLake version)

DuckLake **owns and auto-provisions** its catalog schema — Phoenix never
hand-writes or directly reads/writes the `ducklake_*` catalog tables. When a
catalog is first created, DuckLake materializes its standard set of metadata
tables **inside the configured `METADATA_SCHEMA`** in Postgres. The only DDL
the platform issues against a catalog is the provisioning statement below plus
ordinary lake DDL (`CREATE TABLE`, `INSERT`, `DELETE`, `DROP TABLE`) routed
**through DuckDB**, which in turn updates the catalog tables transactionally.

```sql
-- ⚠ verify exact syntax against the current DuckLake (0.4) docs.
-- CREATE DATA CATALOG provisions the 28 metadata tables inside METADATA_SCHEMA.
-- On subsequent process starts the same catalog is re-opened with ATTACH (above).
CREATE DATA CATALOG 'ducklake:postgres:dbname=phoenix_lake' AS landing
  (DATA_PATH 's3://<bucket>/landing/', METADATA_SCHEMA 'ducklake_landing');
```

**Physical layout in Postgres** — one schema per catalog, each holding the same
standard set of catalog tables (DuckLake 0.4 = 28 tables):

| Postgres schema | Catalog | Holds metadata for |
|-----------------|---------|---------------------|
| `ducklake_landing` | landing | `s3://<bucket>/landing/` tables/snapshots |
| `ducklake_refining` | refining | `s3://<bucket>/refining/` tables/snapshots |
| `ducklake_reporting` | reporting | `s3://<bucket>/reporting/` tables/snapshots |

**Key catalog tables DuckLake creates** (full 28-table spec:
<https://ducklake.select/docs/stable/specification/tables/overview.html>):

- `ducklake_table` / `ducklake_column` — table + column definitions and schema-evolution history.
- `ducklake_snapshot` / `ducklake_snapshot_changes` — one row per table version, with author + commit message.
- `ducklake_data_file` — the Parquet file manifest (path, `record_count`, `file_size_bytes`, partition id) for each snapshot.
- `ducklake_file_column_stats` — per-file min/max/null counts used for pruning.
- `ducklake_partition_info` / `ducklake_file_partition_value` — partition layout for pruning.
- `ducklake_table_stats` — rolled-up table-level row count and size.
- `ducklake_files_scheduled_for_deletion` — files staged for physical removal (the input to the two-phase retention job defined in [§05 — Retention](05-s3-storage.md#retention--mechanism-defaults-and-owner)).

> **Proposed, not yet built.** The catalog schema is owned by the DuckLake
> extension and is whatever DuckLake 0.4 (or the version pinned at build) emits;
> the table list above is the reference shape for the example catalog queries
> elsewhere in these docs, and must be re-verified against the installed
> DuckLake version before any code depends on a specific column name.

> **Terminology — catalog vs database.** In DuckLake, a *catalog* is what you
> `ATTACH` (here `landing`, `refining`, `reporting`) — the attached lake with its
> tables and snapshots. A *catalog database* is the SQL backend that stores that
> metadata (this Postgres). The HTTP API and grant model expose the three catalogs
> under the `database` resource and `database` field name (e.g.
> `database: "landing"`); there, "database" means "a DuckLake catalog," not a
> Postgres database.

### App vs catalog database boundary (proposed)

App metadata and the DuckLake catalog live in the **same logical Postgres
database** (`phoenix_lake`) — one database, not two. Separation is
**schema-qualified**, not database-qualified:

| Postgres schema | Owner | What lives here |
|-----------------|-------|-----------------|
| `public` | Phoenix | `users`, `tokens`, `grants`, `datasets`, `tables`, `query_history`, `query_results`, `oban_jobs` |
| `ducklake_landing` | DuckLake extension (via DuckDB) | landing catalog tables (snapshots, data files, …) |
| `ducklake_refining` | DuckLake extension (via DuckDB) | refining catalog tables |
| `ducklake_reporting` | DuckLake extension (via DuckDB) | reporting catalog tables |

**Role separation (proposed — ⚠ confirm at build time).** Two Postgres roles
enforce the boundary at the DB so a credential leak on one side cannot cross to
the other:

- `phoenix_app` — used only by Phoenix (Ecto). Granted on `public`; **no
  privileges** on the `ducklake_*` schemas. Phoenix never reads or writes the
  catalog tables directly.
- `duckdb_catalog` — used only by the DuckDB service's `postgres` extension when
  it attaches the catalogs. Granted on the three `ducklake_*` schemas; **no
  privileges** on `public`.

**Row-Level Security — deliberately not used.** Authorization is enforced in the
Phoenix application layer (the `grants` table + the role check in
`validate_token`, see [AUTH_MODULE](../AUTH_MODULE.md)), consistent with the
locked "control plane is trusted" model: Phoenix authenticates the caller and
checks grants before issuing any SQL, so every catalog/data access has already
been authorized by the time it reaches the DB. RLS is omitted as a deliberate
simplicity trade-off rather than forgotten; it can be layered in later as
defense-in-depth if a multi-tenant or shared-DB deployment ever needs it.

> **Proposed, not yet built.** The two-role split and the no-RLS posture are the
> reference boundary; the exact role names and grant scripts are finalized when
> the `phoenix_lake` database is provisioned.

### Connection pooling (proposed)

The app database is reached through Phoenix's standard **Ecto + DBConnection +
postgrex** pool, under the `phoenix_app` role. It is a low-TPS metadata workload
(auth + grant checks, dataset/table rows, `query_history`, Oban jobs), so the
pool is small and Oban shares the same repo pool:

| Concern | Default | Why |
|---------|---------|-----|
| Pool size | `DB_POOL_SIZE` (default `10`). Size 10–20 per pod. | Control-plane metadata ops are cheap and bursty; 10–20 covers API + LiveView + Oban from one pod. |
| PgBouncer | **Off by default.** Optional, **transaction mode**, in front of the `phoenix_app` role only. | A single Postgres instance absorbs the control plane at the locked scale. Add PgBouncer only when many Phoenix pods (each holding a 10–20 pool) would exceed Postgres `max_connections`. |
| Prepared statements under PgBouncer | If PgBouncer is enabled, run Ecto with **prepared statements disabled** (`prepare: :unnamed`). | Transaction-mode PgBouncer is incompatible with named prepared statements — Ecto will fail without this. |
| PgBouncer in front of the **catalog** path | **Never.** | The DuckDB→catalog path uses session-level protocol features and is direct-only — see [03 → Postgres connection pooling](03-duckdb-service.md#postgres-connection-pooling-proposed--verify-at-build). |

The DuckDB→catalog pool lives on the `duckdb_catalog` role and is sized in
[03](03-duckdb-service.md#postgres-connection-pooling-proposed--verify-at-build);
the two pools are independent and never share a pooler.

> **Proposed, not yet built.** Pool defaults and the PgBouncer posture are the
> reference configuration; finalize `DB_POOL_SIZE` and Postgres `max_connections`
> against the real pod count and Oban concurrency at scaffold time.

<div class="diagram">
  <p class="diagram-title">Write-then-publish invariant</p>
  <div class="mermaid">
sequenceDiagram
    participant Oban as "Oban Worker (Phoenix)"
    participant LB as Load Balancer
    participant DuckDB as DuckDB Service
    participant Storage as "S3 / Local"
    participant Postgres

    Oban->>LB: 1. submit SQL (COPY INTO, etc.)
    LB->>DuckDB: 2. route to container
    DuckDB->>Storage: 3. write Parquet files
    Storage-->>DuckDB: files persisted

    DuckDB->>Postgres: 4. BEGIN transaction
    DuckDB->>Postgres: 5. insert file refs into catalog
    DuckDB->>Postgres: 6. create new snapshot (version N+1)
    DuckDB->>Postgres: 7. update registry (row_count, size_bytes)
    Postgres-->>DuckDB: COMMIT

    DuckDB-->>LB: 8. success
    LB-->>Oban: 9. job complete
  </div>
</div>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">CREATE TABLE</span><span class="spec-val">DDL</span><span>DuckDB service inserts into datasets + tables registry after DuckLake catalog update.</span></div>
    <div class="spec-row"><span class="spec-key">INSERT / COPY</span><span class="spec-val">DML</span><span>Optionally update tables.row_count and tables.size_bytes after snapshot commit.</span></div>
    <div class="spec-row"><span class="spec-key">DROP TABLE</span><span class="spec-val">DDL</span><span>Soft-delete from registry (set deleted_at). DuckLake catalog handles file cleanup.</span></div>
    <div class="spec-row"><span class="spec-key">ALTER TABLE</span><span class="spec-val">DDL</span><span>Update tables.schema_json with new column definitions.</span></div>
  </div>

<div class="info info-blue">See <a style="color:#3b82f6;" href="s3.html#snapshots-cleanup">Storage — Snapshots &amp; Cleanup</a> for the full lifecycle, retention defaults, and maintenance SQL.</div>

## Why one Postgres

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">Transaction consistency</span><span class="spec-val">ACID</span><span>Catalog update is one Postgres transaction — never orphaned files or phantom snapshots.</span></div>
    <div class="spec-row"><span class="spec-key">No extra service</span><span class="spec-val">−1 component</span><span>No Glue, no standalone metastore to deploy and maintain.</span></div>
    <div class="spec-row"><span class="spec-key">Backup</span><span class="spec-val">pg_dump / PITR</span><span>One backup strategy covers both app metadata and catalog.</span></div>
    <div class="spec-row"><span class="spec-key">Access control</span><span class="spec-val">Postgres roles</span><span>Two roles (<code>phoenix_app</code>, <code>duckdb_catalog</code>) keep app and catalog privileges apart; authorization enforced in-app (no RLS).</span></div>
  </div>

<div class="info info-blue">No separate catalog service to deploy, secure, back up, and keep consistent. Backups, point-in-time recovery, and access control are solved once, for all roles, by Postgres.</div>

The decisive advantage is **transactional consistency between data and catalog**.

When an ingestion or materialization job writes new Parquet to S3 and then
publishes it, the catalog update is an ordinary Postgres transaction. Either the
new snapshot becomes visible or it doesn't — there is never a state where the
files exist but no snapshot references them, or a snapshot references files that
aren't there yet.

Separate catalogs give isolation at the catalog boundary:

- A bad dbt run in one catalog cannot corrupt another.
- Each catalog can have independent snapshot retention and compaction policies.
- Access control is per-catalog: analysts can be granted read on certain
  catalogs while others stay restricted.

It also removes a whole service. There is no separate catalog system (no Glue, no
standalone metastore) to deploy, secure, back up, and keep consistent with the
app. Backups, point-in-time recovery, and access control are solved once, for
all roles, by Postgres.

## Practical separation

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">Landing</span><span class="spec-val">Ingestion worker</span><span>Phoenix reads but doesn't write.</span></div>
    <div class="spec-row"><span class="spec-key">Refining</span><span class="spec-val">dbt / materialization</span><span>Phoenix reads for queries and UI.</span></div>
    <div class="spec-row"><span class="spec-key">Reporting</span><span class="spec-val">Scheduled refresh</span><span>Phoenix reads for dashboards.</span></div>
    <div class="spec-row"><span class="spec-key">App tables</span><span class="spec-val">Phoenix only</span><span>Never touched by DuckDB.</span></div>
  </div>

Though physically one Postgres, the concerns stay logically separate:

- Landing, refining, and reporting are distinct DuckLake catalogs, each with its
  own catalog tables, snapshots, and data path.
- The landing catalog is written only by the ingestion worker; Phoenix reads
  from it but treats it as owned by the data plane.
- The refining and reporting catalogs are written by dbt and materialization
  jobs; Phoenix reads from them for query results and UI display.
- App tables are owned by Phoenix and never touched by DuckDB.

## Write-through sync

<div class="diagram">
  <p class="diagram-title">Write-through sync — same Postgres transaction</p>
  <div class="mermaid">
sequenceDiagram
    participant DuckDB as DuckDB Service
    participant Postgres

    DuckDB->>Postgres: BEGIN transaction
    DuckDB->>Postgres: UPDATE ducklake_catalog (internal)
    DuckDB->>Postgres: INSERT/UPDATE phoenix_registry (app tables)
    Postgres-->>DuckDB: COMMIT

    Note over DuckDB,Postgres: Atomic — both succeed or both fail
  </div>
</div>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">Option A</span><span class="spec-val">Profiler output</span><span>Enable DuckDB's profiler (<code>PRAGMA enable_profiling='json'</code> + <code>PRAGMA profiling_output='...'</code>) to capture a structured plan with timing/row stats per query. <strong>⚠ verify</strong> exactly which fields DuckDB exposes (rows, timing) against the current profiling docs — there is <em>no</em> built-in <code>duckdb_query_metrics()</code> SQL function; bytes_scanned / cpu_time are not all available without the profiler.</span></div>
    <div class="spec-row"><span class="spec-key">Option B</span><span class="spec-val">Result stats</span><span>Read row/column counts from the DuckDB result handle and combine with wall-clock timing captured by the service.</span></div>
    <div class="spec-row"><span class="spec-key">Option C</span><span class="spec-val">Axum middleware</span><span>Wrap query execution with timing + stats collection in Rust. Most control, no extra queries.</span></div>
  </div>

<div class="info info-blue">Same Postgres connection, same transaction. No polling, no events, no eventual consistency. The DuckDB service already connects to Postgres for DuckLake — it writes to both catalog and registry in one atomic commit.</div>

<div class="info info-green">Recommendation: Option C (Axum middleware). The DuckDB service already wraps query execution — add timing + stats capture there. No extra Postgres round-trips. Store in query_history on the same connection.</div>

## The maturity caveat

<div class="info info-yellow">DuckLake's catalog format is young. Third-party connectors are emerging — DuckLake's 1.0 client list includes Spark, Trino, DataFusion, and Pandas, and DuckLake 0.3 added Iceberg read/write interop — but most are work-in-progress. Native reads from Athena, Snowflake, and BigQuery aren't there yet. For broad, production multi-engine interop, Iceberg remains the more mature choice today.</div>

The DuckLake catalog format is young. Third-party connectors are emerging —
DuckLake's 1.0 client list includes Spark, Trino, DataFusion, and Pandas, and
DuckLake 0.3 added Iceberg read/write interop — but most are work-in-progress, and
native reads from Athena, Snowflake, and BigQuery are not there yet. For broad,
production multi-engine interop, Iceberg remains the more mature choice today. If
that interop is a hard requirement, this catalog choice is the wrong one — see
[07 — Scaling boundaries](07-scaling-boundaries.md).

## Sources & further reading

<div class="related">
  <span class="related-label">References</span>
  <div class="related-grid">
    <a href="https://ducklake.select/" class="related-link" target="_blank">
      <span class="name">DuckLake Extension</span>
      <span class="desc">DuckDB catalog-backed table format</span>
    </a>
    <a href="https://www.postgresql.org/docs/16/" class="related-link" target="_blank">
      <span class="name">PostgreSQL 16 Docs</span>
      <span class="desc">Official Postgres documentation</span>
    </a>
    <a href="https://github.com/TRANTANKHOA/phoenix-lake/blob/main/architecture/ducklake-control-plane/04-postgres-ducklake.md" class="related-link" target="_blank">
      <span class="name">Full Design Doc</span>
      <span class="desc">04-postgres-ducklake.md</span>
    </a>
  </div>
</div>
