<!-- Single-sourced: this file generates docs/data-flows.html via scripts/render_docs.py.
     Raw HTML (invariant callout, three flow diagrams, sync-budget stat strip) ported
     from the hand page 2026-12-19; the hand page's split-cards were condensed
     duplicates of the Staging-conventions/Deduplication prose and stayed md-only.
     Edit HERE, never in docs/. -->
# 06 — Data flows

<div class="invariant-callout">
  <p><strong>Write-then-publish invariant:</strong> Write immutable Parquet to S3 first, then publish via a Postgres transaction. Readers always see a consistent snapshot — never a partial write.</p>
</div>

Three paths exercise the whole system: ingestion, query, and transformation.
Each one shows how the control plane, data plane, Postgres, and S3 cooperate.

## Ingestion

<div class="diagram">
  <p class="diagram-title">Ingestion flow</p>
  <svg viewBox="0 0 800 180" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowIngest" markerWidth="10" markerHeight="7" refX="9" refY="3.5" orient="auto">
        <polygon points="0 0, 10 3.5, 0 7" fill="#64748b"/>
      </marker>
    </defs>
    
    <!-- Producer -->
    <rect x="20" y="50" width="100" height="60" rx="8" fill="#64748b"/>
    <text x="70" y="75" font-size="10" fill="white" text-anchor="middle" font-weight="500">Producer</text>
    <text x="70" y="92" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">drop files</text>
    
    <!-- Arrow -->
    <line x1="120" y1="80" x2="160" y2="80" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowIngest)"/>
    
    <!-- Staging -->
    <rect x="160" y="50" width="100" height="60" rx="8" fill="#fef3c7" stroke="#f59e0b" stroke-width="2"/>
    <text x="210" y="75" font-size="10" fill="#92400e" text-anchor="middle" font-weight="500">Staging</text>
    <text x="210" y="92" font-size="8" fill="#92400e" text-anchor="middle">s3://staging/</text>
    
    <!-- Arrow -->
    <line x1="260" y1="80" x2="300" y2="80" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowIngest)"/>
    <text x="280" y="72" font-size="8" fill="#64748b" text-anchor="middle">validate</text>
    
    <!-- DuckDB -->
    <rect x="300" y="50" width="120" height="60" rx="8" fill="#1d4ed8"/>
    <text x="360" y="75" font-size="10" fill="white" text-anchor="middle" font-weight="500">DuckDB</text>
    <text x="360" y="92" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">promote + partition</text>
    
    <!-- Arrow -->
    <line x1="420" y1="80" x2="460" y2="80" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowIngest)"/>
    
    <!-- S3 Landing -->
    <rect x="460" y="50" width="100" height="60" rx="8" fill="#065f46"/>
    <text x="510" y="75" font-size="10" fill="white" text-anchor="middle" font-weight="500">S3 Landing</text>
    <text x="510" y="92" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">write Parquet</text>
    
    <!-- Arrow -->
    <line x1="560" y1="80" x2="600" y2="80" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowIngest)"/>
    
    <!-- Postgres -->
    <rect x="600" y="50" width="100" height="60" rx="8" fill="#be185d"/>
    <text x="650" y="75" font-size="10" fill="white" text-anchor="middle" font-weight="500">Postgres</text>
    <text x="650" y="92" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">publish snapshot</text>
    
    <!-- PubSub -->
    <line x1="700" y1="80" x2="740" y2="80" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowIngest)"/>
    <rect x="740" y="55" width="50" height="50" rx="25" fill="#7c3aed"/>
    <text x="765" y="84" font-size="9" fill="white" text-anchor="middle">PubSub</text>
  </svg>
</div>

The ingestion path accepts flat Parquet files delivered to a staging S3 prefix
and promotes them into the **landing** DuckLake catalog.

**Ingestion is append-only.** The ingestion worker validates schema conformance
and row limits, then promotes files as-is. It does not clean, deduplicate,
filter, or transform data. Data cleaning happens in dbt models during the
transformation step. This keeps ingestion fast, predictable, and idempotent.

**Staging conventions.** The target table is inferred from the staging path —
the last segment after `staging/` is the table name (e.g.
`s3://<bucket>/staging/orders/file.parquet` → table `orders`). Files are
preferably named `<YYYYMMDD>_<HHMMSS>_<uuid4>.parquet`, where the timestamp is
the ingestion time. If the filename doesn't match this pattern, the worker
extracts the timestamp from Parquet file metadata (row group statistics or
custom metadata fields). Non-conforming names are tolerated — the worker
processes any valid Parquet file regardless of naming. All files land flat in
the table's staging prefix with no sub-directory structure.

**Deduplication.** Ingestion is idempotent. Multiple layers prevent duplicate
data:

- **UUID in filename** — the `<uuid4>` in the naming pattern guarantees each
  file has a unique identity. Two producers writing to the same table cannot
  produce the same filename.
- **Oban job uniqueness** — the ingest job is configured with `unique` by args
  (table name + filename). If the same file is detected twice, the second job
  is discarded.
- **Catalog-level idempotency** — promoting a file that is already in the
  landing catalog is a no-op. The worker checks the catalog for the file's
  S3 path before writing; duplicates are skipped.
