<!-- Single-sourced: this file generates docs/architecture.html via scripts/render_docs.py.
     Raw HTML blocks (diagrams, cards, infrastructure rows, validation cards, reading
     list) were ported from the hand page during two-way reconciliation 2026-12-19 —
     they pass through the renderer verbatim. Edit HERE, never in docs/. -->
# 01 — Architecture

<div class="diagram">
  <p class="diagram-title">System architecture — Phoenix Lake</p>
  <svg viewBox="0 0 800 380" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <linearGradient id="phoenixGrad" x1="0%" y1="0%" x2="100%" y2="100%">
        <stop offset="0%" style="stop-color:#7c3aed;stop-opacity:1" />
        <stop offset="100%" style="stop-color:#a78bfa;stop-opacity:1" />
      </linearGradient>
      <linearGradient id="duckdbGrad" x1="0%" y1="0%" x2="100%" y2="100%">
        <stop offset="0%" style="stop-color:#1d4ed8;stop-opacity:1" />
        <stop offset="100%" style="stop-color:#3b82f6;stop-opacity:1" />
      </linearGradient>
      <linearGradient id="postgresGrad" x1="0%" y1="0%" x2="100%" y2="100%">
        <stop offset="0%" style="stop-color:#be185d;stop-opacity:1" />
        <stop offset="100%" style="stop-color:#ec4899;stop-opacity:1" />
      </linearGradient>
      <linearGradient id="s3Grad" x1="0%" y1="0%" x2="100%" y2="100%">
        <stop offset="0%" style="stop-color:#065f46;stop-opacity:1" />
        <stop offset="100%" style="stop-color:#10b981;stop-opacity:1" />
      </linearGradient>
      <marker id="arrowhead" markerWidth="10" markerHeight="7" refX="9" refY="3.5" orient="auto">
        <polygon points="0 0, 10 3.5, 0 7" fill="#64748b"/>
      </marker>
    </defs>
    
    <!-- Control Plane Box -->
    <rect x="20" y="20" width="350" height="120" rx="8" fill="#f5f3ff" stroke="#c4b5fd" stroke-width="1" stroke-dasharray="4,4"/>
    <text x="30" y="38" font-size="10" fill="#7c3aed" font-weight="600">CONTROL PLANE</text>
    
    <!-- Phoenix -->
    <rect x="40" y="48" width="150" height="76" rx="8" fill="url(#phoenixGrad)"/>
    <text x="115" y="72" font-size="13" fill="white" font-weight="600" text-anchor="middle">Phoenix</text>
    <text x="115" y="90" font-size="9" fill="rgba(255,255,255,0.8)" text-anchor="middle">API · LiveView · Oban</text>
    <text x="115" y="104" font-size="9" fill="rgba(255,255,255,0.7)" text-anchor="middle">HTTP · WebSocket · Auth</text>
    
    <!-- Postgres -->
    <rect x="210" y="48" width="140" height="76" rx="8" fill="url(#postgresGrad)"/>
    <text x="280" y="72" font-size="13" fill="white" font-weight="600" text-anchor="middle">Postgres</text>
    <text x="280" y="90" font-size="9" fill="rgba(255,255,255,0.8)" text-anchor="middle">App metadata</text>
    <text x="280" y="104" font-size="9" fill="rgba(255,255,255,0.7)" text-anchor="middle">3 DuckLake catalogs</text>
    
    <!-- Data Plane Box -->
    <rect x="430" y="20" width="350" height="120" rx="8" fill="#eff6ff" stroke="#93c5fd" stroke-width="1" stroke-dasharray="4,4"/>
    <text x="440" y="38" font-size="10" fill="#1d4ed8" font-weight="600">DATA PLANE</text>
    
    <!-- DuckDB -->
    <rect x="450" y="48" width="150" height="76" rx="8" fill="url(#duckdbGrad)"/>
    <text x="525" y="72" font-size="13" fill="white" font-weight="600" text-anchor="middle">DuckDB</text>
    <text x="525" y="90" font-size="9" fill="rgba(255,255,255,0.8)" text-anchor="middle">Query · Ingest · Transform</text>
    <text x="525" y="104" font-size="9" fill="rgba(255,255,255,0.7)" text-anchor="middle">Long-running service</text>
    
    <!-- S3 -->
    <rect x="620" y="48" width="140" height="76" rx="8" fill="url(#s3Grad)"/>
    <text x="690" y="72" font-size="13" fill="white" font-weight="600" text-anchor="middle">S3</text>
    <text x="690" y="90" font-size="9" fill="rgba(255,255,255,0.8)" text-anchor="middle">Staging → Landing</text>
    <text x="690" y="104" font-size="9" fill="rgba(255,255,255,0.7)" text-anchor="middle">Refining · Reporting</text>
    
    <!-- Arrows -->
    <path d="M 115 124 L 115 165 L 525 165 L 525 124" stroke="#64748b" stroke-width="1.5" fill="none" marker-end="url(#arrowhead)"/>
    <text x="320" y="158" font-size="9" fill="#64748b" text-anchor="middle">queries · ingestion jobs</text>
    
    <path d="M 525 124 L 525 145 L 690 145 L 690 124" stroke="#64748b" stroke-width="1.5" fill="none" marker-end="url(#arrowhead)"/>
    
    <path d="M 525 124 L 525 185 L 280 185 L 280 124" stroke="#64748b" stroke-width="1.5" fill="none" marker-end="url(#arrowhead)"/>
    <text x="402" y="178" font-size="9" fill="#64748b" text-anchor="middle">publish snapshots</text>
    
    <!-- Invariant callout -->
    <rect x="20" y="210" width="760" height="150" rx="8" fill="#f0fdf4" stroke="#22c55e" stroke-width="2"/>
    <rect x="20" y="210" width="130" height="20" rx="4" fill="#22c55e"/>
    <text x="85" y="224" font-size="10" fill="white" font-weight="700" text-anchor="middle">INVARIANT</text>
    <text x="40" y="252" font-size="12" fill="#166534" font-weight="600">Every write follows the same path:</text>
    <text x="40" y="278" font-size="12" fill="#166534">1. Write immutable Parquet to S3</text>
    <text x="280" y="278" font-size="16" fill="#22c55e" font-weight="bold">→</text>
    <text x="310" y="278" font-size="12" fill="#166534">2. Publish via Postgres transaction</text>
    <text x="40" y="300" font-size="12" fill="#166534">3. Readers see consistent snapshot — never a partial write</text>
    <line x1="40" y1="315" x2="760" y2="315" stroke="#86efac" stroke-width="1"/>
    <text x="40" y="340" font-size="11" fill="#15803d" font-weight="500">Concurrency: one writer per table, unlimited readers — enforced by control plane</text>
  </svg>
