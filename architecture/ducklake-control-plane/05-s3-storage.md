<!-- Single-sourced: this file generates docs/s3.html via scripts/render_docs.py.
     Raw HTML blocks (diagrams, spec tables, callouts, reading list) ported from
     the hand page during two-way reconciliation 2026-12-19; condensed duplicates
     of md prose stayed md-only. Edit HERE, never in docs/. -->
# 05 — S3 storage

The platform enforces a three-layer template. Every project gets three DuckLake
catalogs with a fixed naming convention. Users don't choose the structure —
they choose what to put in it.

```
landing/     →  raw, validated data (source of truth for incoming data)
refining/    →  transformed, enriched, joined (dbt models live here)
reporting/   →  materialized aggregations for consumption
```

Each catalog is auto-created by the platform:

```sql
-- ⚠ verify exact ATTACH parameters against the current DuckLake (v1.x) syntax.
ATTACH 'ducklake:postgres:dbname=phoenix_lake' AS landing
  (DATA_PATH 's3://<bucket>/landing/',   METADATA_SCHEMA 'ducklake_landing');
ATTACH 'ducklake:postgres:dbname=phoenix_lake' AS refining
  (DATA_PATH 's3://<bucket>/refining/',  METADATA_SCHEMA 'ducklake_refining');
ATTACH 'ducklake:postgres:dbname=phoenix_lake' AS reporting
  (DATA_PATH 's3://<bucket>/reporting/', METADATA_SCHEMA 'ducklake_reporting');
```

Staging is not a catalog — it is a plain S3 prefix managed by the ingestion
worker. The flow is: staging → landing (enforced), then landing → refining →
reporting (user-driven via dbt or materialization jobs).

### Landing

Raw but validated data. The ingestion worker promotes files from staging here,
applying partition layout. The DuckLake catalog manages snapshots of this layer.
Readers query landing tables directly for raw analytics. This is the system's
source of truth for incoming data.

### Refining

Transformed and enriched data. dbt models (or DuckDB transformation jobs) read
from landing, apply joins, filters, aggregations, and business logic, and write
results here as new DuckLake tables. Refining tables are catalog-managed and
support the same snapshot semantics as landing.

### Reporting

Materialized aggregations and pre-computed results for dashboards and
downstream consumers. Scheduled Oban jobs or dbt `external` materializations
refresh these tables on a cadence. Reporting tables are catalog-managed;
readers always see the latest published snapshot with no downtime during
refresh.

<div class="diagram">
  <p class="diagram-title">Adapter pattern — storage is interchangeable</p>
  <svg viewBox="0 0 800 220" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowAdapter" markerWidth="8" markerHeight="6" refX="4" refY="3" orient="auto">
        <polygon points="0 0, 8 3, 0 6" fill="#64748b"/>
      </marker>
    </defs>

    <!-- DuckDB -->
    <rect x="20" y="70" width="160" height="80" rx="8" fill="#1d4ed8"/>
    <text x="100" y="100" font-size="12" fill="white" text-anchor="middle" font-weight="600">DuckDB</text>
    <text x="100" y="118" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">reads / writes Parquet</text>
    <text x="100" y="133" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">via httpfs extension</text>

    <!-- Arrow -->
    <line x1="180" y1="110" x2="250" y2="110" stroke="#64748b" stroke-width="2" marker-end="url(#arrowAdapter)"/>

    <!-- Storage Interface -->
    <rect x="250" y="55" width="140" height="110" rx="8" fill="#fff" stroke="#065f46" stroke-width="2"/>
    <text x="320" y="78" font-size="10" fill="#065f46" text-anchor="middle" font-weight="700">STORAGE</text>
    <text x="320" y="78" font-size="10" fill="#065f46" text-anchor="middle" font-weight="700">INTERFACE</text>
    <line x1="265" y1="88" x2="375" y2="88" stroke="#065f46" stroke-width="1"/>
    <text x="320" y="104" font-size="8" fill="#065f46" text-anchor="middle">read(path) → bytes</text>
    <text x="320" y="118" font-size="8" fill="#065f46" text-anchor="middle">write(path, bytes)</text>
    <text x="320" y="132" font-size="8" fill="#065f46" text-anchor="middle">list(prefix) → paths</text>
    <text x="320" y="146" font-size="8" fill="#065f46" text-anchor="middle">delete(path)</text>

    <!-- Arrow to implementations -->
    <line x1="390" y1="80" x2="460" y2="45" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowAdapter)"/>
    <line x1="390" y1="110" x2="460" y2="110" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowAdapter)"/>
    <line x1="390" y1="140" x2="460" y2="175" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowAdapter)"/>

    <!-- S3 -->
    <rect x="460" y="20" width="140" height="50" rx="6" fill="#065f46"/>
    <text x="530" y="42" font-size="10" fill="white" text-anchor="middle" font-weight="600">S3</text>
    <text x="530" y="56" font-size="7" fill="rgba(255,255,255,0.7)" text-anchor="middle">AWS S3 · MinIO · GCS · Azure</text>

    <!-- Local Disk -->
    <rect x="460" y="85" width="140" height="50" rx="6" fill="#475569"/>
    <text x="530" y="107" font-size="10" fill="white" text-anchor="middle" font-weight="600">Local Disk</text>
    <text x="530" y="121" font-size="7" fill="rgba(255,255,255,0.7)" text-anchor="middle">NFS · EBS · local SSD</text>

    <!-- Azure Blob -->
    <rect x="460" y="150" width="140" height="50" rx="6" fill="#3b82f6"/>
    <text x="530" y="172" font-size="10" fill="white" text-anchor="middle" font-weight="600">Azure Blob</text>
    <text x="530" y="186" font-size="7" fill="rgba(255,255,255,0.7)" text-anchor="middle">Azure Blob Storage</text>

    <!-- Config label -->
    <rect x="640" y="85" width="140" height="50" rx="6" fill="#f8fafc" stroke="#e2e8f0" stroke-width="1"/>
    <text x="710" y="107" font-size="9" fill="#64748b" text-anchor="middle" font-weight="600">Config</text>
    <text x="710" y="121" font-size="8" fill="#94a3b8" text-anchor="middle">STORAGE_BACKEND=s3</text>

    <!-- Arrow config → interface -->
    <line x1="640" y1="110" x2="390" y2="110" stroke="#94a3b8" stroke-width="1" stroke-dasharray="4" marker-end="url(#arrowAdapter)"/>

    <!-- Legend -->
    <text x="460" y="215" font-size="7" fill="#64748b">DuckDB's httpfs extension handles S3 I/O. For local disk, DuckDB reads Parquet directly.</text>
  </svg>
