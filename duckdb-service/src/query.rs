//! Query execution: run SQL on the shared connection and shape the result
//! into the openapi QueryResult contract ({columns: [string], rows: [[v]],
//! row_count, duration_ms}).

use std::time::Instant;

use duckdb::types::Value as DbValue;
use duckdb::Connection;
use serde::Serialize;
use serde_json::{json, Value as Json};

#[derive(Debug, Serialize, Clone)]
pub struct QueryResult {
    pub columns: Vec<String>,
    pub rows: Vec<Vec<Json>>,
    pub row_count: usize,
    pub duration_ms: u64,
}

#[derive(Debug)]
pub enum RunError {
    Timeout,
    Query(String),
}

/// Run `sql` on `conn`. Errors carry DuckDB's message so callers can tell
/// user errors apart from interrupts.
pub fn run(conn: &Connection, sql: &str) -> Result<QueryResult, String> {
    run_deadline(conn, sql, None).map_err(|e| match e {
        RunError::Timeout => "query timeout".to_string(),
        RunError::Query(msg) => msg,
    })
}

/// `run` with a deadline enforced INSIDE the row loop (checked every
/// `DEADLINE_CHECK_EVERY` rows). The watchdog thread in post_query only
/// fires after a sleep — under scheduler starvation a fast query could
/// complete before its own 1ms budget expired (observed ~1/40 locally);
/// checking on the executing thread makes the budget deterministic for
/// row-yielding queries. Single-batch long ops (huge aggregations) remain
/// covered by the watchdog's interrupt.
const DEADLINE_CHECK_EVERY: usize = 1024;

pub fn run_deadline(
    conn: &Connection,
    sql: &str,
    deadline: Option<Instant>,
) -> Result<QueryResult, RunError> {
    let started = Instant::now();
    let mut stmt = conn.prepare(sql).map_err(|e| RunError::Query(e.to_string()))?;

    // column_count reads from the prepared statement (pre-execution safe);
    // column_names needs the executed result, so it is read after iteration
    let ncols = stmt.column_count();

    let mut rows: Vec<Vec<Json>> = Vec::new();
    {
        let mut stream = stmt.query([]).map_err(|e| RunError::Query(e.to_string()))?;
        while let Some(row) = stream.next().map_err(|e| RunError::Query(e.to_string()))? {
            let mut out = Vec::with_capacity(ncols);
            for i in 0..ncols {
                let v: DbValue = row.get(i).map_err(|e| RunError::Query(e.to_string()))?;
                out.push(to_json(&v));
            }
            rows.push(out);
            if rows.len() % DEADLINE_CHECK_EVERY == 0 {
                if let Some(deadline) = deadline {
                    if Instant::now() >= deadline {
                        return Err(RunError::Timeout);
                    }
                }
            }
        }
    }

    // a never-stepped statement panics in column_names; an exhausted
    // zero-row result may also have reset it — fall back to positional names
    let columns: Vec<String> =
        std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            stmt.column_names().iter().map(|s| s.to_string()).collect()
        }))
        .unwrap_or_else(|_| (0..ncols).map(|i| format!("column_{i}")).collect());

    Ok(QueryResult {
        row_count: rows.len(),
        columns,
        rows,
        duration_ms: started.elapsed().as_millis() as u64,
    })
}

fn to_json(v: &DbValue) -> Json {
    match v {
        DbValue::Null => Json::Null,
        DbValue::Boolean(b) => json!(b),
        DbValue::TinyInt(i) => json!(i),
        DbValue::SmallInt(i) => json!(i),
        DbValue::Int(i) => json!(i),
        DbValue::BigInt(i) => json!(i),
        DbValue::HugeInt(i) => json!(i),
        DbValue::UTinyInt(i) => json!(i),
        DbValue::USmallInt(i) => json!(i),
        DbValue::UInt(i) => json!(i),
        DbValue::UBigInt(i) => json!(i),
        DbValue::UHugeInt(i) => json!(i),
        DbValue::Float(f) => json!(f),
        DbValue::Double(f) => json!(f),
        DbValue::Text(s) => json!(s),
        DbValue::Enum(s) => json!(s),
        DbValue::Decimal(d) => json!(d.to_string()),
        // raw ticks + unit; M1 query tests only touch numerics/strings
        DbValue::Timestamp(_, ticks) => json!(ticks),
        DbValue::Time64(_, ticks) => json!(ticks),
        DbValue::Date32(days) => json!(days),
        DbValue::Blob(b) => json!(to_hex(b)),
        DbValue::Geometry(g) => json!(to_hex(g)),
        DbValue::Interval {
            months,
            days,
            nanos,
        } => json!(format!("{months}m {days}d {nanos}ns")),
        DbValue::List(items) | DbValue::Array(items) => {
            json!(items.iter().map(to_json).collect::<Vec<_>>())
        }
        DbValue::Struct(fields) => {
            let mut map = serde_json::Map::new();
            for (name, value) in fields.iter() {
                map.insert(name.clone(), to_json(value));
            }
            Json::Object(map)
        }
        DbValue::Map(fields) => json!(format!("{fields:?}")),
        DbValue::Union(inner) => to_json(inner),
        // Value is #[non_exhaustive]; future variants degrade to debug text
        other => json!(format!("{other:?}")),
    }
}

fn to_hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push_str(&format!("{byte:02X}"));
    }
    out
}