</div>

<div class="card-grid">
  <div class="card"><p class="card-title"><span class="component-badge badge-phoenix">🔮 Phoenix</span></p><p class="card-desc">API · LiveView · Oban · Auth. The control plane — long-lived workflows, concurrency, real-time UI, orchestration.</p></div>
  <div class="card"><p class="card-title"><span class="component-badge badge-duckdb">🦆 DuckDB service</span></p><p class="card-desc">Query execution · data ingestion · dbt transformation · Parquet management. The data plane — columnar scans, joins, aggregations.</p></div>
  <div class="card"><p class="card-title"><span class="component-badge badge-postgres">🐘 Postgres</span></p><p class="card-desc">App metadata + three DuckLake catalogs (landing, refining, reporting). One database — transactions, snapshots, file lists, Oban jobs.</p></div>
  <div class="card"><p class="card-title"><span class="component-badge badge-s3">🪣 S3</span></p><p class="card-desc">A plain S3 prefix (staging) for incoming files, plus three enforced DuckLake catalogs (landing, refining, reporting). Immutable Parquet; no authoritative metadata.</p></div>
</div>

## Two planes

The system separates a **control plane** from a **data plane**.

The control plane is Elixir. It owns everything that is concurrent, long-lived,
or user-facing: HTTP and the UI, authentication, the job scheduler, and the
record of what work exists and what state it is in. It holds almost no data — it
holds *decisions about* data.

The data plane is DuckDB. It owns everything that is CPU- and memory-heavy:
scanning Parquet, joining, aggregating, and writing new Parquet files. It runs
as a long-running DuckDB service (a Rust/Axum process) that Phoenix and its
Oban workers call over HTTP.

Postgres sits underneath both planes as the shared source of truth, and S3 holds
the bytes.