- **ACID transactions** — the catalog update is atomic. A partial ingestion
  that fails before commit leaves no trace; a retry produces the same result.

**Schema evolution.** DuckLake supports files with different schemas in the same
table via field identifiers. Each column has a unique `field_id` stored in the
catalog and in each Parquet file's metadata. When reading, DuckLake maps
columns by `field_id`, not by name or position. This means:

- Files with additional columns are readable — missing columns return NULL.
- Files with fewer columns are readable — extra columns are ignored.
- Columns renamed or type-promoted are handled transparently.

This validates append-only ingestion: producers can evolve their schema
independently, and DuckLake reconstructs the correct table view per snapshot
without rewriting any files.

1. A producer writes one or more Parquet files to the staging prefix for the
   target table (e.g. `s3://<bucket>/staging/orders/`).
2. A scheduled Oban job or S3-triggered event detects new files and enqueues an
   ingest job on the `ingest` queue.
3. The DuckDB ingestion worker reads the staged files, validates schema
   conformance and row limits, then promotes them to the landing catalog —
   applying partition layout (e.g. `year=2026/month=06/day=15/`) based on
   partition columns in the data.
4. In one Postgres transaction, the landing catalog is updated to publish a new
   snapshot referencing the promoted files.
5. The job records success, cleans up the staging files, and broadcasts an event
   over PubSub; any LiveView watching the dataset updates live.

Until step 4 commits, readers see the previous snapshot. Ingestion is never
observed half-applied. Files that fail validation stay in staging for inspection.

## Query

<div class="diagram">
  <p class="diagram-title">Query routing</p>
  <svg viewBox="0 0 800 160" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowQuery" markerWidth="10" markerHeight="7" refX="9" refY="3.5" orient="auto">
        <polygon points="0 0, 10 3.5, 0 7" fill="#64748b"/>
      </marker>
    </defs>
    
    <!-- Client -->
    <rect x="20" y="50" width="80" height="50" rx="6" fill="#64748b"/>
    <text x="60" y="72" font-size="9" fill="white" text-anchor="middle">Client</text>
    <text x="60" y="86" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">request</text>
    
    <!-- Arrow -->
    <line x1="100" y1="75" x2="140" y2="75" stroke="#64748b" stroke-width="1" marker-end="url(#arrowQuery)"/>
    
    <!-- Phoenix -->
    <rect x="140" y="50" width="90" height="50" rx="6" fill="#7c3aed"/>
    <text x="185" y="72" font-size="9" fill="white" text-anchor="middle">Phoenix</text>
    <text x="185" y="86" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">authorize</text>
    
    <!-- Arrow -->
    <line x1="230" y1="75" x2="270" y2="75" stroke="#64748b" stroke-width="1" marker-end="url(#arrowQuery)"/>
    
    <!-- DuckDB -->
    <rect x="270" y="50" width="100" height="50" rx="6" fill="#1d4ed8"/>
    <text x="320" y="72" font-size="9" fill="white" text-anchor="middle">DuckDB</text>
    <text x="320" y="86" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">sync: 2m / kill: 60m</text>
    
    <!-- Decision -->
    <polygon points="410,75 440,55 470,75 440,95" fill="#fef3c7" stroke="#f59e0b" stroke-width="1.5"/>
    <text x="440" y="79" font-size="8" fill="#92400e" text-anchor="middle">done?</text>
    
    <!-- Yes path -->
    <line x1="470" y1="75" x2="510" y2="75" stroke="#22c55e" stroke-width="1.5" marker-end="url(#arrowQuery)"/>
    <text x="490" y="67" font-size="8" fill="#22c55e" text-anchor="middle">yes</text>
    <rect x="510" y="55" width="80" height="40" rx="6" fill="#22c55e"/>
    <text x="550" y="72" font-size="9" fill="white" text-anchor="middle">Stream</text>
    <text x="550" y="86" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">results</text>
    
    <!-- No path -->
    <line x1="440" y1="95" x2="440" y2="120" stroke="#ef4444" stroke-width="1"/>
    <text x="450" y="112" font-size="8" fill="#ef4444">no</text>
    <line x1="440" y1="120" x2="510" y2="120" stroke="#ef4444" stroke-width="1" marker-end="url(#arrowQuery)"/>
    <rect x="510" y="105" width="100" height="30" rx="6" fill="#ef4444"/>
    <text x="560" y="124" font-size="9" fill="white" text-anchor="middle">Oban job</text>
    
    <!-- Arrow to client -->
    <line x1="590" y1="75" x2="630" y2="75" stroke="#64748b" stroke-width="1" marker-end="url(#arrowQuery)"/>
    <text x="640" y="79" font-size="9" fill="#475569">→ client</text>
    
    <!-- Arrow from Oban -->
    <line x1="610" y1="120" x2="630" y2="120" stroke="#64748b" stroke-width="1" marker-end="url(#arrowQuery)"/>
    <text x="640" y="124" font-size="9" fill="#475569">→ PubSub</text>
  </svg>
</div>

