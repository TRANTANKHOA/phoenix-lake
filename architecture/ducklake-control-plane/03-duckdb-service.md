<!-- Single-sourced: this file generates docs/duckdb-service.html via scripts/render_docs.py.
     Raw HTML (9 diagrams incl. html-only ones, stat strip, spec-row groups, failure/env/
     decisions tables, callouts, SQL+JSON snippets, reading list) ported from the hand page
     2026-12-19 in original page order, grouped under the matching md sections.
     Edit HERE, never in docs/. -->
# 03 — DuckDB service

The DuckDB service is the compute engine. It handles all CPU- and memory-heavy
work: queries, ingestion, transformation, and maintenance. Phoenix is the
control plane; Oban is the scheduler; DuckDB is where the work happens.


<div class="stat-grid">
  <div class="stat"><span class="num">1</span><span class="label">DuckDB process</span></div>
  <div class="stat"><span class="num">2</span><span class="label">Paths (read/write)</span></div>
  <div class="stat"><span class="num">0</span><span class="label">Auth in DuckDB</span></div>
  <div class="stat"><span class="num">∞</span><span class="label">Concurrent readers</span></div>
</div>

## Architecture

<div class="diagram">
  <p class="diagram-title">Read scale-out: stateless containers behind a load balancer (default is one container)</p>
  <svg viewBox="0 0 800 340" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowDown" markerWidth="8" markerHeight="6" refX="4" refY="3" orient="auto">
        <polygon points="0 0, 8 3, 0 6" fill="#64748b"/>
      </marker>
      <marker id="arrowPink" markerWidth="8" markerHeight="6" refX="4" refY="3" orient="auto">
        <polygon points="0 0, 8 3, 0 6" fill="#be185d"/>
      </marker>
      <marker id="arrowGreen" markerWidth="8" markerHeight="6" refX="4" refY="3" orient="auto">
        <polygon points="0 0, 8 3, 0 6" fill="#065f46"/>
      </marker>
    </defs>

    <!-- Load Balancer -->
    <rect x="250" y="20" width="300" height="48" rx="8" fill="#64748b"/>
    <text x="400" y="42" font-size="12" fill="white" text-anchor="middle" font-weight="600">Load Balancer</text>
    <text x="400" y="56" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">HTTP · round-robin</text>

    <!-- LB → DuckDB arrows -->
    <line x1="330" y1="70" x2="160" y2="110" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowTopo)"/>
    <line x1="400" y1="70" x2="400" y2="110" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowTopo)"/>
    <line x1="470" y1="70" x2="640" y2="110" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowTopo)"/>

    <!-- DuckDB containers -->
    <rect x="60" y="110" width="200" height="75" rx="8" fill="#1d4ed8" stroke="#1e40af" stroke-width="2"/>
    <text x="160" y="133" font-size="11" fill="white" text-anchor="middle" font-weight="600">DuckDB #1</text>
    <text x="160" y="148" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">Axum + duckdb-rs</text>
    <text x="160" y="163" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">8GB RAM · 4 CPU · stateless</text>
    <text x="160" y="178" font-size="7" fill="rgba(255,255,255,0.5)" text-anchor="middle">HTTP</text>

    <rect x="300" y="110" width="200" height="75" rx="8" fill="#1d4ed8" stroke="#1e40af" stroke-width="2"/>
    <text x="400" y="133" font-size="11" fill="white" text-anchor="middle" font-weight="600">DuckDB #2</text>
    <text x="400" y="148" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">Axum + duckdb-rs</text>
    <text x="400" y="163" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">8GB RAM · 4 CPU · stateless</text>
    <text x="400" y="178" font-size="7" fill="rgba(255,255,255,0.5)" text-anchor="middle">HTTP</text>

    <rect x="540" y="110" width="200" height="75" rx="8" fill="#1d4ed8" stroke="#93c5fd" stroke-width="2" stroke-dasharray="5,3"/>
    <text x="640" y="133" font-size="11" fill="white" text-anchor="middle" font-weight="600">DuckDB #N</text>
    <text x="640" y="148" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">scale on demand</text>
    <text x="640" y="163" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">independent · no shared state</text>
    <text x="640" y="178" font-size="7" fill="rgba(255,255,255,0.5)" text-anchor="middle">HPA / ECS auto-scale</text>

    <!-- Unified bus line -->
    <line x1="60" y1="210" x2="740" y2="210" stroke="#94a3b8" stroke-width="2"/>
    <circle cx="160" cy="210" r="4" fill="#94a3b8"/>
    <circle cx="400" cy="210" r="4" fill="#94a3b8"/>
    <circle cx="640" cy="210" r="4" fill="#94a3b8"/>

    <!-- DuckDB → bus arrows -->
    <line x1="160" y1="185" x2="160" y2="206" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowTopo)"/>
    <line x1="400" y1="185" x2="400" y2="206" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowTopo)"/>
    <line x1="640" y1="185" x2="640" y2="206" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowTopo)"/>

    <!-- Bus → backends -->
    <line x1="200" y1="210" x2="200" y2="245" stroke="#be185d" stroke-width="1.5" marker-end="url(#arrowPG)"/>
    <line x1="600" y1="210" x2="600" y2="245" stroke="#065f46" stroke-width="1.5" marker-end="url(#arrowS3)"/>

    <!-- Postgres -->
    <rect x="80" y="245" width="240" height="55" rx="8" fill="#be185d"/>
    <text x="200" y="268" font-size="11" fill="white" text-anchor="middle" font-weight="600">Postgres</text>
    <text x="200" y="283" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">DuckLake catalogs · snapshots · app metadata</text>

    <!-- S3 -->
    <rect x="480" y="245" width="240" height="55" rx="8" fill="#065f46"/>
    <text x="600" y="268" font-size="11" fill="white" text-anchor="middle" font-weight="600">S3</text>
    <text x="600" y="283" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">Parquet files · immutable · append-only</text>

    <!-- Legend -->
    <line x1="60" y1="322" x2="80" y2="322" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowTopo)"/>
    <text x="86" y="325" font-size="7" fill="#64748b">query path</text>
    <line x1="170" y1="322" x2="190" y2="322" stroke="#be185d" stroke-width="1.5"/>
    <text x="196" y="325" font-size="7" fill="#be185d">catalog</text>
    <line x1="270" y1="322" x2="290" y2="322" stroke="#065f46" stroke-width="1.5"/>
    <text x="296" y="325" font-size="7" fill="#065f46">storage</text>
    <rect x="370" y="319" width="16" height="2" fill="none" stroke="#93c5fd" stroke-width="1.5" stroke-dasharray="5,3"/>
    <text x="390" y="325" font-size="7" fill="#93c5fd">scale on demand</text>
  </svg>
</div>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row">
      <span class="spec-key">Unit</span>
      <span class="spec-val">1 container</span>
      <span>One DuckDB process per container (Axum + DuckDB)</span>
    </div>
    <div class="spec-row">
      <span class="spec-key">Protocol</span>
      <span class="spec-val">HTTP · :8080</span>
      <span>Plain HTTP server (Axum); no Postgres-wire listener, no in-process binding. Phoenix + Oban reach it at <code>http://$&#123;DUCKDB_HOST&#125;:$&#123;DUCKDB_PORT&#125;</code> (port defaults to <code>8080</code>). dbt's custom adapter submits SQL over the same transport.</span>
    </div>
    <div class="spec-row">
      <span class="spec-key">Caller auth</span>
      <span class="spec-val">Shared secret (proposed)</span>
      <span>Port <code>8080</code> is never public — a NetworkPolicy / security group restricts ingress to the Phoenix pods (primary boundary). Every request then carries <code>Authorization: Bearer ${DUCKDB_SERVICE_TOKEN}</code>, compared constant-time (<code>401</code> on failure). The service verifies the caller <em>is</em> the control plane but does <strong>not</strong> re-authorize which tables the end-user may read — it trusts Phoenix's scope (see 02 Auth). Stricter alt: mTLS / service-mesh identity. The service's own IAM task role (RDS read-only + S3) is a separate <em>outbound</em> identity, unrelated to this.</span>
    </div>
    <div class="spec-row">
      <span class="spec-key">State</span>
      <span class="spec-val">Stateless</span>
      <span>No shared memory between containers. All state in Postgres + S3.</span>
    </div>
    <div class="spec-row">
      <span class="spec-key">Reads</span>
      <span class="spec-val">Horizontal</span>
      <span>Add containers behind LB. Each handles independent queries. Scale on CPU &gt; 70%.</span>
    </div>
    <div class="spec-row">
      <span class="spec-key">Writes</span>
      <span class="spec-val">Serialized</span>
      <span>DuckDB service routes writes through single-writer queue per table. Oban prevents duplicate dbt runs.</span>
    </div>
    <div class="spec-row">
      <span class="spec-key">Resources</span>
      <span class="spec-val">8GB RAM, 4 CPU</span>
      <span>Per container. Tunable per workload.</span>
    </div>
    <div class="spec-row">
      <span class="spec-key">Auto-scale</span>
      <span class="spec-val">HPA / ECS</span>
      <span>CPU &gt; 70% → add container. CPU &lt; 30% → remove container.</span>
    </div>
  </div>

