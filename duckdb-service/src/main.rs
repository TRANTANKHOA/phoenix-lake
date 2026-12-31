//! DuckDB compute service — the data plane. HTTP on :6321 (see
//! architecture/ducklake-control-plane/03-duckdb-service.md and
//! architecture/FIRST_GREEN_RUN.md Task 5).

mod catalog;
mod jobs;
mod query;

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use duckdb::Connection;
use serde::Deserialize;
use serde_json::json;

#[derive(Clone)]
struct AppState {
    db: Arc<Mutex<Connection>>,
    interrupt: Arc<duckdb::InterruptHandle>,
    jobs: jobs::Registry,
}

#[derive(Deserialize)]
struct QueryBody {
    sql: String,
    #[serde(default)]
    database: Option<String>,
    #[serde(default)]
    timeout_ms: Option<u64>,
    /// MCP-path safety rail (architecture/MCP_SERVER.md): reject
    /// write-class statements before execution. The catalogs stay
    /// writable for ingest — this gates per-request.
    #[serde(default)]
    read_only: bool,
}

/// Statements a read-only caller must never reach. DuckDB verbs only;
/// SELECT/SHOW/DESCRIBE/EXPLAIN/WITH/PREPARE/VALUES are allowed
/// (WITH is re-checked for write payloads in `read_only_violation`;
/// EXPLAIN's payload is classified the same way; PREPARE can't execute
/// without EXECUTE, which is write-class).
const WRITE_CLASS: &[&str] = &[
    "INSERT", "UPDATE", "DELETE", "MERGE", "REPLACE", "TRUNCATE", "CREATE", "DROP", "ALTER",
    "COPY", "ATTACH", "DETACH", "EXPORT", "IMPORT_DATABASE", "INSTALL", "LOAD", "PRAGMA", "SET",
    "RESET", "USE", "BEGIN", "COMMIT", "ROLLBACK", "ABORT", "VACUUM", "CHECKPOINT", "CALL",
    "GRANT", "REVOKE", "DENY", "EXECUTE",
];

/// Defense-in-depth for the MCP query tool. Not a SQL parser: first
/// keyword gate + WITH-payload scan + no multi-statements. The caller
/// (Phoenix) strips multi-statement requests too; this is the
/// data-plane backstop.
fn read_only_violation(sql: &str) -> Option<String> {
    let cleaned = strip_comments(sql);
    let trimmed = cleaned.trim().trim_end_matches(';').trim();

    if trimmed.is_empty() {
        return Some("empty statement".into());
    }
    // anything after a remaining ';' is a second statement
    if trimmed.contains(';') {
        return Some("multiple statements are not allowed in read-only mode".into());
    }

    // DuckDB EXECUTES the statement behind EXPLAIN ANALYZE (verified
    // live: EXPLAIN ANALYZE DELETE deleted rows through this gate), so
    // the explained payload is classified like any other statement.
    // Plain EXPLAIN of a write is rejected with it — a read-only caller
    // has nothing legitimate to plan there.
    let mut payload = trimmed;
    let mut prefix = "";
    loop {
        let upper = payload.to_uppercase();
        let first = upper.split_whitespace().next().unwrap_or_default();
        if first == "EXPLAIN" || (first == "ANALYZE" && !prefix.is_empty()) {
            prefix = if first == "ANALYZE" { "EXPLAIN ANALYZE" } else { "EXPLAIN" };
            payload = skip_first_token(payload);
            continue;
        }
        break;
    }

    let upper = payload.to_uppercase();
    let first = upper.split_whitespace().next().unwrap_or_default();
    if first.is_empty() {
        return Some("empty statement".into());
    }
    if WRITE_CLASS.contains(&first) {
        return Some(if prefix.is_empty() {
            format!("write statement '{first}' is not allowed in read-only mode")
        } else {
            format!("write statement '{first}' behind {prefix} is not allowed in read-only mode")
        });
    }
    // `WITH ... INSERT/UPDATE/DELETE/...` hides the verb behind a CTE —
    // word-boundary scan of the whole statement (may over-reject a
    // SELECT that merely mentions these words in a string literal;
    // acceptable for an LLM-facing safety rail)
    if first == "WITH" {
        for verb in ["INSERT", "UPDATE", "DELETE", "MERGE", "REPLACE", "CREATE", "DROP"] {
            if contains_word(&upper, verb) {
                return Some(if prefix.is_empty() {
                    format!("write statement '{verb}' is not allowed in read-only mode")
                } else {
                    format!("write statement '{verb}' behind {prefix} is not allowed in read-only mode")
                });
            }
        }
    }
    None
}

fn skip_first_token(s: &str) -> &str {
    s.trim_start().splitn(2, char::is_whitespace).nth(1).unwrap_or("").trim_start()
}