<div class="diagram">
  <p class="diagram-title">Control plane vs. data plane — Phoenix Lake</p>
  <svg viewBox="0 0 800 200" xmlns="http://www.w3.org/2000/svg">
    <!-- Control Plane -->
    <rect x="20" y="20" width="360" height="160" rx="10" fill="#f5f3ff" stroke="#c4b5fd" stroke-width="2"/>
    <text x="200" y="50" font-size="14" fill="#7c3aed" font-weight="700" text-anchor="middle">CONTROL PLANE — Elixir</text>
    
    <text x="40" y="80" font-size="11" fill="#475569">• HTTP/WebSocket termination</text>
    <text x="40" y="100" font-size="11" fill="#475569">• Authentication & authorization</text>
    <text x="40" y="120" font-size="11" fill="#475569">• Job scheduling (Oban)</text>
    <text x="40" y="140" font-size="11" fill="#475569">• Real-time UI (LiveView)</text>
    <text x="40" y="160" font-size="11" fill="#7c3aed" font-weight="600">Holds decisions about data, not data itself</text>
    
    <defs>
      <marker id="arrowRight" markerWidth="10" markerHeight="7" refX="9" refY="3.5" orient="auto">
        <polygon points="0 0, 10 3.5, 0 7" fill="#64748b"/>
      </marker>
      <marker id="arrowLeft" markerWidth="10" markerHeight="7" refX="1" refY="3.5" orient="auto">
        <polygon points="10 0, 0 3.5, 10 7" fill="#64748b"/>
      </marker>
    </defs>
    
    <!-- Arrows -->
    <path d="M 200 180 L 200 195 L 610 195 L 610 180" stroke="#64748b" stroke-width="1.5" fill="none" marker-end="url(#arrowRight)"/>
    <text x="405" y="190" font-size="9" fill="#64748b" text-anchor="middle">jobs</text>
    
    <path d="M 610 180 L 610 205 L 200 205 L 200 180" stroke="#64748b" stroke-width="1.5" fill="none" marker-end="url(#arrowLeft)"/>
    <text x="405" y="215" font-size="9" fill="#64748b" text-anchor="middle">results</text>
    
    <!-- Data Plane -->
    <rect x="440" y="20" width="340" height="160" rx="10" fill="#eff6ff" stroke="#93c5fd" stroke-width="2"/>
    <text x="610" y="50" font-size="14" fill="#1d4ed8" font-weight="700" text-anchor="middle">DATA PLANE — DuckDB</text>
    
    <text x="460" y="80" font-size="11" fill="#475569">• Scan Parquet, join, aggregate</text>
    <text x="460" y="100" font-size="11" fill="#475569">• Write new Parquet files</text>
    <text x="460" y="120" font-size="11" fill="#475569">• Partition pruning</text>
    <text x="460" y="140" font-size="11" fill="#475569">• Long-running service</text>
    <text x="460" y="160" font-size="11" fill="#1d4ed8" font-weight="600">Kept off BEAM — won't degrade web tier</text>
  </svg>
</div>

## Responsibilities by layer

**Phoenix (control plane)**
- Terminates HTTP/WebSocket traffic; serves the API and LiveView UI.
- Authenticates and authorizes every request.
- Enqueues, schedules, and supervises jobs through Oban.
- Reads and writes *app* metadata in Postgres (users, datasets, query history, job state).
- Calls the DuckDB service to run queries and ingestion, and streams results back to the user.

**DuckDB service (data plane)**
- Executes ad-hoc and scheduled SQL against Parquet in S3 via DuckLake.
- Ingests incoming flat files, validating and transforming them to Parquet.
- Builds and refreshes tables via dbt transformations.
- Manages Parquet files: writing new data, and triggering compaction/cleanup.

**Postgres**
- App metadata for the Phoenix side.
- Three DuckLake catalogs (landing, refining, reporting) holding table
  definitions, schema evolution, snapshots, and file lists. Created automatically
  by the platform for every project.

**S3**
- Immutable Parquet data files across three enforced DuckLake catalogs: landing
  (raw), refining (transformed), reporting (materialized). Staging is a plain S3
  prefix managed by the ingestion worker.

## Why each boundary exists

**Why isolate DuckDB from the BEAM.** The BEAM is excellent at concurrency,
messaging, and I/O, and deliberately bad at letting one task monopolise the
machine. A large analytical scan is exactly that kind of task. Embedding DuckDB
directly in the Phoenix node would let one heavy query degrade the scheduler for
every connected user. Running DuckDB as a separate HTTP service keeps the web
tier responsive and lets the two scale on different axes.

**Why Postgres holds the catalogs.** DuckLake stores lakehouse metadata in a SQL
database. Putting the three catalogs (landing, refining, reporting) in the
*same* Postgres as the app metadata means a job that writes new Parquet and the
catalog update that publishes it can happen in one transaction. There is no
separate catalog service to keep consistent, and no window where the files exist
but the catalog doesn't (or vice versa).

**Why S3 is the only data store.** Storage is decoupled from compute. Any number
of DuckDB processes can read the same Parquet concurrently, and storage cost
scales independently of how much compute is running. Three separate DuckLake
catalogs (landing, refining, reporting) keep the layers isolated while sharing
the same bucket and Postgres instance.

## What this design assumes

- The largest query intermediate (hash table, sort buffer, group-by state) fits
  in one machine's RAM. See [07 — Scaling boundaries](07-scaling-boundaries.md).