</div>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">S3</span><span class="spec-val">default</span><span>AWS S3, MinIO, GCS (S3-compatible), Cloudflare R2. Production default.</span></div>
    <div class="spec-row"><span class="spec-key">Local disk</span><span class="spec-val">dev / edge</span><span>NFS, EBS, local SSD. Fastest for single-node dev or edge deployments.</span></div>
    <div class="spec-row"><span class="spec-key">Azure Blob</span><span class="spec-val">Azure</span><span>Azure Blob Storage. For teams on Azure cloud.</span></div>
    <div class="spec-row"><span class="spec-key">Config</span><span class="spec-val">env var</span><span><code>STORAGE_BACKEND=s3|local|azure</code> + <code>STORAGE_PATH=...</code></span></div>
  </div>

<div class="info info-blue">DuckDB's <code>httpfs</code> extension handles S3 I/O natively. For local disk, DuckDB reads Parquet files directly — no extension needed. The adapter pattern is at the path resolution layer, not the I/O layer.</div>

<div class="diagram">
  <p class="diagram-title">Data flow through storage layers</p>
  <svg viewBox="0 0 800 120" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowS3" markerWidth="10" markerHeight="7" refX="9" refY="3.5" orient="auto">
        <polygon points="0 0, 10 3.5, 0 7" fill="#64748b"/>
      </marker>
    </defs>

    <!-- Staging -->
    <rect x="20" y="30" width="140" height="60" rx="8" fill="#fef3c7" stroke="#f59e0b" stroke-width="2"/>
    <text x="90" y="55" font-size="12" fill="#92400e" font-weight="600" text-anchor="middle">Staging</text>
    <text x="90" y="72" font-size="9" fill="#92400e" text-anchor="middle">Plain prefix</text>

    <!-- Arrow -->
    <line x1="160" y1="60" x2="200" y2="60" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowS3)"/>
    <text x="180" y="52" font-size="8" fill="#64748b" text-anchor="middle">ingest</text>

    <!-- Landing -->
    <rect x="200" y="30" width="140" height="60" rx="8" fill="#dbeafe" stroke="#3b82f6" stroke-width="2"/>
    <text x="270" y="55" font-size="12" fill="#1e40af" font-weight="600" text-anchor="middle">Landing</text>
    <text x="270" y="72" font-size="9" fill="#1e40af" text-anchor="middle">Raw, validated</text>

    <!-- Arrow -->
    <line x1="340" y1="60" x2="380" y2="60" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowS3)"/>
    <text x="360" y="52" font-size="8" fill="#64748b" text-anchor="middle">dbt</text>

    <!-- Refining -->
    <rect x="380" y="30" width="140" height="60" rx="8" fill="#ede9fe" stroke="#8b5cf6" stroke-width="2"/>
    <text x="450" y="55" font-size="12" fill="#6d28d9" font-weight="600" text-anchor="middle">Refining</text>
    <text x="450" y="72" font-size="9" fill="#6d28d9" text-anchor="middle">Transformed</text>

    <!-- Arrow -->
    <line x1="520" y1="60" x2="560" y2="60" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowS3)"/>
    <text x="540" y="52" font-size="8" fill="#64748b" text-anchor="middle">materialize</text>

    <!-- Reporting -->
    <rect x="560" y="30" width="140" height="60" rx="8" fill="#d1fae5" stroke="#10b981" stroke-width="2"/>
    <text x="630" y="55" font-size="12" fill="#065f46" font-weight="600" text-anchor="middle">Reporting</text>
    <text x="630" y="72" font-size="9" fill="#065f46" text-anchor="middle">Aggregations</text>

    <!-- Arrow to consumers -->
    <line x1="700" y1="60" x2="740" y2="60" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowS3)"/>
    <text x="760" y="64" font-size="9" fill="#475569">→ consumers</text>
  </svg>
