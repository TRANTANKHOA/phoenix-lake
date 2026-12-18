<!-- Single-sourced: this file generates docs/scaling.html via scripts/render_docs.py.
     Raw HTML blocks below are the hand page's diagram/cards, ported 2026-12-19
     during two-way reconciliation (HTML-only facts merged in; they pass through
     the renderer verbatim). Edit HERE, never in docs/. -->
# 07 — Scaling boundaries

This design is a deliberate bet that one machine is enough for the data plane.
That bet is correct far more often than people assume, but it has real edges.
Knowing where they are is the difference between "elegantly simple" and "painted
into a corner".

<div class="diagram">
  <p class="diagram-title">Scaling model — reads auto-scale, writes are serialized</p>
  <svg viewBox="0 0 800 280" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowScale" markerWidth="10" markerHeight="7" refX="9" refY="3.5" orient="auto">
        <polygon points="0 0, 10 3.5, 0 7" fill="#64748b"/>
      </marker>
    </defs>
    
    <!-- Read path (auto-scale) -->
    <rect x="20" y="20" width="760" height="120" rx="8" fill="#f0fdf4" stroke="#86efac" stroke-width="1"/>
    <text x="30" y="40" font-size="11" fill="#166534" font-weight="600">READS — Auto-scale (HPA/ECS)</text>
    
    <!-- Load Balancer -->
    <rect x="40" y="55" width="100" height="50" rx="6" fill="#166534"/>
    <text x="90" y="76" font-size="10" fill="white" font-weight="500" text-anchor="middle">Load Balancer</text>
    <text x="90" y="92" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">CPU > 70% → scale up</text>
    
    <!-- DuckDB containers -->
    <rect x="180" y="55" width="80" height="50" rx="6" fill="#1d4ed8"/>
    <text x="220" y="76" font-size="9" fill="white" font-weight="500" text-anchor="middle">DuckDB 1</text>
    <text x="220" y="90" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">read-only</text>
    
    <rect x="280" y="55" width="80" height="50" rx="6" fill="#1d4ed8"/>
    <text x="320" y="76" font-size="9" fill="white" font-weight="500" text-anchor="middle">DuckDB 2</text>
    <text x="320" y="90" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">read-only</text>
    
    <rect x="380" y="55" width="80" height="50" rx="6" fill="#1d4ed8"/>
    <text x="420" y="76" font-size="9" fill="white" font-weight="500" text-anchor="middle">DuckDB 3</text>
    <text x="420" y="90" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">read-only</text>
    
    <!-- Arrows from LB to containers -->
    <line x1="140" y1="80" x2="180" y2="80" stroke="#64748b" stroke-width="1" marker-end="url(#arrowScale)"/>
    <line x1="140" y1="80" x2="280" y2="80" stroke="#64748b" stroke-width="1" marker-end="url(#arrowScale)"/>
    <line x1="140" y1="80" x2="380" y2="80" stroke="#64748b" stroke-width="1" marker-end="url(#arrowScale)"/>
    
    <!-- Scale indicator -->
    <text x="520" y="70" font-size="9" fill="#166534" font-weight="500">Scale rules:</text>
    <text x="520" y="85" font-size="9" fill="#475569">CPU > 70% → add</text>
    <text x="520" y="100" font-size="9" fill="#475569">CPU < 30% → remove</text>
    <text x="520" y="115" font-size="9" fill="#475569">P95 > SLA → add</text>
    
    <!-- Write path (manual) -->
    <rect x="20" y="155" width="760" height="110" rx="8" fill="#fef2f2" stroke="#fca5a5" stroke-width="1"/>
    <text x="30" y="175" font-size="11" fill="#b91c1c" font-weight="600">WRITES — Serialized via Oban (one writer per table)</text>
    
    <!-- Oban -->
    <rect x="40" y="190" width="100" height="50" rx="6" fill="#be185d"/>
    <text x="90" y="211" font-size="10" fill="white" font-weight="500" text-anchor="middle">Oban Queue</text>
    <text x="90" y="227" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">1 writer/table</text>
    
    <!-- Arrow -->
    <line x1="140" y1="215" x2="190" y2="215" stroke="#64748b" stroke-width="1" marker-end="url(#arrowScale)"/>
    
    <!-- Single DuckDB -->
    <rect x="190" y="190" width="100" height="50" rx="6" fill="#1d4ed8"/>
    <text x="240" y="211" font-size="10" fill="white" font-weight="500" text-anchor="middle">DuckDB</text>
    <text x="240" y="227" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">write path</text>
    
    <!-- Arrow -->
    <line x1="290" y1="215" x2="340" y2="215" stroke="#64748b" stroke-width="1" marker-end="url(#arrowScale)"/>
    
    <!-- Postgres -->
    <rect x="340" y="190" width="100" height="50" rx="6" fill="#be185d"/>
    <text x="390" y="211" font-size="10" fill="white" font-weight="500" text-anchor="middle">Postgres</text>
    <text x="390" y="227" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">atomic commit</text>
    
    <!-- Arrow -->
    <line x1="440" y1="215" x2="490" y2="215" stroke="#64748b" stroke-width="1" marker-end="url(#arrowScale)"/>
    
    <!-- S3 -->
    <rect x="490" y="190" width="80" height="50" rx="6" fill="#065f46"/>
    <text x="530" y="211" font-size="10" fill="white" font-weight="500" text-anchor="middle">S3</text>
    <text x="530" y="227" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">Parquet</text>
    
    <!-- Scale note -->
    <text x="620" y="205" font-size="9" fill="#b91c1c" font-weight="500">Bottleneck:</text>
    <text x="620" y="220" font-size="9" fill="#475569">Oban serialization</text>
    <text x="620" y="235" font-size="9" fill="#475569">Add containers ≠ faster</text>
  </svg>