fn contains_word(haystack: &str, needle: &str) -> bool {
    let mut rest = haystack;
    while let Some(pos) = rest.find(needle) {
        let before_ok = rest[..pos]
            .chars()
            .last()
            .is_none_or(|c| !c.is_ascii_alphanumeric() && c != '_');
        let after = &rest[pos + needle.len()..];
        let after_ok = after
            .chars()
            .next()
            .is_none_or(|c| !c.is_ascii_alphanumeric() && c != '_');
        if before_ok && after_ok {
            return true;
        }
        rest = after;
    }
    false
}

/// Drop -- and /* */ comments so they can't hide a leading verb.
fn strip_comments(sql: &str) -> String {
    let mut out = String::with_capacity(sql.len());
    let bytes: Vec<char> = sql.chars().collect();
    let mut i = 0;
    let mut in_single = false;
    let mut in_double = false;
    while i < bytes.len() {
        let c = bytes[i];
        let next = bytes.get(i + 1).copied();
        if in_single {
            out.push(c);
            if c == '\'' {
                in_single = false;
            }
            i += 1;
        } else if in_double {
            out.push(c);
            if c == '"' {
                in_double = false;
            }
            i += 1;
        } else if c == '\'' {
            in_single = true;
            out.push(c);
            i += 1;
        } else if c == '"' {
            in_double = true;
            out.push(c);
            i += 1;
        } else if c == '-' && next == Some('-') {
            while i < bytes.len() && bytes[i] != '\n' {
                i += 1;
            }
        } else if c == '/' && next == Some('*') {
            i += 2;
            while i + 1 < bytes.len() && !(bytes[i] == '*' && bytes[i + 1] == '/') {
                i += 1;
            }
            i = (i + 2).min(bytes.len());
        } else {
            out.push(c);
            i += 1;
        }
    }
    out
}

/// All queries serialize behind one connection; a stale watchdog must never
/// interrupt a *later* query, so each run takes a generation number and the
/// watchdog only fires if it is still the current one.
static RUN_GEN: AtomicU64 = AtomicU64::new(0);

#[tokio::main]
async fn main() {
    let cfg = catalog::Config::from_env();
    let duck = catalog::init(&cfg).expect("duckdb init failed");

    let state = AppState {
        db: duck.conn,
        interrupt: duck.interrupt,
        jobs: jobs::Registry::new(),
    };

    let app = Router::new()
        .route("/health", get(health))
        .route("/query", post(post_query))
        .route("/jobs", post(post_job))
        .route("/jobs/{id}", get(get_job))
        .route("/jobs/{id}/cancel", post(cancel_job))
        .with_state(state);

    let addr = format!("0.0.0.0:{}", cfg.http_port);
    println!("[duckdb-service] listening on {addr}");
    let listener = tokio::net::TcpListener::bind(&addr).await.expect("bind");
    axum::serve(listener, app).await.expect("serve");
}

async fn health() -> Json<serde_json::Value> {
    Json(json!({"status": "healthy"}))
}

async fn post_query(State(st): State<AppState>, Json(body): Json<QueryBody>) -> Response {
    if body.read_only {
        if let Some(reason) = read_only_violation(&body.sql) {
            return (
                StatusCode::FORBIDDEN,
                Json(json!({"error": reason})),
            )
                .into_response();
        }
    }

    let db = Arc::clone(&st.db);
    let interrupt = Arc::clone(&st.interrupt);
    let QueryBody { sql, timeout_ms, .. } = body;

    let result = tokio::task::spawn_blocking(move || {
        // acquire the lock BEFORE starting the watchdog, so its budget
        // measures our query, not queue time. Recover from poisoning: a
        // panicked reader must not brick the shared connection.
        let conn = db.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let gen = RUN_GEN.fetch_add(1, Ordering::SeqCst) + 1;
        let timed_out = Arc::new(AtomicBool::new(false));

        // the deadline starts at execution (post-lock) and is enforced in
        // the row loop by run_deadline; the watchdog thread below is the
        // backstop for single-batch ops that never yield rows
        let deadline = timeout_ms.map(|ms| std::time::Instant::now() + Duration::from_millis(ms));

        if let Some(ms) = timeout_ms {
            let interrupt = Arc::clone(&interrupt);
            let timed_out = Arc::clone(&timed_out);
            // detached on purpose: joining would block this worker for the
            // full budget even after an instant query; the generation check
            // makes a late fire harmless
            std::thread::spawn(move || {
                std::thread::sleep(Duration::from_millis(ms));
                if RUN_GEN.load(Ordering::SeqCst) == gen {
                    timed_out.store(true, Ordering::SeqCst);
                    interrupt.interrupt();
                }
            });
        }

        let out = query::run_deadline(&conn, &sql, deadline);
        RUN_GEN.fetch_add(1, Ordering::SeqCst); // retire this generation
        (out, Arc::clone(&timed_out))
    })
    .await;

    match result {
        Ok((Ok(query_result), _)) => (StatusCode::OK, Json(query_result)).into_response(),
        Ok((Err(query::RunError::Timeout), _)) => {
            (StatusCode::REQUEST_TIMEOUT, Json(json!({"error": "query timeout"}))).into_response()
        }
        Ok((Err(query::RunError::Query(err)), timed_out)) => {
            if timed_out.load(Ordering::SeqCst) {
                (
                    StatusCode::REQUEST_TIMEOUT,
                    Json(json!({"error": "query timeout"})),
                )
                    .into_response()
            } else {
                (StatusCode::BAD_REQUEST, Json(json!({"error": err}))).into_response()
            }
        }
        Err(join_err) => (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({"error": format!("query worker failed: {join_err}")})),
        )
            .into_response(),
    }
}

