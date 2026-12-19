<!-- Single-sourced: this file generates docs/index via scripts/render_docs.py.
     The page was the sole source (no prior md), so its structured content
     moved here verbatim as a raw-HTML block during migration 2026-12-19.
     Edit HERE, never in docs/. -->
# Phoenix Lake

<div class="info info-yellow">Design proposal, not a deployed service. It does <strong>not</strong> replace the existing Iceberg + Athena + Glue platform — it targets workloads where the largest query intermediate fits in one machine's RAM and concurrency is bounded.</div>

<div class="stat-grid">
  <div class="stat"><span class="num">4</span><span class="label">Core components</span></div>
  <div class="stat"><span class="num">1</span><span class="label">Plain staging prefix</span></div>
  <div class="stat"><span class="num">3</span><span class="label">Enforced DuckLake catalogs</span></div>
  <div class="stat"><span class="num">0</span><span class="label">Separate catalog servers</span></div>
  <div class="stat"><span class="num">1</span><span class="label">Writer per table</span></div>
</div>

<h2>The shape</h2>
<p class="subtitle">Four components, each aligned to its strength.</p>

<div class="split-grid">
  <a href="phoenix.html" class="split-card" style="text-decoration:none;">
    <div class="head"><span class="component-badge badge-phoenix">🔮 Phoenix</span></div>
    <div class="body">
      <p>API · LiveView · Oban · Auth. The control plane — long-lived workflows, concurrency, real-time UI, orchestration.</p>
    </div>
  </a>
  <a href="duckdb-service.html" class="split-card" style="text-decoration:none;">
    <div class="head"><span class="component-badge badge-duckdb">🦆 DuckDB service</span></div>
    <div class="body">
      <p>Query execution · data ingestion · dbt transformation · Parquet management. The data plane — columnar scans, joins, aggregations.</p>
    </div>
  </a>
  <a href="postgres.html" class="split-card" style="text-decoration:none;">
    <div class="head"><span class="component-badge badge-postgres">🐘 Postgres</span></div>
    <div class="body">
      <p>App metadata + three DuckLake catalogs (landing, refining, reporting). One database — transactions, snapshots, file lists, Oban jobs.</p>
    </div>
  </a>
  <a href="s3.html" class="split-card" style="text-decoration:none;">
    <div class="head"><span class="component-badge badge-s3">🪣 S3</span></div>
    <div class="body">
      <p>A plain S3 prefix (staging) for incoming files, plus three enforced DuckLake catalogs (landing, refining, reporting). Immutable Parquet; no authoritative metadata.</p>
    </div>
  </a>
</div>

<h2>Explore the design</h2>
<div class="card-grid">
  <a href="architecture.html" class="card" style="text-decoration:none;">
    <p class="card-title">System Architecture</p>
    <p class="card-desc">Component diagram, control plane vs data plane, and the write-then-publish invariant.</p>
  </a>
  <a href="data-flows.html" class="card" style="text-decoration:none;">
    <p class="card-title">Data Flows</p>
    <p class="card-desc">Ingestion, query, and transformation flows with step-by-step breakdowns.</p>
  </a>
  <a href="auth.html" class="card" style="text-decoration:none;">
    <p class="card-title">Auth Module</p>
    <p class="card-desc">Token auth + IdP integration (Google, WorkOS, Okta) with dataset-level grants.</p>
  </a>
  <a href="scaling.html" class="card" style="text-decoration:none;">
    <p class="card-title">Scaling</p>
    <p class="card-desc">Auto-scale reads, serialized writes, scaling boundaries, and the honest decision rule.</p>
  </a>
  <a href="dbt.html" class="card" style="text-decoration:none;">
    <p class="card-title">dbt Integration</p>
    <p class="card-desc">Git-synced workflow, user/platform split, and template YAML.</p>
  </a>
  <a href="ui.html" class="card" style="text-decoration:none;">
    <p class="card-title">UI Mockup</p>
    <p class="card-desc">LiveView dashboard mockup — query builder, datasets, jobs, ingestion.</p>
  </a>
  <a href="deployment.html" class="card" style="text-decoration:none;">
    <p class="card-title">Deployment</p>
    <p class="card-desc">Docker Compose, Kubernetes, and AWS deployment modes with environment config.</p>
  </a>
  <a href="glossary.html" class="card" style="text-decoration:none;">
    <p class="card-title">Glossary</p>
    <p class="card-desc">Core concepts and technology choices with pros, cons, and rationale.</p>
  </a>
  <a href="spec.html" class="card" style="text-decoration:none;">
    <p class="card-title">Behavior Specs</p>
    <p class="card-desc">46 Given/When/Then behaviors linked to CI tests — interactive tree with status, type, and aspect views.</p>
  </a>
</div>