</div>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">Staging</span><span class="spec-val">landing zone</span><span>Plain prefix. Producers drop files here; ingestion worker reads and promotes. Cleaned up after promotion.</span></div>
    <div class="spec-row"><span class="spec-key">Landing</span><span class="spec-val">raw data</span><span>Raw but validated data. Source of truth for incoming data. Readers query directly for raw analytics.</span></div>
    <div class="spec-row"><span class="spec-key">Refining</span><span class="spec-val">transformed</span><span>dbt models read from landing, apply joins/filters/business logic, write here.</span></div>
    <div class="spec-row"><span class="spec-key">Reporting</span><span class="spec-val">aggregations</span><span>Materialized aggregations for dashboards. Refreshed on schedule.</span></div>
  </div>

## Layout principles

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
        <td style="padding:8px;">S3-only vs pluggable storage</td>
        <td style="padding:8px;">Pluggable via adapter</td>
        <td style="padding:8px;color:#64748b;">Supports S3, local disk, Azure Blob. Same Parquet files work everywhere.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#f59e0b;">D2</td>
        <td style="padding:8px;">Catalog in SQL vs object-store manifests</td>
        <td style="padding:8px;">SQL (Postgres)</td>
        <td style="padding:8px;color:#64748b;">ACID transactions, point-in-time recovery, familiar tooling.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#3b82f6;">D3</td>
        <td style="padding:8px;">Three catalogs vs one with schemas</td>
        <td style="padding:8px;">Three DuckLake catalogs</td>
        <td style="padding:8px;color:#64748b;">Independent retention, compaction, and access control per layer.</td>
      </tr>
      <tr>
        <td style="padding:8px;font-weight:600;color:#22c55e;">D4</td>
        <td style="padding:8px;">File size target</td>
        <td style="padding:8px;">100MB–1GB per file</td>
        <td style="padding:8px;color:#64748b;">Small enough to prune, large enough to scan. Compaction enforces this.</td>
      </tr>
    </tbody>
  </table>

- **Partition by the columns queries filter on** — typically date and a small
  number of high-selectivity dimensions (region, tenant). Good partitioning lets
  DuckDB prune most files before reading any bytes, which is what keeps
  single-node scans fast even over large tables.
- **Right-size files** — aim for files large enough to scan efficiently but small
  enough to parallelise across cores. Many tiny files destroy scan throughput;
  compaction (run by the DuckDB service) exists to fix this.
- **Treat files as immutable** — updates and deletes produce new files and a new
  snapshot rather than mutating existing objects. This is what makes snapshots,
  time travel, and concurrent reads safe.

## Snapshots and cleanup

<table style="width:100%;border-collapse:collapse;font-size:13px;margin-top:8px;">
    <thead>
      <tr style="border-bottom:2px solid #e2e8f0;">
        <th style="text-align:left;padding:6px;color:#64748b;">Catalog</th>
        <th style="text-align:left;padding:6px;color:#64748b;">Snapshot retention</th>
        <th style="text-align:left;padding:6px;color:#64748b;">Rationale</th>
      </tr>
    </thead>
    <tbody>
      <tr style="border-bottom:1px solid #f1f5f9;"><td style="padding:6px;">landing</td><td style="padding:6px;">90 days</td><td style="padding:6px;color:#64748b;">raw source of truth; long recovery window</td></tr>
      <tr style="border-bottom:1px solid #f1f5f9;"><td style="padding:6px;">refining</td><td style="padding:6px;">180 days</td><td style="padding:6px;color:#64748b;">extended window — a bad dbt run stays recoverable</td></tr>
      <tr style="border-bottom:1px solid #f1f5f9;"><td style="padding:6px;">reporting</td><td style="padding:6px;">30 days</td><td style="padding:6px;color:#64748b;">rebuilt on a cadence; short history suffices</td></tr>
    </tbody>
  </table>