async fn post_job(State(st): State<AppState>, Json(body): Json<QueryBody>) -> Response {
    // async flip carries the same guarantee as the sync path
    if body.read_only {
        if let Some(reason) = read_only_violation(&body.sql) {
            return (
                StatusCode::FORBIDDEN,
                Json(json!({"error": reason})),
            )
                .into_response();
        }
    }

    let id = st.jobs.submit(Arc::clone(&st.db), body.sql);
    (
        StatusCode::ACCEPTED,
        Json(json!({"job_id": id, "status": "running"})),
    )
        .into_response()
}

async fn get_job(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    match st.jobs.snapshot(&id) {
        Some(snapshot) => (StatusCode::OK, Json(snapshot)).into_response(),
        None => (
            StatusCode::NOT_FOUND,
            Json(json!({"error": "job not found"})),
        )
            .into_response(),
    }
}

async fn cancel_job(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    match st.jobs.cancel(&id) {
        Some(status) => (StatusCode::OK, Json(json!({"status": status}))).into_response(),
        None => (
            StatusCode::NOT_FOUND,
            Json(json!({"error": "job not found"})),
        )
            .into_response(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn select_is_allowed() {
        assert!(read_only_violation("SELECT 42").is_none());
        assert!(read_only_violation("select * from landing.events;").is_none());
        assert!(read_only_violation("  -- comment\nSELECT 1").is_none());
    }

    #[test]
    fn write_verbs_are_rejected() {
        for sql in [
            "INSERT INTO t VALUES (1)",
            "delete from t",
            "CREATE TABLE x (i INT)",
            "drop table x",
            "ATTACH 'ducklake:postgres:...' AS evil",
            "COPY t TO '/tmp/x.parquet'",
            "SET memory_limit='1GB'",
        ] {
            assert!(
                read_only_violation(sql).is_some(),
                "should reject: {sql}"
            );
        }
    }

    #[test]
    fn cte_hidden_writes_are_rejected() {
        assert!(read_only_violation(
            "WITH d AS (SELECT 1) INSERT INTO t SELECT * FROM d"
        )
        .is_some());
        // a column literally named `created` must not trip the WITH scan
        assert!(read_only_violation("WITH d AS (SELECT created FROM t) SELECT * FROM d").is_none());
    }

    #[test]
    fn explain_select_is_allowed() {
        assert!(read_only_violation("EXPLAIN SELECT count(*) FROM landing.payments").is_none());
        assert!(read_only_violation("explain analyze select 42").is_none());
        assert!(read_only_violation("EXPLAIN WITH d AS (SELECT 1) SELECT * FROM d").is_none());
    }

    #[test]
    fn explain_hidden_writes_are_rejected() {
        // EXPLAIN ANALYZE EXECUTES the payload — verified live that this
        // deleted rows through the gate before the payload was classified
        for sql in [
            "EXPLAIN ANALYZE DELETE FROM landing.payments",
            "EXPLAIN DELETE FROM landing.payments",
            "explain analyze update t set x = 1",
            "EXPLAIN ANALYZE WITH d AS (SELECT 1) DELETE FROM t",
            "EXPLAIN EXPLAIN ANALYZE INSERT INTO t VALUES (1)",
        ] {
            assert!(
                read_only_violation(sql).is_some(),
                "should reject: {sql}"
            );
        }
    }

    #[test]
    fn execute_is_rejected() {
        // PREPARE can't execute anything by itself, but EXECUTE runs a
        // prepared statement on the shared connection — write-class
        assert!(read_only_violation("EXECUTE prep_1").is_some());
        assert!(read_only_violation("execute prep_1(1)").is_some());
        assert!(read_only_violation("PREPARE p AS SELECT 1").is_none());
    }

    #[test]
    fn comments_cannot_hide_the_verb() {
        assert!(read_only_violation("-- harmless\n/* indeed */ DROP TABLE t").is_some());
    }

    #[test]
    fn multi_statements_are_rejected() {
        assert!(read_only_violation("SELECT 1; DROP TABLE t").is_some());
        // two statements separated by an empty one are still multi-statement
        assert!(read_only_violation("SELECT 1;; SELECT 2").is_some());
        // trailing semicolons (even doubled) collapse to a single statement
        assert!(read_only_violation("SELECT 1;;").is_none());
    }
}
