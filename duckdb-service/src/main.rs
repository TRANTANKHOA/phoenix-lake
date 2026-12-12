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

        let out = query::run(&conn, &sql);
        RUN_GEN.fetch_add(1, Ordering::SeqCst); // retire this generation
        (out, Arc::clone(&timed_out))
    })
    .await;

    match result {
        Ok((Ok(query_result), _)) => (StatusCode::OK, Json(query_result)).into_response(),
        Ok((Err(err), timed_out)) => {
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
