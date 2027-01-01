//! Boot-time configuration + DuckDB connection setup.
//!
//! One in-memory DuckDB instance shared behind a Mutex (Connection is Send
//! but not Sync). DuckLake catalogs are ATTACHed at boot against Postgres
//! (catalog) and S3 (data). Attach failures log a warning and continue —
//! queries that only touch system functions (SELECT 1, generate_series)
//! still work, and health reports the degraded state honestly.

use std::sync::{Arc, Mutex};

use duckdb::Connection;

#[derive(Clone)]
pub struct Config {
    pub http_port: u16,
    pub memory_limit: String,
    pub threads: String,
    pub postgres_host: String,
    pub postgres_port: String,
    pub postgres_db: String,
    pub postgres_user: String,
    pub postgres_password: String,
    pub s3_endpoint: String,
    pub s3_bucket: String,
    pub s3_access_key: String,
    pub s3_secret_key: String,
}

impl Config {
    pub fn from_env() -> Self {
        let env = |k: &str, d: &str| std::env::var(k).unwrap_or_else(|_| d.to_string());
        Self {
            http_port: env("DUCKDB_HTTP_PORT", "6321").parse().unwrap_or(6321),
            memory_limit: env("DUCKDB_MEMORY_LIMIT", "4GB"),
            threads: env("DUCKDB_THREADS", "4"),
            postgres_host: env("POSTGRES_HOST", "localhost"),
            postgres_port: env("POSTGRES_PORT", "5432"),
            postgres_db: env("POSTGRES_DB", "phoenix_lake_dev"),
            postgres_user: env("POSTGRES_USER", "postgres"),
            postgres_password: env("POSTGRES_PASSWORD", "postgres"),
            s3_endpoint: env("S3_ENDPOINT", "http://localhost:8333"),
            s3_bucket: env("S3_BUCKET", "phoenix-lake"),
            s3_access_key: env("S3_ACCESS_KEY", ""),
            s3_secret_key: env("S3_SECRET_KEY", ""),
        }
    }

    /// s3_endpoint comes in as http://host:port; DuckDB wants host:port plus
    /// a separate ssl flag.
    fn s3_host_port(&self) -> String {
        self.s3_endpoint
            .trim_start_matches("https://")
            .trim_start_matches("http://")
            .trim_end_matches('/')
            .to_string()
    }

    fn s3_use_ssl(&self) -> bool {
        self.s3_endpoint.starts_with("https://")
    }
}

pub struct DuckDb {
    pub conn: Arc<Mutex<Connection>>,
    pub interrupt: Arc<duckdb::InterruptHandle>,
}

pub fn init(cfg: &Config) -> Result<DuckDb, String> {
    let conn = Connection::open_in_memory().map_err(|e| format!("open duckdb: {e}"))?;

    for sql in [
        format!("SET memory_limit='{}'", cfg.memory_limit),
        format!("SET threads={}", cfg.threads),
        "SET autoinstall_known_extensions=true".into(),
        "SET autoload_known_extensions=true".into(),
        format!("SET s3_endpoint='{}'", cfg.s3_host_port()),
        "SET s3_url_style='path'".into(),
        format!("SET s3_use_ssl={}", cfg.s3_use_ssl()),
        format!("SET s3_access_key_id='{}'", cfg.s3_access_key),
        format!("SET s3_secret_access_key='{}'", cfg.s3_secret_key),
    ] {
        conn.execute_batch(&sql)
            .map_err(|e| format!("config SQL failed ({sql}): {e}"))?;
    }

    // extension setup must precede ATTACH: nested autoinstall inside
    // ducklake's ATTACH does not happen. Failures warn and continue — the
    // ATTACH loop below reports the degraded state.
    for sql in [
        "INSTALL postgres; LOAD postgres;",
        "INSTALL ducklake; LOAD ducklake;",
        "INSTALL httpfs; LOAD httpfs;",
    ] {
        match conn.execute_batch(sql) {
            Ok(()) => {}
            Err(e) => eprintln!("[catalog] WARN {sql} failed, continuing: {e}"),
        }
    }

    // Batch D (SigV4): when S3 credentials are configured, httpfs signs
    // every request — staging reads AND DuckLake data-file writes. An
    // httpfs S3 secret scopes to this connection only; empty creds keep
    // the anonymous fallback for not-yet-locked-down stacks.
    if !cfg.s3_access_key.is_empty() {
        let secret_sql = format!(
            "CREATE OR REPLACE SECRET phoenix_s3 (TYPE S3, KEY_ID '{}', SECRET '{}', REGION 'us-east-1', ENDPOINT '{}', USE_SSL {}, URL_STYLE 'path');",
            cfg.s3_access_key,
            cfg.s3_secret_key,
            cfg.s3_host_port(),
            cfg.s3_use_ssl()
        );
        match conn.execute_batch(&secret_sql) {
            Ok(()) => eprintln!("[catalog] s3 credential secret created (signed requests)"),
            Err(e) => eprintln!("[catalog] WARN s3 secret failed: {e}"),
        }
    }

    for catalog in ["landing", "refining", "reporting"] {
        // "postgres:" prefix (not the legacy "postgresql:") — DuckLake in
        // DuckDB 2.x resolves the metadata connection through the renamed
        // postgres/postgres_scanner extension. METADATA_SCHEMA separates the
        // three catalogs inside the one Postgres database (04-postgres-ducklake.md).
        let sql = format!(
            "ATTACH IF NOT EXISTS 'ducklake:postgres:dbname={db} user={user} password={pass} host={host} port={port}' AS {catalog} (DATA_PATH 's3://{bucket}/{catalog}/', METADATA_SCHEMA 'ducklake_{catalog}');",
            db = cfg.postgres_db,
            user = cfg.postgres_user,
            pass = cfg.postgres_password,
            host = cfg.postgres_host,
            port = cfg.postgres_port,
            bucket = cfg.s3_bucket,
        );
        match conn.execute_batch(&sql) {
            Ok(()) => println!("[catalog] attached {catalog} (ducklake on postgres + s3)"),
            Err(e) => eprintln!("[catalog] WARN attach {catalog} failed, continuing: {e}"),
        }
    }

    // interrupt_handle() already returns an Arc
    let interrupt = conn.interrupt_handle();
    Ok(DuckDb {
        conn: Arc::new(Mutex::new(conn)),
        interrupt,
    })
}