- Each published snapshot references a specific set of files. Older snapshots keep
  referencing their older files, enabling time travel and safe concurrent reads
  during a write.
- A retention policy expires old snapshots. Once no live snapshot references a
  file, a cleanup job deletes it from S3 to reclaim storage.
- Cleanup is always catalog-driven: a file is deleted only after the catalog
  confirms nothing points at it.
- Staging files are not catalog-managed; they are cleaned up by the ingestion
  worker after promotion or on a TTL-based sweep.
- Each catalog can have independent retention and compaction policies — landing
  may keep 90 days of snapshots while reporting keeps 30.

### Retention — mechanism, defaults, and owner

Retention is a two-phase DuckLake maintenance job, run per catalog:

1. **Snapshot expiry.** `CALL ducklake_expire_snapshots('<catalog>',
   older_than => now() - INTERVAL '<retention>')` is the only way data is
   physically removed from DuckLake — it drops the time-travel reference to
   snapshots older than the retention window. (Both phases accept
   `dry_run => true` for a pre-flight report.)
2. **File cleanup.** Expiring snapshots does *not* delete files on its own: files
   no longer referenced by any live snapshot are first staged in
   `ducklake_files_scheduled_for_deletion`, then
   `CALL ducklake_cleanup_old_files('<catalog>', older_than => now() - INTERVAL '<grace>')`
   physically deletes them after a grace window so in-flight reads stay safe.

**Owner.** Per the locked topology, Phoenix schedules these as Oban cron jobs on
the `maintenance` queue and submits the SQL over HTTP; the long-running DuckDB
service — which holds the catalog writer handle — executes the `CALL`. Staging
files fall outside this path: the ingestion worker sweeps them on a TTL.

**Defaults (proposed — confirm at build).**

| Catalog | Snapshot retention | Rationale |
|---------|--------------------|-----------|
| landing | 90 days | raw source of truth; long time-travel / recovery window |
| refining | 180 days | extended window — a bad dbt run stays recoverable |
| reporting | 30 days | rebuilt on a cadence; short history suffices |

- **File-cleanup grace:** 7 days after a file is staged for deletion (DuckLake
  recommends "more than a few days"; 7 d exceeds any expected read transaction).
- **Cadence:** daily, in the maintenance window.
- **Config:** `snapshot_retention_days` per catalog plus a global
  `file_cleanup_grace_days`, in config (env-overridable), surfaced in the catalog
  admin UI.

> **Verify against the installed DuckLake version.** The
> `ducklake_expire_snapshots` / `ducklake_cleanup_old_files` table functions and
> the `ducklake_files_scheduled_for_deletion` table are the current DuckLake
> maintenance APIs
> (<https://ducklake.select/docs/stable/duckdb/maintenance/expire_snapshots.html>,
> <https://ducklake.select/docs/stable/duckdb/maintenance/cleanup_old_files.html>);
> re-confirm signatures against the pinned version before code depends on them.

## Why this is cheap and scalable

<div class="info info-green">Storage is cheap and scalable. Data volume grows independently of compute. No coordination overhead between readers — they each read immutable files.</div>

Storage is fully decoupled from compute. Data volume grows on S3 independently of
how much DuckDB compute is running, and many DuckDB processes can read the same
Parquet concurrently with no coordination — they each just read the immutable
files their snapshot names.

## Sources & further reading

<div class="related">
  <span class="related-label">References</span>
  <div class="related-grid">
    <a href="https://ducklake.select/" class="related-link" target="_blank">
      <span class="name">DuckLake Extension</span>
      <span class="desc">DuckDB catalog-backed table format</span>
    </a>
    <a href="https://duckdb.org/docs/extensions/httpfs.html" class="related-link" target="_blank">
      <span class="name">httpfs Extension</span>
      <span class="desc">HTTP/S3 file access for DuckDB</span>
    </a>
    <a href="https://github.com/TRANTANKHOA/phoenix-lake/blob/main/architecture/ducklake-control-plane/05-s3-storage.md" class="related-link" target="_blank">
      <span class="name">Full Design Doc</span>
      <span class="desc">05-s3-storage.md</span>
    </a>
  </div>
</div>