```
┌─────────────────────────────────────────────────────────────────┐
│  Phoenix (control plane)                                        │
│  - API, auth, UI                                                │
│  - Routes requests to DuckDB service                            │
│  - Queues jobs in Oban                                          │
└─────────────────────────────────────────────────────────────────┘
                            │
                            ↓
┌─────────────────────────────────────────────────────────────────┐
│  DuckDB Service (compute engine)                                │
│  - Persistent Rust process                                     │
│  - Handles both reads and writes                                │
│  - Connects to Postgres (catalog) and storage (data)           │
│  - Enforces per-query memory/time limits                        │
└─────────────────────────────────────────────────────────────────┘
                            │
            ┌───────────────┼───────────────┐
            ↓               ↓               ↓
┌──────────────┐  ┌──────────────┐  ┌──────────────┐
│  Postgres    │  │  Storage     │  │  Storage     │
│  - Catalogs  │  │  (S3)        │  │  (local)     │
│  - Snapshots │  │  - Parquet   │  │  - Parquet   │
│  - Metadata  │  │  - Staging   │  │  - Staging   │
└──────────────┘  └──────────────┘  └──────────────┘
```

## Storage adapter

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">AWS_ACCESS_KEY_ID</span><span class="spec-val">key</span><span>Access key. Static-key deploys (MinIO, R2, LocalStack); optional on AWS if an IAM task role / instance profile is attached.</span></div>
    <div class="spec-row"><span class="spec-key">AWS_SECRET_ACCESS_KEY</span><span class="spec-val">secret</span><span>Secret key paired with the access key.</span></div>
    <div class="spec-row"><span class="spec-key">AWS_SESSION_TOKEN</span><span class="spec-val">optional</span><span>Temporary-credential token (STS / role chain). Only for short-lived credentials.</span></div>
    <div class="spec-row"><span class="spec-key">AWS_REGION</span><span class="spec-val">region</span><span>Bucket region. Required for AWS S3; harmless on S3-compatible stores that ignore it.</span></div>
    <div class="spec-row"><span class="spec-key">AWS_ENDPOINT_URL_S3</span><span class="spec-val">endpoint</span><span>Custom S3 endpoint — <strong>MinIO, R2, LocalStack, on-prem</strong> (e.g. <code>http://minio:9000</code>). S3-scoped; <code>AWS_ENDPOINT_URL</code> redirects all services.</span></div>
    <div class="spec-row"><span class="spec-key">AWS_ALLOW_HTTP</span><span class="spec-val"><code>"true"</code></span><span>Permit <code>http://</code> (non-TLS) endpoints. <strong>Required for MinIO / LocalStack over plain HTTP</strong>; unset in production (TLS only).</span></div>
    <div class="spec-row"><span class="spec-key">s3_url_style</span><span class="spec-val"><code>path</code></span><span>DuckDB address style (<code>auto</code>|<code>vhost</code>|<code>path</code>). <strong>MinIO requires <code>path</code></strong> (no virtual-host DNS); AWS S3 &amp; R2 work with the default. Set via <code>SET s3_url_style='path';</code> after <code>LOAD httpfs;</code>.</span></div>
  </div>

<div class="diagram">
  <p class="diagram-title">Hot → Warm → Cold</p>
  <svg viewBox="0 0 800 200" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowCache" markerWidth="10" markerHeight="7" refX="9" refY="3.5" orient="auto">
        <polygon points="0 0, 10 3.5, 0 7" fill="#64748b"/>
      </marker>
    </defs>

    <rect x="20" y="20" width="200" height="120" rx="8" fill="#fef3c7" stroke="#f59e0b" stroke-width="2"/>
    <text x="120" y="40" font-size="11" fill="#92400e" font-weight="700" text-anchor="middle">TIER 1 — HOT</text>
    <text x="120" y="55" font-size="9" fill="#92400e" font-weight="500" text-anchor="middle">DuckDB process memory</text>
    <rect x="35" y="65" width="170" height="20" rx="3" fill="#fbbf24"/>
    <text x="120" y="79" font-size="8" fill="#78350f" text-anchor="middle">Catalog metadata</text>
    <rect x="35" y="90" width="170" height="20" rx="3" fill="#fbbf24"/>
    <text x="120" y="104" font-size="8" fill="#78350f" text-anchor="middle">Partition zone maps</text>
    <rect x="35" y="115" width="170" height="20" rx="3" fill="#fbbf24"/>
    <text x="120" y="129" font-size="8" fill="#78350f" text-anchor="middle">Extension state</text>

    <path d="M 120 140 L 120 160 L 310 160 L 310 140" stroke="#64748b" stroke-width="1.5" fill="none" marker-end="url(#arrowCache)"/>
    <text x="215" y="172" font-size="8" fill="#64748b" text-anchor="middle">miss → query catalog</text>

    <rect x="310" y="20" width="200" height="120" rx="8" fill="#fce7f3" stroke="#ec4899" stroke-width="2"/>
    <text x="410" y="40" font-size="11" fill="#9d174d" font-weight="700" text-anchor="middle">TIER 2 — WARM</text>
    <text x="410" y="55" font-size="9" fill="#9d174d" font-weight="500" text-anchor="middle">Postgres</text>
    <rect x="325" y="65" width="170" height="20" rx="3" fill="#f472b6"/>
    <text x="410" y="79" font-size="8" fill="#831843" text-anchor="middle">DuckLake catalogs</text>
    <rect x="325" y="90" width="170" height="20" rx="3" fill="#f472b6"/>
    <text x="410" y="104" font-size="8" fill="#831843" text-anchor="middle">Snapshot versions</text>
    <rect x="325" y="115" width="170" height="20" rx="3" fill="#f472b6"/>
    <text x="410" y="129" font-size="8" fill="#831843" text-anchor="middle">App metadata, job state</text>

    <path d="M 410 140 L 410 160 L 600 160 L 600 140" stroke="#64748b" stroke-width="1.5" fill="none" marker-end="url(#arrowCache)"/>
    <text x="505" y="172" font-size="8" fill="#64748b" text-anchor="middle">file list → scan Parquet</text>

    <rect x="600" y="20" width="180" height="120" rx="8" fill="#d1fae5" stroke="#10b981" stroke-width="2"/>
    <text x="690" y="40" font-size="11" fill="#065f46" font-weight="700" text-anchor="middle">TIER 3 — COLD</text>
    <text x="690" y="55" font-size="9" fill="#065f46" font-weight="500" text-anchor="middle">S3</text>
    <rect x="615" y="65" width="150" height="20" rx="3" fill="#34d399"/>
    <text x="690" y="79" font-size="8" fill="#064e3b" text-anchor="middle">Parquet data files</text>
    <rect x="615" y="90" width="150" height="20" rx="3" fill="#34d399"/>
    <text x="690" y="104" font-size="8" fill="#064e3b" text-anchor="middle">Immutable, append-only</text>
    <rect x="615" y="115" width="150" height="20" rx="3" fill="#34d399"/>
    <text x="690" y="129" font-size="8" fill="#064e3b" text-anchor="middle">HTTP range requests</text>

    <text x="120" y="195" font-size="8" fill="#92400e" font-weight="500" text-anchor="middle">~0ms (in-process)</text>
    <text x="410" y="195" font-size="8" fill="#9d174d" font-weight="500" text-anchor="middle">~1-5ms (network)</text>
    <text x="690" y="195" font-size="8" fill="#065f46" font-weight="500" text-anchor="middle">~10-100ms (network)</text>
  </svg>
</div>

Storage is pluggable. The DuckDB service uses a storage interface — the
implementation is swappable via environment variable. **S3 is the production
default**; local disk and Azure Blob are the alternatives.

| Backend | Config | Role | Use case |
|---------|--------|------|----------|
| S3 | `STORAGE_BACKEND=s3` | default | Production (AWS S3, MinIO, GCS, R2) |
| Local disk | `STORAGE_BACKEND=local` | dev / edge | Dev, edge, single-node deployments |
| Azure Blob | `STORAGE_BACKEND=azure` | Azure | Teams on Azure cloud |

Two env vars drive storage:

- `STORAGE_BACKEND` — selects the adapter: `s3` | `local` | `azure`.
- `STORAGE_PATH` — the location data is written to: an S3 URI/prefix
  (`s3://<bucket>/<prefix>`) for S3-compatible backends, or a local directory
  path for local disk. The adapter resolves paths under `STORAGE_PATH`; DuckDB's
  `httpfs` extension then performs the actual S3 I/O (or direct file reads for
  local disk).

DuckDB's `httpfs` extension handles S3 I/O natively. For local disk, DuckDB
reads Parquet files directly — no extension needed. The adapter pattern is at
the path resolution layer, not the I/O layer.

### S3-compatible credentials &amp; endpoints

When `STORAGE_BACKEND=s3`, DuckDB's `httpfs` extension authenticates and
addresses the object store with the standard AWS SDK environment variables, so
the same bucket env works for AWS S3, MinIO, Cloudflare R2, GCS, and
LocalStack. The service surfaces them; it does not bake credentials in.

| Variable | Purpose | Required for |
|----------|---------|--------------|
| `AWS_ACCESS_KEY_ID` | Access key for the S3 API. | Static-key deployments (MinIO, R2, LocalStack). Optional on AWS if an IAM task role / instance profile is attached. |
| `AWS_SECRET_ACCESS_KEY` | Secret key paired with the access key. | Same as above. |
| `AWS_SESSION_TOKEN` | Temporary-credential token (STS / role chain). | Only when credentials are short-lived. |
| `AWS_REGION` / `AWS_DEFAULT_REGION` | Bucket region. | AWS S3; ignored by some S3-compatible stores but harmless to set. |
| `AWS_ENDPOINT_URL_S3` | Custom S3 endpoint (overrides the AWS default). | **MinIO, R2, LocalStack, on-prem.** e.g. `http://minio:9000`. (`AWS_ENDPOINT_URL` applies to *all* AWS services; `_S3` is the scoped form.) |
| `AWS_ALLOW_HTTP` | Set to `"true"` to permit `http://` (non-TLS) endpoints. | **MinIO / LocalStack over plain HTTP** — DuckDB refuses plaintext endpoints unless this is set. |
| `s3_url_style` | DuckDB address style: `auto` \| `vhost` \| `path`. | **MinIO requires `path`** (`vhost` style assumes `<bucket>.<host>` DNS that MinIO does not serve). Set as a DuckDB `SET s3_url_style='path';` after `LOAD httpfs;`, or via config. |

**Common setup failures (these are what G8 exists to flag):**

- **MinIO path-style.** MinIO does not serve virtual-host-style addresses, so
  `s3_url_style='path'` must be set or bucket addressing fails. AWS S3 and R2
  work with the default `auto`/`vhost`.
- **Plain-HTTP endpoint.** A `http://minio:9000` endpoint is rejected until
  `AWS_ALLOW_HTTP="true"` is set. Production stays on TLS (`https://`) with this
  unset.
- **Endpoint scope.** Use `AWS_ENDPOINT_URL_S3` (S3-scoped), not
  `AWS_ENDPOINT_URL` (all services), unless you intentionally want every AWS
  client redirected.

**Credential source (proposed — confirm at build).** Default: static keys from
the env vars above, read once at service start and passed to DuckDB's `s3_*`
settings. On AWS specifically, prefer the IAM task role / instance profile and
omit the static-key vars — DuckDB's `httpfs` resolves role credentials the same
way the SDK does. Token rotation is the credential source's responsibility
(STS for roles; manual or CI-managed rotation for static keys), not the
service's.

> **Verify against the installed DuckDB version.** `AWS_ENDPOINT_URL_S3` and the
> `s3_url_style` setting are current `httpfs` behavior; re-confirm the exact
> names against the pinned DuckDB version before code depends on them.

## Process model

The DuckDB service is a **long-running process** (not short-lived workers). It:

- Stays alive between requests (warm cache, no cold start)
- Handles multiple concurrent requests (read-only mode)
- Connects to Postgres for catalog metadata
- Reads/writes Parquet on S3

**Concurrency model:**
- Reads: multiple concurrent (DuckDB supports many readers)
- Writes: serialized via Oban (one write job per table at a time)
- The service itself handles both; Oban ensures write serialization

## Read path (queries)

<div class="diagram">
  <p class="diagram-title">Read path — interactive query</p>
  <div class="mermaid">
sequenceDiagram
    participant API
    participant Phoenix
    participant DuckDB
    participant Postgres
    participant S3

    API->>Phoenix: POST /v1/query {"sql": "...", "database": "landing"}
    Phoenix->>Phoenix: authorize + scope to allowed tables
    Phoenix->>DuckDB: execute(sql, database)

    Note over DuckDB,S3: DuckDB internals
    DuckDB->>Postgres: read current snapshot (file list)
    Postgres-->>DuckDB: snapshot + file metadata
    DuckDB->>DuckDB: prune partitions (zone maps)
    DuckDB->>S3: scan needed Parquet files
    S3-->>DuckDB: row groups (HTTP range requests)
    DuckDB->>DuckDB: filter, project, aggregate

    DuckDB-->>Phoenix: stream results
    Phoenix-->>API: 200 OK {"columns": [...], "rows": [...]}
  </div>
</div>

<div class="info info-blue">Interactive queries run synchronously. Expensive queries are routed to Oban jobs — Phoenix returns a job ID, results delivered via PubSub when ready.</div>

```
API request → Phoenix → DuckDB service → Postgres (catalog) → S3 (Parquet) → response
```

1. Phoenix authorizes the request and scopes it to allowed tables
2. Phoenix calls DuckDB service with the SQL query
3. DuckDB reads current snapshot from Postgres catalog
4. DuckDB prunes partitions using zone maps
5. DuckDB scans only needed Parquet files from S3
6. DuckDB streams results back to Phoenix
7. Phoenix forwards to API/LiveView

**Latency optimization:**
- Persistent process = no cold start
- Catalog metadata cached in DuckDB process memory
- Partition zone maps cached for repeated queries
- Connection pool to Postgres and S3

## Write path (ingestion, transformation, compaction)

<div class="diagram">
  <p class="diagram-title">Staging → validation → landing</p>
  <div class="mermaid">
sequenceDiagram
    participant Producer
    participant S3
    participant Oban
    participant DuckDB
    participant Postgres
    participant PubSub

    Producer->>S3: write Parquet files to staging/orders/
    S3-->>Oban: S3 event or cron detects new files

    Oban->>Oban: enqueue ingest job (unique by table)
    Oban->>DuckDB: ingest(table="orders", staging_path="...")

    Note over DuckDB,Postgres: Ingestion worker
    DuckDB->>S3: read staged Parquet files
    DuckDB->>DuckDB: validate schema + row limits
    DuckDB->>DuckDB: register partition keys in catalog
    DuckDB->>S3: promote files to landing/orders/&lt;file_uuid&gt;.parquet
    DuckDB->>Postgres: BEGIN transaction, update catalog, COMMIT

    DuckDB-->>Oban: success
    Oban->>S3: clean up staging files
    Oban->>PubSub: broadcast :ingest_complete
  </div>
</div>

<div class="info info-green">Ingestion is idempotent: UUID in filename + Oban uniqueness + catalog-level dedup. Until the catalog transaction commits, readers see the previous snapshot.</div>

<div class="diagram">
  <p class="diagram-title">How snapshots work</p>
  <div class="mermaid">
sequenceDiagram
    participant Client
    participant Phoenix
    participant DuckDB
    participant Postgres
    participant S3

    Client->>Phoenix: POST /v1/query {"sql": "...", "snapshot": 42}

    Note over DuckDB,S3: Snapshot resolution (time travel)
    DuckDB->>DuckDB: rewrite read as: SELECT * FROM orders AT (VERSION => 42)
    DuckDB->>Postgres: resolve snapshot 42 → catalog metadata (file refs)
    Postgres-->>DuckDB: file references (S3 paths, partition keys, field_ids)
    DuckDB->>S3: read only files referenced by snapshot 42
    S3-->>DuckDB: Parquet data

    DuckDB-->>Client: results from snapshot 42
  </div>
</div>

<div class="info info-green">Time travel uses DuckLake's <code>AT</code> clause, not hand-rolled catalog queries:
<pre style="margin:8px 0 0;background:rgba(0,0,0,0.04);padding:8px;border-radius:4px;">-- read a table as it was at catalog version 42
SELECT * FROM orders AT (VERSION =&gt; 42);
-- or as it was at a point in time
SELECT * FROM orders AT (TIMESTAMP =&gt; now() - INTERVAL '1 week');</pre>
DuckDB resolves the version internally against the Postgres catalog metadata; the application never selects catalog system tables directly. <strong>⚠ verify</strong> the exact <code>AT (VERSION =&gt;)</code> syntax against the current DuckLake docs (https://ducklake.select/docs/stable/duckdb/usage/time_travel.html) before implementation — <code>AT (SNAPSHOT n)</code> is a parse error, only <code>VERSION</code> and <code>TIMESTAMP</code> keys are supported.</div>

<pre style="margin:8px 0 0;background:rgba(0,0,0,0.04);padding:8px;border-radius:4px;">-- read a table as it was at catalog version 42
SELECT * FROM orders AT (VERSION =&gt; 42);
-- or as it was at a point in time
SELECT * FROM orders AT (TIMESTAMP =&gt; now() - INTERVAL '1 week');</pre>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">Current read</span><span class="spec-val">default</span><span>Reads latest committed snapshot</span></div>
    <div class="spec-row"><span class="spec-key">Time travel</span><span class="spec-val">snapshot=N</span><span>Read any historical snapshot by version number</span></div>
    <div class="spec-row"><span class="spec-key">Consistency</span><span class="spec-val">ACID</span><span>Snapshot is immutable once committed — no dirty reads</span></div>
    <div class="spec-row"><span class="spec-key">Isolation</span><span class="spec-val">snapshot</span><span>Readers don't block writers, writers don't block readers</span></div>
  </div>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">Partition apply</span><span class="spec-val">DuckDB</span><span>Reads partition keys from catalog, applies layout when writing Parquet</span></div>
    <div class="spec-row"><span class="spec-key">Partition prune</span><span class="spec-val">DuckDB</span><span>Reads zone maps (min/max stats), skips files that don't match query filters</span></div>
    <div class="spec-row"><span class="spec-key">Schema analysis</span><span class="spec-val">DuckDB</span><span>Analyzes column types and cardinality to suggest partition keys</span></div>
  </div>

<div class="split-grid">
  <div class="split-card">
    <div class="head"><span class="component-badge" style="background:#f59e0b;">Transforms</span></div>
    <div class="body">
      <div class="spec-rows" style="margin:0;">
        <div class="spec-row"><span class="spec-key">identity</span><span class="spec-val">col</span><span>Low-cardinality: region, status</span></div>
        <div class="spec-row"><span class="spec-key">bucket</span><span class="spec-val">bucket(N, col)</span><span>Hash distribution for skew</span></div>
        <div class="spec-row"><span class="spec-key">year</span><span class="spec-val">year(ts)</span><span>Annual</span></div>
        <div class="spec-row"><span class="spec-key">month</span><span class="spec-val">month(ts)</span><span>Monthly (default for facts)</span></div>
        <div class="spec-row"><span class="spec-key">day</span><span class="spec-val">day(ts)</span><span>Daily (100M+ rows/month)</span></div>
        <div class="spec-row"><span class="spec-key">hour</span><span class="spec-val">hour(ts)</span><span>Hourly (1B+ rows/day)</span></div>
      </div>
    </div>
  </div>
  <div class="split-card">
    <div class="head"><span class="component-badge" style="background:#22c55e;">Grain guide</span></div>
    <div class="body">
      <div class="spec-rows" style="margin:0;">
        <div class="spec-row"><span class="spec-key">&lt; 1M rows/mo</span><span class="spec-val">none or monthly</span><span>Small dimensions</span></div>
        <div class="spec-row"><span class="spec-key">1M–100M rows/mo</span><span class="spec-val">monthly</span><span>Standard facts</span></div>
        <div class="spec-row"><span class="spec-key">100M–1B rows/mo</span><span class="spec-val">daily</span><span>High-volume events</span></div>
        <div class="spec-row"><span class="spec-key">1B+ rows/mo</span><span class="spec-val">hourly or bucket</span><span>Streaming, IoT</span></div>
      </div>
    </div>
  </div>
</div>

<div class="spec-rows" style="margin:0;">
        <div class="spec-row"><span class="spec-key">identity</span><span class="spec-val">col</span><span>Low-cardinality: region, status</span></div>
        <div class="spec-row"><span class="spec-key">bucket</span><span class="spec-val">bucket(N, col)</span><span>Hash distribution for skew</span></div>
        <div class="spec-row"><span class="spec-key">year</span><span class="spec-val">year(ts)</span><span>Annual</span></div>
        <div class="spec-row"><span class="spec-key">month</span><span class="spec-val">month(ts)</span><span>Monthly (default for facts)</span></div>
        <div class="spec-row"><span class="spec-key">day</span><span class="spec-val">day(ts)</span><span>Daily (100M+ rows/month)</span></div>
        <div class="spec-row"><span class="spec-key">hour</span><span class="spec-val">hour(ts)</span><span>Hourly (1B+ rows/day)</span></div>
      </div>

<div class="spec-rows" style="margin:0;">
        <div class="spec-row"><span class="spec-key">&lt; 1M rows/mo</span><span class="spec-val">none or monthly</span><span>Small dimensions</span></div>
        <div class="spec-row"><span class="spec-key">1M–100M rows/mo</span><span class="spec-val">monthly</span><span>Standard facts</span></div>
        <div class="spec-row"><span class="spec-key">100M–1B rows/mo</span><span class="spec-val">daily</span><span>High-volume events</span></div>
        <div class="spec-row"><span class="spec-key">1B+ rows/mo</span><span class="spec-val">hourly or bucket</span><span>Streaming, IoT</span></div>
      </div>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">File selection</span><span class="spec-val">DuckDB</span><span>Reads file metadata from catalog, identifies adjacent files to merge</span></div>
    <div class="spec-row"><span class="spec-key">Merge execution</span><span class="spec-val">DuckDB</span><span>Reads Parquet, writes merged files, updates catalog in single transaction</span></div>
    <div class="spec-row"><span class="spec-key">Size optimization</span><span class="spec-val">DuckDB</span><span>Targets 100MB–1GB per file based on file statistics</span></div>
  </div>

<div class="diagram">
  <p class="diagram-title">Before and after compaction</p>
  <div class="mermaid">
sequenceDiagram
    participant Oban
    participant DuckDB
    participant Postgres
    participant S3

    Oban->>DuckDB: compact(database="landing", table="orders")

    Note over DuckDB,S3: Before compaction
    DuckDB->>Postgres: list files for table
    Postgres-->>DuckDB: 50 small files (1MB each)
    DuckDB->>S3: read 50 files
    DuckDB->>DuckDB: merge into 2 larger files
    DuckDB->>S3: write 2 files (25MB each)

    Note over DuckDB,S3: Catalog update
    DuckDB->>Postgres: BEGIN transaction
    DuckDB->>Postgres: remove 50 old file refs, add 2 new refs
    DuckDB->>Postgres: publish new snapshot
    Postgres-->>DuckDB: COMMIT

    DuckDB-->>Oban: success (50 files → 2 files)
  </div>
</div>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">When</span><span class="spec-val">Oban schedule</span><span>Cron or threshold-based (e.g., &gt;100 files)</span></div>
    <div class="spec-row"><span class="spec-key">What</span><span class="spec-val">Merge files</span><span>Adjacent files within same partition</span></div>
    <div class="spec-row"><span class="spec-key">Result</span><span class="spec-val">Same data</span><span>Same rows, fewer files, same snapshots</span></div>
    <div class="spec-row"><span class="spec-key">Safety</span><span class="spec-val">ACID</span><span>Old files removed only after new snapshot commits</span></div>
    <div class="spec-row"><span class="spec-key">Time travel</span><span class="spec-val">Preserved</span><span>Old snapshots still reference old files (until expired)</span></div>
  </div>

<div class="split-grid">
  <div class="split-card">
    <div class="head"><span class="component-badge badge-duckdb">Extensions</span></div>
    <div class="body">
      <div class="spec-rows" style="margin:0;">
        <div class="spec-row"><span class="spec-key">ducklake</span><span class="spec-val">catalog</span><span>DuckLake metadata, snapshots, ACID commits</span></div>
        <div class="spec-row"><span class="spec-key">postgres</span><span class="spec-val">catalog backend</span><span>PostgreSQL as DuckLake catalog store</span></div>
        <div class="spec-row"><span class="spec-key">httpfs</span><span class="spec-val">storage</span><span>S3 access via HTTP range requests</span></div>
        <div class="spec-row"><span class="spec-key">parquet</span><span class="spec-val">format</span><span>Read/write Parquet files</span></div>
      </div>
    </div>
  </div>
  <div class="split-card">
    <div class="head"><span class="component-badge badge-phoenix">Settings</span></div>
    <div class="body">
      <div class="spec-rows" style="margin:0;">
        <div class="spec-row"><span class="spec-key">memory_limit</span><span class="spec-val">6GB</span><span>Process-global cap (~75% of the 8Gi pod); spills to disk on overflow.</span></div>
        <div class="spec-row"><span class="spec-key">threads</span><span class="spec-val">CPU count</span><span>Parallel scan + query execution</span></div>
        <div class="spec-row"><span class="spec-key">access_mode</span><span class="spec-val">READ_ONLY</span><span>Read connection: no writes allowed</span></div>
        <div class="spec-row"><span class="spec-key">enable_progress_bar</span><span class="spec-val">false</span><span>Disabled in production</span></div>
      </div>
    </div>
  </div>
</div>

```
Oban job → DuckDB service → Postgres (catalog) → S3 (Parquet) → done
```

1. Oban picks a job from the queue
2. Oban calls DuckDB service with the write operation
3. DuckDB executes the operation (ingest, dbt run, compact, etc.)
4. DuckDB writes Parquet to S3
5. DuckDB commits catalog update in Postgres
6. Oban marks job complete

**Write serialization:**
- Oban queues enforce one write per table at a time
- No two writers can modify the same table simultaneously
- If conflict occurs, DuckLake retries automatically

## Concurrency handling

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">Catalog conns / replica</span><span class="spec-val">few per catalog</span><span>3 catalogs → low single-digit dozens. Cap so <code>catalogs × conns × replicas</code> stays under Postgres <code>max_connections</code>.</span></div>
    <div class="spec-row"><span class="spec-key">Source</span><span class="spec-val">postgres ext. pool</span><span>Reused across requests on the persistent read connection; not opened per query.</span></div>
    <div class="spec-row"><span class="spec-key">PgBouncer on this path</span><span class="spec-val">no — direct only</span><span>The <code>postgres</code> extension uses session-level protocol features (prepared statements / <code>SET</code>) that transaction-mode PgBouncer breaks; short catalog commits gain nothing from a pooler.</span></div>
  </div>

<table style="width:100%;border-collapse:collapse;font-size:13px;">
    <thead>
      <tr style="border-bottom:2px solid #e2e8f0;">
        <th style="text-align:left;padding:8px;color:#64748b;">Failure</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Detection</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Response</th>
      </tr>
    </thead>
    <tbody>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;">Query timeout</td>
        <td style="padding:8px;">DuckDB statement_timeout</td>
        <td style="padding:8px;">Kill query, return 408, Oban job marked failed</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;">OOM</td>
        <td style="padding:8px;">memory_limit exceeded</td>
        <td style="padding:8px;">DuckDB aborts query, process survives</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;">S3 unavailable</td>
        <td style="padding:8px;">HTTP timeout / 5xx</td>
        <td style="padding:8px;">Retry with backoff (Oban), or 503 to client</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;">Catalog conflict</td>
        <td style="padding:8px;">Postgres serialization error</td>
        <td style="padding:8px;">DuckLake write_retry (up to 3 retries)</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;">Process crash</td>
        <td style="padding:8px;">Health check failure</td>
        <td style="padding:8px;">K8s/ECS restart, warm cache rebuilt from catalog</td>
      </tr>
      <tr>
        <td style="padding:8px;">Bad SQL</td>
        <td style="padding:8px;">DuckDB parse error</td>
        <td style="padding:8px;">Return 400 with error message</td>
      </tr>
    </tbody>
  </table>

<div class="diagram">
  <p class="diagram-title">Concurrency across containers</p>
  <svg viewBox="0 0 800 280" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowThread" markerWidth="8" markerHeight="6" refX="4" refY="3" orient="auto">
        <polygon points="0 0, 8 3, 0 6" fill="#64748b"/>
      </marker>
    </defs>

    <!-- Phoenix container -->
    <rect x="20" y="20" width="240" height="200" rx="10" fill="#fff" stroke="#7c3aed" stroke-width="2"/>
    <text x="140" y="40" font-size="10" fill="#7c3aed" text-anchor="middle" font-weight="700">PHOENIX</text>

    <!-- Oban queue -->
    <rect x="35" y="50" width="210" height="24" rx="4" fill="#ede9fe" stroke="#7c3aed" stroke-width="1"/>
    <text x="140" y="66" font-size="8" fill="#6d28d9" text-anchor="middle" font-weight="600">Oban Queue (limit: 2)</text>

    <!-- Worker 1 -->
    <rect x="35" y="82" width="95" height="50" rx="5" fill="#f0fdf4" stroke="#22c55e" stroke-width="1"/>
    <text x="82" y="100" font-size="8" fill="#166534" text-anchor="middle" font-weight="600">Worker 1</text>
    <text x="82" y="114" font-size="7" fill="#166534" text-anchor="middle">dbt --threads 2</text>
    <text x="82" y="126" font-size="7" fill="#22c55e" text-anchor="middle">models A, B</text>

    <!-- Worker 2 -->
    <rect x="145" y="82" width="100" height="50" rx="5" fill="#f0fdf4" stroke="#22c55e" stroke-width="1"/>
    <text x="195" y="100" font-size="8" fill="#166534" text-anchor="middle" font-weight="600">Worker 2</text>
    <text x="195" y="114" font-size="7" fill="#166534" text-anchor="middle">dbt --threads 2</text>
    <text x="195" y="126" font-size="7" fill="#22c55e" text-anchor="middle">models C, D</text>

    <!-- SQL output -->
    <rect x="35" y="145" width="210" height="22" rx="4" fill="#dbeafe" stroke="#3b82f6" stroke-width="1"/>
    <text x="140" y="160" font-size="7" fill="#1d4ed8" text-anchor="middle">SQL via HTTP</text>

    <!-- Worker count -->
    <text x="140" y="195" font-size="7" fill="#94a3b8" text-anchor="middle">2 concurrent workers</text>
    <text x="140" y="208" font-size="7" fill="#94a3b8" text-anchor="middle">4 models total</text>

    <!-- Arrow Phoenix → LB -->
    <line x1="260" y1="155" x2="320" y2="155" stroke="#64748b" stroke-width="2" marker-end="url(#arrowThread)"/>

    <!-- Load Balancer -->
    <rect x="320" y="135" width="80" height="40" rx="6" fill="#64748b"/>
    <text x="360" y="155" font-size="9" fill="white" text-anchor="middle" font-weight="600">LB</text>
    <text x="360" y="168" font-size="6" fill="rgba(255,255,255,0.7)" text-anchor="middle">round-robin</text>

    <!-- Arrow LB → DuckDB -->
    <line x1="400" y1="155" x2="450" y2="155" stroke="#64748b" stroke-width="2" marker-end="url(#arrowThread)"/>

    <!-- DuckDB container -->
    <rect x="450" y="20" width="330" height="200" rx="10" fill="#fff" stroke="#1d4ed8" stroke-width="2"/>
    <text x="615" y="40" font-size="10" fill="#1d4ed8" text-anchor="middle" font-weight="700">DUCKDB SERVICE</text>

    <!-- Query threads -->
    <rect x="465" y="55" width="70" height="40" rx="5" fill="#dbeafe" stroke="#3b82f6" stroke-width="1"/>
    <text x="500" y="72" font-size="8" fill="#1d4ed8" text-anchor="middle" font-weight="500">Query 1</text>
    <text x="500" y="86" font-size="7" fill="#3b82f6" text-anchor="middle">4 threads</text>

    <rect x="545" y="55" width="70" height="40" rx="5" fill="#dbeafe" stroke="#3b82f6" stroke-width="1"/>
    <text x="580" y="72" font-size="8" fill="#1d4ed8" text-anchor="middle" font-weight="500">Query 2</text>
    <text x="580" y="86" font-size="7" fill="#3b82f6" text-anchor="middle">4 threads</text>

    <rect x="625" y="55" width="70" height="40" rx="5" fill="#dbeafe" stroke="#3b82f6" stroke-width="1"/>
    <text x="660" y="72" font-size="8" fill="#1d4ed8" text-anchor="middle" font-weight="500">Query 3</text>
    <text x="660" y="86" font-size="7" fill="#3b82f6" text-anchor="middle">4 threads</text>

    <rect x="705" y="55" width="60" height="40" rx="5" fill="#dbeafe" stroke="#93c5fd" stroke-width="1" stroke-dasharray="3"/>
    <text x="735" y="72" font-size="8" fill="#1d4ed8" text-anchor="middle" font-weight="500">Query N</text>
    <text x="735" y="86" font-size="7" fill="#3b82f6" text-anchor="middle">scale</text>

    <!-- Morsel note -->
    <rect x="465" y="105" width="300" height="22" rx="4" fill="#f8fafc" stroke="#e2e8f0" stroke-width="1"/>
    <text x="615" y="120" font-size="7" fill="#64748b" text-anchor="middle">Each query: 4 threads × morsel parallelism (I/O-bound)</text>

    <!-- DuckDB stats -->
    <text x="615" y="160" font-size="7" fill="#94a3b8" text-anchor="middle">8GB RAM · 4 CPU · stateless</text>
    <text x="615" y="175" font-size="7" fill="#94a3b8" text-anchor="middle">HTTP</text>
    <text x="615" y="195" font-size="7" fill="#94a3b8" text-anchor="middle">Horizontal scale via HPA/ECS</text>

    <!-- Shared backends (below both containers) -->
    <line x1="400" y1="220" x2="400" y2="240" stroke="#94a3b8" stroke-width="1" stroke-dasharray="3"/>
    <rect x="180" y="232" width="130" height="24" rx="4" fill="#be185d"/>
    <text x="245" y="248" font-size="8" fill="white" text-anchor="middle">Postgres (catalog)</text>
    <rect x="340" y="232" width="130" height="24" rx="4" fill="#065f46"/>
    <text x="405" y="248" font-size="8" fill="white" text-anchor="middle">S3 / Local (Parquet)</text>
    <text x="540" y="248" font-size="7" fill="#94a3b8">← shared by both containers</text>
  </svg>
</div>

<div class="info info-blue">Don't fight thread counts. DuckDB's morsel parallelism is efficient at I/O-bound work (S3 reads). Oversubscription is fine when queries spend most time waiting on network, not CPU.</div>

### Two levels of serialization

Concurrency is enforced at two levels:

| Level | Where | What it prevents |
|-------|-------|-----------------|
| Job-level | Oban queues | Duplicate dbt runs for the same project |
| Query-level | DuckDB service | Concurrent writes to the same table |

### Job-level: Oban unique constraints

Oban queues use per-project uniqueness for dbt transforms:

```elixir
queues: [
  interactive: [limit: 8],
  ingest: [limit: 5, unique: [keys: [:table_name]]],
  transform: [
    limit: 2,
    unique: [
      keys: [:project_id],
      states: [:available, :scheduled, :executing, :retryable],
      replace: [:args]
    ]
  ],
  maintenance: [limit: 2]
]
```

- **`interactive`** — low-latency reads that time out of the synchronous path
  ([02](02-phoenix-app.md#query-routing)); small, fast, high priority.
- **`ingest`** — file promotion and landing writes.
- **`transform`** — dbt model execution. The Oban worker orchestrates (clone,
  generate profiles) and submits model SQL to this DuckDB service over HTTP; the
  service executes it, so runs are CPU/memory-bound **here**, not in the worker.
  The limit is `2` deliberately: 2 concurrent dbt runs × 2 dbt threads = 4
  parallel model executions, matching the single DuckDB service's 4-thread
  budget without oversubscribing it.
- **`maintenance`** — compaction, snapshot expiration, file cleanup.

- **Ingestion jobs**: unique by `table_name` — only one ingest per table at a time
- **Transform jobs**: unique by `project_id` — only one dbt run per project at a time
- `replace: [:args]` — if a job is already waiting or running for this project,
  replace its args with the new push. Latest push always wins.
- A dbt run executes ALL models in the DAG — you can't unique by table because
  the job doesn't know which tables it writes to until it runs

**Git push behavior:**

```
Push 1 → dbt run starts (executing)
Push 2 → job waiting, args replaced with push 2's commit
Push 3 → job waiting, args replaced with push 3's commit
Push 1 finishes → push 3 runs (latest wins)
```

Only one pending job at a time. No jobs are discarded.

### Query-level: DuckDB service write routing

The DuckDB service parses incoming SQL and detects write operations (INSERT,
COPY, CREATE TABLE AS, etc.). Writes are routed through a single-writer queue
per table:

```
SQL → DuckDB service
  ├─ SELECT → any container (concurrent reads)
  └─ INSERT/COPY → single-writer queue per table
       └─ only one write to table X at a time
```

Reads are free. Writes are serialized. Multiple dbt runs can read the same
table concurrently. Only writes need coordination.

### DuckLake retry mechanism

If two writers somehow hit the same table (safety net):

```sql
CALL my_ducklake.set_option('write_retry_count', 3);
CALL my_ducklake.set_option('write_retry_delay_ms', 100);
```

The second writer detects the conflict and retries after a short delay.

### Postgres atomic commit

Catalog updates are Postgres transactions:

```sql
BEGIN;
-- Write Parquet to S3
-- Update catalog (insert snapshot, file references)
COMMIT;
```

Only one transaction commits at a time. Others wait or retry.

## Implementation

<div class="spec-rows" style="margin:0;">
        <div class="spec-row"><span class="spec-key">ducklake</span><span class="spec-val">catalog</span><span>DuckLake metadata, snapshots, ACID commits</span></div>
        <div class="spec-row"><span class="spec-key">postgres</span><span class="spec-val">catalog backend</span><span>PostgreSQL as DuckLake catalog store</span></div>
        <div class="spec-row"><span class="spec-key">httpfs</span><span class="spec-val">storage</span><span>S3 access via HTTP range requests</span></div>
        <div class="spec-row"><span class="spec-key">parquet</span><span class="spec-val">format</span><span>Read/write Parquet files</span></div>
      </div>

<div class="spec-rows" style="margin:0;">
        <div class="spec-row"><span class="spec-key">memory_limit</span><span class="spec-val">6GB</span><span>Process-global cap (~75% of the 8Gi pod); spills to disk on overflow.</span></div>
        <div class="spec-row"><span class="spec-key">threads</span><span class="spec-val">CPU count</span><span>Parallel scan + query execution</span></div>
        <div class="spec-row"><span class="spec-key">access_mode</span><span class="spec-val">READ_ONLY</span><span>Read connection: no writes allowed</span></div>
        <div class="spec-row"><span class="spec-key">enable_progress_bar</span><span class="spec-val">false</span><span>Disabled in production</span></div>
      </div>

### Recommended: Rust service

```rust
// Axum HTTP server + duckdb-rs
use duckdb::Connection;
use axum::{routing::post, Json, Router};

struct DuckDBService {
    read_conn: Connection,   // read-only, persistent
    // Write operations create temporary connections
}

impl DuckDBService {
    fn new() -> Self {
        // Persistent, read-only connection — warm cache across requests. The
        // local file is just DuckDB scratch; the DuckLake catalog is ATTACHed
        // from Postgres and data lives on S3, so durability comes from those,
        // not from this connection being in-memory.
        let conn = Connection::open_with_flags(
            "duckdb_read.db",
            Config::default().access_mode(AccessMode::ReadOnly),
        ).unwrap();
        
        conn.execute("INSTALL ducklake; INSTALL postgres; INSTALL httpfs;", []).unwrap();
        conn.execute("LOAD ducklake; LOAD postgres; LOAD httpfs;", []).unwrap();
        
        Self { read_conn: conn }
    }
    
    fn query(&self, sql: &str) -> Result<Value> {
        // Read path: use persistent read-only connection
        self.read_conn.execute(sql, [])?
    }
    
    fn write(&self, sql: &str) -> Result<Value> {
        // Write path: create temporary connection
        let write_conn = Connection::open_in_memory().unwrap();
        write_conn.execute(sql, [])?
    }
}
```

### Runtime settings

The persistent read connection is opened with these DuckDB settings (PRAGMAs),
sized to the deployment's `8GB RAM / 4 CPU` budget (see [Deployment](#deployment)):

| Setting | Value | Why |
|---------|-------|-----|
| `memory_limit` | 6 GB (default; ~75% of the 8 Gi container) | Process-global cap; leaves off-heap headroom; spills to disk on overflow — see [Per-query vs container memory](#per-query-vs-container-memory-g15). |
| `threads` | CPU count | Parallel scan + query execution (the 4-thread budget the transform limit is sized to). |
| `access_mode` | `READ_ONLY` | The read connection never writes; writes go through temporary connections. |
| `enable_progress_bar` | `false` | Disabled in production. |

`access_mode` is set via `Config::default().access_mode(...)` at open (above);
`memory_limit` and `threads` are the equivalent `PRAGMA memory_limit` /
`PRAGMA threads` on the same connection. The value flows from the
`DUCKDB_MEMORY_LIMIT` env var.

### Per-query vs container memory (G15)

DuckDB's `memory_limit` is a **process-global** cap — the total memory the DuckDB
instance will use across *all* concurrent queries and intermediate results on the
connection, **not** a strict per-query limit. The deployment.html env var label
("Per-query memory limit") is a slight misnomer for this global cap. Two things
must hold so a single query cannot OOM the pod:

1. **The DuckDB cap must sit below the container limit, with headroom.** The read
   replica pod is sized at **8 Gi / 4 CPU** (the canonical budget the diagrams and
   the Deployment section use). `DUCKDB_MEMORY_LIMIT` defaults to **6 GB** (~75% of
   the container), leaving ~2 Gi for the OS, the Rust/Axum service process, and
   DuckDB's own off-heap structures (Parquet read buffers, the cached catalog
   metadata, per-thread stacks). When DuckDB reaches its `memory_limit` it
   **spills to its temp directory on ephemeral disk** rather than allocating
   further — it does not OOM-kill the pod. The pod is only at risk if those
   off-heap structures exhaust the headroom, which is why the ~2 Gi margin exists.

2. **Concurrency bounds how the global budget is shared.** DuckDB has no dedicated
   per-query memory pragma, so the budget is protected structurally: the read pool
   serves interactive reads (bounded fan-out), and the memory-heavy work is dbt
   transforms on the `transform` queue, hard-limited to **2 concurrent** (see
   [Concurrency handling](#concurrency-handling)). Worst case a single query
   claims the full 6 GB before spilling — slow, not fatal.

| Knob | Default | Why |
|------|---------|-----|
| Container memory (`duckdb.memory`) | 8 Gi | Canonical read-replica budget; room for DuckDB + headroom. |
| `DUCKDB_MEMORY_LIMIT` (DuckDB `memory_limit`) | 6 GB (~75% of container) | Process-global cap; ~2 Gi off-heap headroom; spills to disk on overflow. |
| Transform concurrency | 2 | Bounds how many heavy queries share the 6 GB. |
| Temp dir | ephemeral disk (`emptyDir`) | Spill target so overflow degrades to slow, not OOM. |

> **Proposed defaults — confirm at build.** The 8 Gi pod / 6 GB cap split assumes a
> `4 CPU` node; raise both proportionally on larger nodes, keeping the ~25%
> off-heap margin.

> **Target engine: DuckDB v1.5.2** (current as of mid-2026). The Quack
> multi-writer remote protocol exists at this version but is still beta, which
> is why this design serialises writers itself rather than relying on it — see
> [08 — Design validation](08-validation.md).

### Postgres connection pooling (proposed — ⚠ verify at build)

The DuckDB service reaches the DuckLake catalog through DuckDB's `postgres`
extension, which maintains a **small pool of backend Postgres connections per
ATTACHed catalog** and multiplexes the service's concurrent catalog reads across
them. Catalog traffic is metadata-light (snapshot pointers, file references,
partition maps), and DuckDB caches catalog metadata in process memory, so this
pool stays small — it does **not** grow with query fan-out.

**Defaults (proposed):**

| Concern | Default | Why |
|---------|---------|-----|
| Catalog connections per replica | Low — a few per ATTACHed catalog (3 catalogs → low single-digit dozens total). Cap so `catalogs × conn-per-catalog × replicas` stays under Postgres `max_connections`. | Metadata-only traffic; in-process caching means few live catalog round-trips. |
| Connection source | DuckDB `postgres` extension pool (re-used across requests on the persistent connection). | The persistent read connection is warm; catalog connections are pooled inside it, not opened per query. |
| PgBouncer in front of this path | **No.** Direct connection only. | The `postgres` extension uses session-level protocol features (prepared statements / `SET`) that transaction-mode PgBouncer breaks, and catalog transactions are short commits that gain nothing from a pooler. |

The same single Postgres also holds the app database; the Phoenix-side pool
(Ecto/DBConnection) and the multi-pod PgBouncer posture are spec'd in
[04 — App vs catalog database boundary → Connection pooling](04-postgres-ducklake.md#connection-pooling-proposed).

> **Proposed, not yet built.** The exact setting name that caps the `postgres`
> extension's backend pool (e.g. a per-attach connection limit) is whatever the
> installed `postgres` extension version exposes; re-confirm it against the pinned
> DuckDB version before code depends on a specific knob.

## Deployment

<table style="width:100%;border-collapse:collapse;font-size:13px;">
    <thead>
      <tr style="border-bottom:2px solid #e2e8f0;">
        <th style="text-align:left;padding:8px;color:#64748b;">Container</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Setting</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Value</th>
        <th style="text-align:left;padding:8px;color:#64748b;">Why</th>
      </tr>
    </thead>
    <tbody>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;">Phoenix</td>
        <td style="padding:8px;">Oban transform limit</td>
        <td style="padding:8px;"><code>2</code></td>
        <td style="padding:8px;color:#64748b;">2 concurrent dbt runs. Workers are stateless.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;">Worker</td>
        <td style="padding:8px;">dbt threads</td>
        <td style="padding:8px;"><code>2</code></td>
        <td style="padding:8px;color:#64748b;">2 models per run submitted to DuckDB service in parallel.</td>
      </tr>
      <tr>
        <td style="padding:8px;">DuckDB</td>
        <td style="padding:8px;">DuckDB threads</td>
        <td style="padding:8px;"><code>4</code></td>
        <td style="padding:8px;color:#64748b;">Full core usage per query. Morsel parallelism handles I/O efficiently.</td>
      </tr>
    </tbody>
  </table>

<div class="diagram">
  <p class="diagram-title">Health check flow</p>
  <div class="mermaid">
sequenceDiagram
    participant K8s as K8s / ECS
    participant Service as DuckDB Service
    participant DuckDB
    participant Postgres
    participant S3

    K8s->>Service: GET /health

    Note over Service,S3: Health checks
    Service->>DuckDB: SELECT 1
    DuckDB-->>Service: ok
    Service->>Postgres: SELECT 1
    Postgres-->>Service: ok
    Service->>S3: HEAD bucket
    S3-->>Service: ok

    Service-->>K8s: 200 OK {"status": "healthy", "checks": {...}}
  </div>
</div>

<pre style="margin:0;white-space:pre-wrap;">{
  "status": "healthy",
  "checks": {
    "duckdb": { "status": "ok", "latency_ms": 1 },
    "postgres": { "status": "ok", "latency_ms": 3 },
    "s3": { "status": "ok", "latency_ms": 12 }
  },
  "uptime_seconds": 86400,
  "memory_mb": 2048
}</pre>

<div class="spec-rows" style="margin:0;">
    <div class="spec-row"><span class="spec-key">Liveness</span><span class="spec-val">/health</span><span>Is the process alive? Restart if failing.</span></div>
    <div class="spec-row"><span class="spec-key">Readiness</span><span class="spec-val">/health/ready</span><span>Can it serve traffic? Remove from LB if failing.</span></div>
    <div class="spec-row"><span class="spec-key">Interval</span><span class="spec-val">10s</span><span>Check every 10 seconds.</span></div>
    <div class="spec-row"><span class="spec-key">Timeout</span><span class="spec-val">5s</span><span>Fail if no response in 5 seconds.</span></div>
    <div class="spec-row"><span class="spec-key">Threshold</span><span class="spec-val">3 failures</span><span>Restart/remove after 3 consecutive failures.</span></div>
  </div>

Single container deployment:

```
┌─────────────────────────────────────────┐
│  DuckDB Service Container               │
│  ┌───────────────────────────────────┐  │
│  │  HTTP server (Axum)               │  │
│  │  DuckDB read connection (warm)    │  │
│  │  DuckDB write connections (temp)  │  │
│  │  Postgres connection pool         │  │
│  │  S3 client                        │  │
│  └───────────────────────────────────┘  │
│  Resources: 8GB RAM, 4 CPU              │
└─────────────────────────────────────────┘
```

**Connectivity (wire protocol, host, port):** The service is a plain HTTP
server (Axum). Phoenix and its Oban workers reach it over HTTP at
`http://${DUCKDB_HOST}:${DUCKDB_PORT}` and nothing else — there is no
Postgres-wire listener and no in-process binding (DuckDB has no native Elixir
NIF). `DUCKDB_HOST` is the service hostname (`localhost` under compose, the
in-cluster service DNS name on Kubernetes) and `DUCKDB_PORT` defaults to
`8080`. The only client is the control plane; this single HTTP transport is the
topology decision recorded under C3.

### Phoenix↔DuckDB inter-service authentication (proposed — ⚠ verify at build)

The service **trusts the control plane for *authorization*** — Phoenix has
already scoped each request to the tables the caller may read before it reaches
DuckDB (see [02 — Auth](02-phoenix-app.md#auth), and "What the service does not
do" below). But trust is not blind: plain HTTP carries no caller identity, so the
service must still verify that *the caller is the control plane*, in two layers:

1. **Network isolation (primary boundary).** Port 8080 is never exposed publicly.
   In production the service is reachable only from the Phoenix pods — a
   Kubernetes `NetworkPolicy` (or ECS security group / compose internal network)
   restricts ingress to the Phoenix service account / security group. Anything
   outside that policy cannot reach the endpoint at all.

2. **Shared-secret caller authentication.** Every request from Phoenix carries a
   pre-shared token in an `Authorization: Bearer ${DUCKDB_SERVICE_TOKEN}` header;
   the service compares it constant-time and rejects with `401` on mismatch or
   absence. The token is a single deployment-scoped secret shared only between
   Phoenix and the DuckDB service — it proves "this request came from the control
   plane" and nothing more. The service does **not** re-authorize the *contents*
   (which tables the end-user may read); it trusts Phoenix's scope.

**Defaults (proposed):**

| Concern | Default | Why |
|---------|---------|-----|
| Transport | Plain HTTP **restricted to the private network** (no public ingress). TLS optional inside the mesh; terminate at the ALB/LB if a request crosses a non-private hop. | Single-tenant to its control plane; network policy is the real boundary, in-mesh TLS is belt-and-suspenders. |
| Caller identity | Shared-secret bearer token (`DUCKDB_SERVICE_TOKEN`), compared constant-time; `401` on failure. | Simplest mechanism that defeats a non-Phoenix caller on a shared network; keeps per-user identity out of the data plane. |
| Stricter alternative | mTLS between Phoenix and the DuckDB service (mutual client+server certs), or a service-mesh workload identity (SPIFFE / Istio). | For deployments where the network is not fully trusted, or where zero long-lived secret-at-rest is required. |
| Data-plane authorization | **Not re-checked** — Phoenix's scope is trusted. | Keeps DuckDB simple; the control plane owns multi-tenant access control once, at the boundary. |

> **The IAM task role is a different identity.** The DuckDB service's own IAM task
> role (deployment.html — "DuckDB: RDS read-only + S3") is its *outbound*
> identity for reaching the Postgres catalog and S3 data. That is unrelated to how
> Phoenix authenticates *to* the service. The two identities are independent: the
> role talks to S3/RDS; the shared secret talks to the control plane.

> **Proposed, not yet built.** A single shared secret is the pragmatic default for
> a private single-tenant link; rotate it through the secret store (not by hand).
> Promote to mTLS where the threat model needs mutual cryptographic identity, and
> re-confirm the chosen mechanism at scaffold time against the deployment target
> (mesh vs. flat network).

**Scaling reads:** The default deployment is a **single container**. For higher
read concurrency or high availability, add containers behind a load balancer —
each is independent (no shared state). Auto-scale based on:

- CPU utilization > 70% → add container
- CPU utilization < 30% → remove container
- P95 query latency > SLA → add container
- Request queue depth > threshold → add container

Kubernetes HPA example:

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
spec:
  minReplicas: 1  # default; set 2+ for high availability
  maxReplicas: 10
  metrics:
  - type: Resource
    resource:
      name: cpu
      target:
        type: Utilization
        averageUtilization: 70
```

ECS example:

```json
{
  "ScalingPolicies": [{
    "PolicyType": "TargetTrackingScaling",
    "TargetTrackingScalingPolicyConfiguration": {
      "TargetValue": 70.0,
      "PredefinedMetricSpecification": {
        "PredefinedMetricType": "ECSServiceAverageCPUUtilization"
      }
    }
  }]
}
```

**Scaling writes:** Writes are serialized at two levels — Oban prevents
duplicate dbt runs (per-project), and the DuckDB service routes writes through
a single-writer queue per table. Adding more DuckDB containers increases read
throughput but not write throughput. Scale writes by:
- Reducing the number of models that write to the same table
- Optimizing write operations (faster Parquet writes, less data)
- Splitting large tables into smaller ones

Write bottleneck is per-table serialization in the DuckDB service, not DuckDB
capacity.

### Read replicas and catalog freshness

When the read pool runs more than one container (see [Scaling reads](#deployment)),
each replica is a fully independent DuckDB service that **read-only ATTACHes the
same DuckLake catalog** stored in Postgres. There is nothing to replicate between
replicas:

- **Catalog is shared, not copied.** All replicas ATTACH the one DuckLake catalog
  in Postgres, so a new snapshot is visible to every replica the moment the
  writer's Postgres transaction commits. Readers get snapshot isolation — a query
  pins the snapshot version it started with.
- **Data is shared.** Parquet lives on S3; every replica scans the same immutable
  files.
- **Cache freshness.** Each replica caches catalog metadata and zone maps in
  process memory. On a configurable refresh interval (or when a query's pinned
  snapshot is older than that interval), the replica re-reads the catalog from
  Postgres. Staleness is bounded by that interval — never by cross-replica
  propagation, because there is none.
- **Writes still serialize.** Replicas only read. All writes go through the
  single-writer queue in one writer-capable instance; replicas never accept writes.

This is why the pool scales reads (stateless containers over a shared catalog and
S3) but not writes.

## What the service does not do

<div class="spec-rows" style="margin:0;">
    <div class="spec-row">
      <span class="spec-key">Phoenix container</span>
      <span class="spec-val">Oban limit: 2</span>
      <span>How many dbt run workers execute concurrently. Workers are stateless — they submit SQL to DuckDB service.</span>
    </div>
    <div class="spec-row">
      <span class="spec-key">dbt (in worker)</span>
      <span class="spec-val">threads: 2</span>
      <span>How many models each worker submits to DuckDB service in parallel.</span>
    </div>
    <div class="spec-row">
      <span class="spec-key">DuckDB service</span>
      <span class="spec-val">threads: 4</span>
      <span>Morsel-Run Parallelism — each query splits across CPU cores inside DuckDB container.</span>
    </div>
  </div>

- No *data-plane* access control — trusts the control plane's authorization
  (which tables an end-user may read is Phoenix's decision, not DuckDB's). It
  does authenticate that the *caller* is the control plane — see
  [Phoenix↔DuckDB inter-service auth](#phoenixduckdb-inter-service-authentication-proposed--verify-at-build).
- No job scheduling — Oban handles queuing, retries, uniqueness
- No API routing — Phoenix handles HTTP, auth, UI
- No long-lived mutable state — state lives in Postgres and S3

## Scaling summary

| Path | Scaling | Trigger | Bottleneck |
|------|---------|---------|------------|
| Reads | Auto (HPA/ECS) | CPU, latency, queue depth | DuckDB CPU/RAM |
| Writes | Manual | Optimize operations, split tables | Per-table serialization in DuckDB service |

Reads scale horizontally (add containers). Writes are serialized per-table
by the DuckDB service — adding more containers doesn't increase write throughput.

## Design Decisions

<div class="diagram">
  <p class="diagram-title">Trust boundary: DuckDB trusts Phoenix completely</p>
  <svg viewBox="0 0 800 160" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowSec" markerWidth="10" markerHeight="7" refX="9" refY="3.5" orient="auto">
        <polygon points="0 0, 10 3.5, 0 7" fill="#64748b"/>
      </marker>
    </defs>

    <!-- Phoenix -->
    <rect x="20" y="30" width="180" height="100" rx="10" fill="#7c3aed" stroke="#5b21b6" stroke-width="2"/>
    <text x="110" y="60" font-size="12" fill="white" text-anchor="middle" font-weight="700">Phoenix</text>
    <text x="110" y="80" font-size="9" fill="rgba(255,255,255,0.8)" text-anchor="middle">Auth + Authorization</text>
    <text x="110" y="95" font-size="9" fill="rgba(255,255,255,0.8)" text-anchor="middle">Scope to allowed tables</text>
    <text x="110" y="115" font-size="9" fill="rgba(255,255,255,0.8)" text-anchor="middle">All auth logic here</text>

    <!-- Arrow -->
    <line x1="200" y1="80" x2="310" y2="80" stroke="#64748b" stroke-width="2" marker-end="url(#arrowSec)"/>
    <rect x="210" y="68" width="90" height="24" rx="4" fill="#fef3c7" stroke="#f59e0b" stroke-width="1"/>
    <text x="255" y="84" font-size="8" fill="#92400e" text-anchor="middle" font-weight="500">trusted boundary</text>

    <!-- DuckDB -->
    <rect x="310" y="30" width="180" height="100" rx="10" fill="#1d4ed8" stroke="#1e40af" stroke-width="2"/>
    <text x="400" y="60" font-size="12" fill="white" text-anchor="middle" font-weight="700">DuckDB</text>
    <text x="400" y="80" font-size="9" fill="rgba(255,255,255,0.8)" text-anchor="middle">No auth</text>
    <text x="400" y="95" font-size="9" fill="rgba(255,255,255,0.8)" text-anchor="middle">No access control</text>
    <text x="400" y="115" font-size="9" fill="rgba(255,255,255,0.8)" text-anchor="middle">Executes what Phoenix sends</text>

    <!-- Arrow -->
    <line x1="490" y1="80" x2="560" y2="80" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowSec)"/>

    <!-- Postgres + S3 -->
    <rect x="560" y="30" width="100" height="45" rx="6" fill="#be185d"/>
    <text x="610" y="58" font-size="9" fill="white" text-anchor="middle">Postgres</text>
    <rect x="560" y="85" width="100" height="45" rx="6" fill="#065f46"/>
    <text x="610" y="113" font-size="9" fill="white" text-anchor="middle">S3</text>

    <!-- No direct access -->
    <line x1="200" y1="130" x2="560" y2="130" stroke="#ef4444" stroke-width="1" stroke-dasharray="4"/>
    <text x="380" y="148" font-size="9" fill="#ef4444" text-anchor="middle">No direct client access to DuckDB, Postgres, or S3</text>
  </svg>
</div>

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
        <td style="padding:8px;">Rust vs Python for DuckDB service</td>
        <td style="padding:8px;">Rust (Axum + duckdb-rs)</td>
        <td style="padding:8px;color:#64748b;">No GIL, lower memory, smaller image. Long-running compute engine favors performance over dev speed.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#ec4899;">D7</td>
        <td style="padding:8px;">Three-layer threading: Oban × dbt × DuckDB</td>
        <td style="padding:8px;">Oban: 2, dbt threads: 2, DuckDB threads: 4</td>
        <td style="padding:8px;color:#64748b;">Oversubscription is fine — queries are I/O-bound (S3). DuckDB morsel parallelism handles CPU contention efficiently.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#065f46;">D8</td>
        <td style="padding:8px;">Intelligence split: Phoenix (when) vs DuckDB (how)</td>
        <td style="padding:8px;">Phoenix schedules, DuckDB executes</td>
        <td style="padding:8px;color:#64748b;">Phoenix decides when to compact/partition (cron, thresholds). DuckDB decides how (file selection, merge strategy, size optimization).</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#f59e0b;">D2</td>
        <td style="padding:8px;">Write serialization: two-level model</td>
        <td style="padding:8px;">Oban (per-project, replace args) + DuckDB service (per-table)</td>
        <td style="padding:8px;color:#64748b;">Oban replaces waiting job args on new push (latest wins). DuckDB service parses SQL, routes writes through single-writer queue per table.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#3b82f6;">D3</td>
        <td style="padding:8px;">Read connection: per-request vs persistent</td>
        <td style="padding:8px;">Persistent read-only connection</td>
        <td style="padding:8px;color:#64748b;">Catalog metadata cached in process memory. No re-initialization per query.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#22c55e;">D4</td>
        <td style="padding:8px;">Write connection: shared vs temporary</td>
        <td style="padding:8px;">Temporary per write operation</td>
        <td style="padding:8px;color:#64748b;">No cross-operation state leakage. Clean separation between reads and writes.</td>
      </tr>
      <tr style="border-bottom:1px solid #f1f5f9;">
        <td style="padding:8px;font-weight:600;color:#ec4899;">D5</td>
        <td style="padding:8px;">Partition keys in file paths vs catalog</td>
        <td style="padding:8px;">Catalog metadata only</td>
        <td style="padding:8px;color:#64748b;">Partition layout can evolve without rewriting files. DuckLake handles mapping.</td>
      </tr>
      <tr>
        <td style="padding:8px;font-weight:600;color:#0f172a;">D6</td>
        <td style="padding:8px;">Scaling reads vs writes</td>
        <td style="padding:8px;">Reads: horizontal (HPA). Writes: vertical.</td>
        <td style="padding:8px;color:#64748b;">Reads are stateless containers. Writes bottleneck at Oban serialization, not DuckDB capacity.</td>
      </tr>
    </tbody>
  </table>

| # | Issue | Decision | Why |
|---|-------|----------|-----|
| D1 | Rust vs Python for DuckDB service | Rust (Axum + duckdb-rs) | No GIL, lower memory, smaller image. Long-running compute engine favors performance over dev speed. |
| D2 | Single process vs separate read/write workers | One long-running process handles both | Warm cache, no cold start. Writes serialized by Oban, not by process separation. |
| D3 | Write serialization: two-level model | Oban (per-project, replace args) + DuckDB service (per-table) | Oban replaces waiting job args on new push (latest wins). DuckDB service parses SQL, routes writes through single-writer queue per table. |
| D4 | Read connection: per-request vs persistent | Persistent read-only connection | Catalog metadata cached in process memory. No re-initialization per query. |
| D5 | Write connection: shared vs temporary | Temporary per write operation | No cross-operation state leakage. Clean separation between reads and writes. |
| D6 | Scaling reads vs writes | Reads: horizontal (HPA). Writes: vertical. | Reads are stateless containers. Writes bottleneck at Oban serialization, not DuckDB capacity. |

## Sources & further reading

<div class="related">
  <span class="related-label">References</span>
  <div class="related-grid">
    <a href="https://duckdb.org/docs/" class="related-link" target="_blank">
      <span class="name">DuckDB Docs</span>
      <span class="desc">Official DuckDB documentation</span>
    </a>
    <a href="https://ducklake.select/" class="related-link" target="_blank">
      <span class="name">DuckLake Extension</span>
      <span class="desc">Catalog-backed table format for DuckDB</span>
    </a>
    <a href="https://duckdb.org/docs/extensions/httpfs.html" class="related-link" target="_blank">
      <span class="name">httpfs Extension</span>
      <span class="desc">HTTP/S3 file access for DuckDB</span>
    </a>
    <a href="https://github.com/TRANTANKHOA/phoenix-lake/blob/main/architecture/ducklake-control-plane/03-duckdb-service.md" class="related-link" target="_blank">
      <span class="name">Full Design Doc</span>
      <span class="desc">03-duckdb-service.md — process model, concurrency, deployment</span>
    </a>
  </div>
</div>
