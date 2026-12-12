//! In-process async job registry (M1 runs a single replica on purpose —
//! see architecture/FIRST_GREEN_RUN.md). Jobs run on background threads
//! against the shared connection; cancel interrupts the running query via
//! DuckDB's interrupt handle.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;

use duckdb::Connection;
use serde_json::{json, Value};

use crate::query::{self, QueryResult};

#[derive(Clone, Copy, PartialEq)]
enum Status {
    Running,
    Cancelling,
    Succeed,
    Failed,
    Cancelled,
}

impl Status {
    fn as_str(self) -> &'static str {
        match self {
            Status::Running => "running",
            Status::Cancelling => "cancelling",
            Status::Succeed => "succeed",
            Status::Failed => "failed",
            Status::Cancelled => "cancelled",
        }
    }
}

struct JobState {
    status: Status,
    result: Option<QueryResult>,
    error: Option<String>,
    handle: Option<Arc<duckdb::InterruptHandle>>,
}

#[derive(Clone)]
pub struct Registry {
    jobs: Arc<Mutex<HashMap<String, Arc<Mutex<JobState>>>>>,
    seq: Arc<AtomicU64>,
}

impl Registry {
    pub fn new() -> Self {
        Self {
            jobs: Arc::new(Mutex::new(HashMap::new())),
            seq: Arc::new(AtomicU64::new(0)),
        }
    }

    /// Submit a job: returns the job id immediately; the query runs on a
    /// background thread holding the shared connection lock.
    pub fn submit(&self, db: Arc<Mutex<Connection>>, sql: String) -> String {
        let id = format!(
            "job_{}_{:06}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_millis())
                .unwrap_or(0),
            self.seq.fetch_add(1, Ordering::Relaxed)
        );

        let job = Arc::new(Mutex::new(JobState {
            status: Status::Running,
            result: None,
            error: None,
            handle: None,
        }));
        self.jobs.lock().unwrap().insert(id.clone(), Arc::clone(&job));

        let job_id = id.clone();
        thread::spawn(move || {
            {
                // poison-recovery: a panicked query thread must not brick
                // later jobs sharing this connection
                let conn = db.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
                // interrupt_handle() already returns an Arc
                job.lock().unwrap().handle = Some(conn.interrupt_handle());
                match query::run(&conn, &sql) {
                    Ok(result) => {
                        let mut st = job.lock().unwrap();
                        if st.status == Status::Cancelling {
                            st.status = Status::Cancelled;
                        } else {
                            st.status = Status::Succeed;
                            st.result = Some(result);
                        }
                    }
                    Err(err) => {
                        let mut st = job.lock().unwrap();
                        if st.status == Status::Cancelling {
                            st.status = Status::Cancelled;
                        } else {
                            st.status = Status::Failed;
                            st.error = Some(err);
                        }
                    }
                }
            }
            // keep terminal jobs around for polling; a size cap can come later
            let _ = job_id;
        });

        id
    }

    pub fn snapshot(&self, id: &str) -> Option<Value> {
        let jobs = self.jobs.lock().unwrap();
        let job = jobs.get(id)?;
        let st = job.lock().unwrap();
        let mut v = json!({"job_id": id, "status": st.status.as_str()});
        if let Some(result) = &st.result {
            v["result"] = serde_json::to_value(result).unwrap_or(Value::Null);
        }
        if let Some(err) = &st.error {
            v["error"] = json!(err);
        }
        Some(v)
    }

    /// Interrupt a running job. Returns the (optimistic) post-cancel status.
    pub fn cancel(&self, id: &str) -> Option<&'static str> {
        let jobs = self.jobs.lock().unwrap();
        let job = jobs.get(id)?;
        let mut st = job.lock().unwrap();
        match st.status {
            Status::Running => {
                if let Some(handle) = &st.handle {
                    handle.interrupt();
                }
                st.status = Status::Cancelling;
                Some("cancelled")
            }
            Status::Cancelling => Some("cancelled"),
            Status::Cancelled => Some("cancelled"),
            Status::Succeed => Some("succeed"),
            Status::Failed => Some("failed"),
        }
    }
}