</div>

<div class="split-grid">
  <div class="split-card">
    <div class="head">Reads — auto-scale</div>
    <div class="body">
      <p>DuckDB containers are stateless for reads. Add/remove based on load:</p>
      <ul style="font-size:12px;color:#475569;margin:8px 0;padding-left:16px;">
        <li>CPU > 70% → add container</li>
        <li>CPU < 30% → remove container</li>
        <li>P95 latency > SLA → add container</li>
        <li>Queue depth > threshold → add container</li>
      </ul>
      <p style="font-size:11px;color:#64748b;">Kubernetes HPA or ECS target tracking. Default 1; scales 1→10 (set min 2 for HA). Interactive-query P95 target: &lt; 5s.</p>
    </div>
  </div>
  <div class="split-card">
    <div class="head">Writes — manual scale</div>
    <div class="body">
      <p>Writes serialized by Oban (one writer per table). Adding containers doesn't help. Scale by:</p>
      <ul style="font-size:12px;color:#475569;margin:8px 0;padding-left:16px;">
        <li>Increasing Oban queue limits</li>
        <li>Optimizing write operations</li>
        <li>Splitting large tables</li>
      </ul>
      <p style="font-size:11px;color:#64748b;">Bottleneck is Oban serialization, not DuckDB capacity.</p>
    </div>
  </div>
</div>

## The single real limit: query intermediate size

DuckDB runs one query in one process on one machine. Scans stream and don't
accumulate, so scan *size* is rarely the problem — partition pruning means a
query over a 10 TB table may touch only a few GB.

The wall appears when a query must **materialise state larger than one machine's
RAM**: a wide high-cardinality `GROUP BY`, a hash join with a huge build side, a
global sort, a high-cardinality `DISTINCT`. DuckDB spills to local disk and slows
down; it cannot spill across machines the way a distributed engine shuffles.

So the predictor of "will this fit" is not table size — it is the size of the
largest intermediate result a query must hold.

## The limit you hit first: concurrency

Before data size bites, concurrency usually does. DuckDB is single-writer per
database and is not a multi-tenant query server. This design handles that by:

- Running readers in a long-running DuckDB service, each query bounded by
  per-query memory/time limits (no shared mutable state across queries).
- Serialising writers to one-per-table through Oban.
- Throttling heavy work via separate Oban queues.
- Target interactive-query **P95 < 5 s** (the synchronous deadline in
  [02](02-phoenix-app.md)); slower queries are demoted to Oban jobs.

That scales to bounded concurrency — tens of dashboards, a team of analysts. It
does **not** scale to hundreds or thousands of simultaneous interactive tenants
hammering shared tables. That is a job for Snowflake / BigQuery / Trino.

## Signals you've crossed the line

- Queries routinely spill to disk and run for minutes despite good partitioning.
- A single materialization no longer fits in the largest affordable machine's RAM.
- Concurrent interactive users number in the hundreds-plus.
- You need mature, native multi-engine reads (Athena / Snowflake / BigQuery) over
  the same tables. DuckLake connectors for Spark, Trino, and DataFusion exist but
  are work-in-progress; Iceberg interop landed in DuckLake 0.3. For hardened
  cross-engine interop, Iceberg is still ahead.
- Strict enterprise governance/catalog requirements that DuckLake's young
  ecosystem doesn't yet meet.

## Where to go when you cross it

- **Scale up first.** Bigger machine, better partitioning, more aggressive
  materialization. This buys a surprising amount of room and keeps the simple
  architecture.
- **Scale reads horizontally.** Before leaving DuckDB, add read-only containers
  behind a load balancer (the pool model in [03](03-duckdb-service.md)). Each
  independently attaches the same DuckLake catalog and reads the same S3 Parquet,
  so interactive read concurrency rises without giving up single-node-per-query
  simplicity. Writers stay serialized — this scales reads, not writes.
- **Offload the heavy minority.** Keep DuckDB for the 90% of workloads that fit,
  and route the few genuinely distributed queries to an existing Spark/Trino/
  Athena platform. Most teams never need more than this hybrid.
- **Scale out the engine.** If distributed execution becomes the norm rather than
  the exception, a DataFusion + Ballista style engine (or a managed warehouse)
  replaces the single-node data plane — while the Elixir control plane,
  Postgres-as-catalog, and S3 storage can largely stay.

## The honest decision rule

- Largest intermediate fits in one machine's RAM **and** concurrency is bounded
  **and** no cross-engine interop required → this design is not just viable, it's
  simpler than the alternatives.
- Cross-machine shuffle, hundreds of concurrent tenants, or multi-engine interop
  → keep a distributed engine in the picture.

For the existing platform-data-lake (Iceberg + Athena + Glue, multi-region, PII
governance) the second branch holds. The interesting wedge for *this* design is
the small workloads currently paying the distributed-engine tax — single-partition
transforms, modest refine models, embedded reporting — where one box is genuinely
plenty.