- Concurrency is bounded and managed by the control plane, not pushed onto a
  single shared DuckDB instance.
- Cross-engine interop (Athena/Trino/Spark reading the same tables) is **not**
  required. DuckLake's catalog is DuckDB-centric today.

## Infrastructure

<div class="spec-rows">
  <div class="spec-row"><div class="spec-label">Compute</div><div class="spec-value">A Phoenix/Elixir cluster (web + Oban workers) and a DuckDB query service. The two scale on independent axes — web concurrency vs. query CPU/RAM.</div></div>
  <div class="spec-row"><div class="spec-label">Postgres</div><div class="spec-value">One managed instance: app metadata (owned by Phoenix) and three DuckLake catalogs — landing, refining, reporting — created automatically for every project.</div></div>
  <div class="spec-row"><div class="spec-label">S3</div><div class="spec-value">A plain S3 prefix (staging) for incoming files, plus three enforced DuckLake catalogs — landing (raw), refining (transformed), reporting (materialized). Users write models; the platform provides the structure.</div></div>
</div>

<div>
<p style="font-size:12px;color:#475569;">Per-environment sizing would follow the repo convention of one config file per environment:</p>
<span class="config-pill">dev</span>
</div><span class="config-pill">prod</span><span class="config-pill">produs</span><span class="config-pill">prodae</span><span class="config-pill">prodbr</span>

## Design validation

Checked against current DuckLake/DuckDB documentation (mid-2026). Core claims hold; three needed nuance.

<div class="info info-green"><strong>Confirmed.</strong> Metadata in a SQL database (Postgres is first-class) with data as Parquet on object storage; catalog-in-SQL drops metadata latency from seconds to milliseconds and removes separate catalog servers; snapshots are cheap transactional rows (millions can coexist); full ACID with snapshot isolation including DDL; and DuckDB's one-writer/many-readers single-process model — which the design works <em>with</em>, not against.</div>

<div class="card-grid">
  <div class="card"><p class="card-title">Multi-writer is coming, not relied on <span class="badge badge-warning">beta</span></p><p class="card-desc">The Quack remote protocol turns DuckDB into a client/server DB with multiple writers, but is beta as of v1.5.2. The design serialises writers in the control plane instead.</p></div>
  <div class="card"><p class="card-title">Interop improving, still behind Iceberg <span class="badge badge-info">WIP</span></p><p class="card-desc">DuckLake 1.0 lists Spark, Trino, DataFusion, Pandas clients and 0.3 added Iceberg interop — but most are work-in-progress and native Athena/Snowflake/BigQuery reads aren't there yet.</p></div>
  <div class="card"><p class="card-title">"No compaction" = metadata, not data <span class="badge badge-success">clarified</span></p><p class="card-desc">Eliminating catalog servers and metadata compaction is real. Data-file compaction (merging small Parquet for scan speed) is still worthwhile and stays a DuckDB-service job.</p></div>
</div>

## Sources & further reading

<div class="related">
  <span class="related-label">Sources &amp; further reading</span>
  <div class="related-grid">
    <a class="related-link" href="https://ducklake.select/2025/05/27/ducklake-01/"><span class="name">DuckLake — SQL as a Lakehouse Format</span><span class="desc">Launch post: metadata in SQL, data in Parquet.</span></a>
    <a class="related-link" href="https://ducklake.select/docs/stable/duckdb/advanced_features/transactions"><span class="name">DuckLake Transactions docs</span><span class="desc">ACID, snapshot isolation, transactional DDL.</span></a>
    <a class="related-link" href="https://motherduck.com/learn/ducklake-guide/"><span class="name">The Essential Guide to DuckLake</span><span class="desc">MotherDuck: catalog DBs, latency, no catalog server.</span></a>
    <a class="related-link" href="https://duckdb.org/docs/current/connect/concurrency"><span class="name">DuckDB Concurrency docs</span><span class="desc">One writer, many readers; single-process model.</span></a>
    <a class="related-link" href="https://github.com/motherduckdb/ducklake-spark"><span class="name">ducklake-spark connector</span><span class="desc">Spark DataSource V2 connector for DuckLake.</span></a>
    <a class="related-link" href="https://github.com/awitten1/trino-ducklake"><span class="name">trino-ducklake connector</span><span class="desc">Work-in-progress Trino connector.</span></a>
    <a class="related-link" href="https://www.pracdata.io/p/is-ducklake-a-step-backward"><span class="name">Is DuckLake a Step Backward?</span><span class="desc">Critical operator perspective on maturity/interop.</span></a>
  </div>
</div>