<div class="stat-grid" style="grid-template-columns: repeat(3, 1fr);">
  <div class="stat">
    <span class="num" style="font-size:16px;">2m / 60m</span>
    <span class="label">Sync deadline / max runtime</span>
  </div>
  <div class="stat">
    <span class="num" style="font-size:16px;">202</span>
    <span class="label">Async response</span>
  </div>
  <div class="stat">
    <span class="num" style="font-size:16px;">∞</span>
    <span class="label">Concurrent reads</span>
  </div>
</div>

**Interactive (small, bounded):**

1. A request hits the API or a LiveView action.
2. Phoenix authorizes it and scopes it to the tables the caller may read.
3. Phoenix calls the DuckDB service synchronously.
4. DuckDB reads the current snapshot's file list from the catalog, prunes
   partitions, scans only the needed Parquet from S3, and streams rows back.
5. Phoenix forwards the stream to the client or renders it in LiveView.

**Expensive (unbounded):**

- Same start, but at step 3 Phoenix enqueues an Oban job instead of calling
  synchronously, and returns a handle. Results are delivered via PubSub/polling
  when ready. This is the guard that keeps a heavy query off the web path.

## Transformation

<div class="diagram">
  <p class="diagram-title">dbt transformation flow</p>
  <svg viewBox="0 0 800 120" xmlns="http://www.w3.org/2000/svg">
    <defs>
      <marker id="arrowDbt" markerWidth="10" markerHeight="7" refX="9" refY="3.5" orient="auto">
        <polygon points="0 0, 10 3.5, 0 7" fill="#64748b"/>
      </marker>
    </defs>
    
    <!-- Trigger -->
    <rect x="20" y="30" width="100" height="60" rx="8" fill="#64748b"/>
    <text x="70" y="55" font-size="9" fill="white" text-anchor="middle" font-weight="500">Trigger</text>
    <text x="70" y="72" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">git / cron / manual</text>
    
    <!-- Arrow -->
    <line x1="120" y1="60" x2="160" y2="60" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowDbt)"/>
    
    <!-- Oban -->
    <rect x="160" y="30" width="80" height="60" rx="8" fill="#be185d"/>
    <text x="200" y="55" font-size="9" fill="white" text-anchor="middle" font-weight="500">Oban</text>
    <text x="200" y="72" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">transform q</text>
    
    <!-- Arrow -->
    <line x1="240" y1="60" x2="280" y2="60" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowDbt)"/>
    
    <!-- DuckDB -->
    <rect x="280" y="30" width="120" height="60" rx="8" fill="#1d4ed8"/>
    <text x="340" y="55" font-size="9" fill="white" text-anchor="middle" font-weight="500">DuckDB</text>
    <text x="340" y="72" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">dbt run</text>
    
    <!-- Arrow from Landing -->
    <path d="M 340 90 L 340 110 L 180 110 L 180 90" stroke="#f59e0b" stroke-width="1" fill="none" marker-end="url(#arrowDbt)"/>
    <rect x="120" y="100" width="120" height="20" rx="4" fill="#fef3c7"/>
    <text x="180" y="114" font-size="8" fill="#92400e" text-anchor="middle">source() from landing</text>
    
    <!-- Arrow to Refining -->
    <line x1="400" y1="60" x2="440" y2="60" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowDbt)"/>
    
    <!-- S3 Refining -->
    <rect x="440" y="30" width="100" height="60" rx="8" fill="#8b5cf6"/>
    <text x="490" y="55" font-size="9" fill="white" text-anchor="middle" font-weight="500">S3 Refining</text>
    <text x="490" y="72" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">write Parquet</text>
    
    <!-- Arrow -->
    <line x1="540" y1="60" x2="580" y2="60" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowDbt)"/>
    
    <!-- Postgres -->
    <rect x="580" y="30" width="100" height="60" rx="8" fill="#be185d"/>
    <text x="630" y="55" font-size="9" fill="white" text-anchor="middle" font-weight="500">Postgres</text>
    <text x="630" y="72" font-size="8" fill="rgba(255,255,255,0.7)" text-anchor="middle">snapshot</text>
    
    <!-- Arrow -->
    <line x1="680" y1="60" x2="720" y2="60" stroke="#64748b" stroke-width="1.5" marker-end="url(#arrowDbt)"/>
    <rect x="720" y="35" width="60" height="50" rx="25" fill="#7c3aed"/>
    <text x="750" y="64" font-size="9" fill="white" text-anchor="middle">PubSub</text>
  </svg>
</div>

All transformations go through dbt. Users write models that read from landing,
transform, and write to refining or reporting. Each dbt run is an Oban job on
  the `transform` queue: DuckDB executes the model SQL, writes Parquet, and
publishes a new DuckLake snapshot in one transaction.

dbt runs are triggered by:

- Git push or webhook (on code change)
- Cron schedule (for recurring materializations)
- Manual trigger via the Phoenix UI

The invariant holds across all writes: **write immutable Parquet first, then
publish via a Postgres transaction.** Readers always see a consistent snapshot
and never a partial write. Concurrency reduces to "one writer per table at a
time, unlimited readers" — enforced by the control plane, not by DuckDB.
