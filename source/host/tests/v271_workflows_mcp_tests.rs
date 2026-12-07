use std::collections::HashMap;
use std::ffi::{c_void, CStr, CString};
use std::sync::{Arc, Mutex};

use axum::extract::{Path, Query};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use mahayana_app_host::{
    fabushi_host_create, fabushi_host_destroy, fabushi_host_dispatch, fabushi_host_free_string,
    fabushi_host_poll_events,
};
use serde_json::{json, Value};
use tempfile::tempdir;

unsafe fn dispatch(handle: *mut c_void, payload: &Value) -> Value {
    let req_c = CString::new(payload.to_string()).unwrap();
    let ptr = unsafe { fabushi_host_dispatch(handle, req_c.as_ptr()) };
    assert!(!ptr.is_null(), "fabushi_host_dispatch returned NULL");
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    unsafe { fabushi_host_free_string(ptr) };
    serde_json::from_str(&text).unwrap()
}

unsafe fn poll_events(handle: *mut c_void, max_count: u32, timeout_ms: u32) -> Vec<Value> {
    let ptr = unsafe { fabushi_host_poll_events(handle, max_count, timeout_ms) };
    assert!(!ptr.is_null(), "fabushi_host_poll_events returned NULL");
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    unsafe { fabushi_host_free_string(ptr) };
    let val: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(val["ok"], true, "poll_events failed: {val}");
    val["result"]["events"]
        .as_array()
        .cloned()
        .unwrap_or_default()
}

unsafe fn create_authenticated_host(storage_dir: &std::path::Path, base_url: &str) -> *mut c_void {
    let cfg_c = CString::new(
        json!({
            "app_data_dir": storage_dir.to_string_lossy(),
            "server_url": base_url,
            "http_timeout_secs": 5,
            "test_mode": true,
        })
        .to_string(),
    )
    .unwrap();
    let host = unsafe { fabushi_host_create(cfg_c.as_ptr()) };
    assert!(!host.is_null(), "fabushi_host_create returned NULL");
    let auth = unsafe {
        dispatch(
            host,
            &json!({
                "id": "auth-set",
                "method": "session.setAuthSession",
                "params": {
                    "user_id": 901,
                    "username": "wf_operator",
                    "session_id": "sess-wf-901",
                    "token": "tok-v271-workflows-secret",
                    "first_name": "Operator"
                }
            }),
        )
    };
    assert_eq!(auth["ok"], true, "setAuthSession failed: {auth}");
    host
}

#[derive(Default)]
struct WorkflowLoopbackState {
    workflows: HashMap<String, Value>,
    runs: HashMap<String, Value>,
    cron_jobs: HashMap<String, Value>,
    preview_requests: Vec<Value>,
}

#[test]
fn test_workflows_crud_trigger_run_human_checkpoint_resume_and_events() {
    let dir = tempdir().unwrap();
    let state = Arc::new(Mutex::new(WorkflowLoopbackState::default()));

    let server_rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let state_for_routes = Arc::clone(&state);
    let addr = server_rt.block_on(async move {
        let s_list = Arc::clone(&state_for_routes);
        let s_create = Arc::clone(&state_for_routes);
        let s_get = Arc::clone(&state_for_routes);
        let s_update = Arc::clone(&state_for_routes);
        let s_delete = Arc::clone(&state_for_routes);
        let s_run = Arc::clone(&state_for_routes);
        let s_pause = Arc::clone(&state_for_routes);
        let s_resume_sched = Arc::clone(&state_for_routes);
        let s_list_runs = Arc::clone(&state_for_routes);
        let s_get_run = Arc::clone(&state_for_routes);
        let s_resume_run = Arc::clone(&state_for_routes);

        let app = Router::new()
            .route(
                "/api/v1/fabushi/workflows",
                get(move |headers: HeaderMap| {
                    let st = Arc::clone(&s_list);
                    async move {
                        assert_eq!(
                            headers
                                .get("authorization")
                                .and_then(|v| v.to_str().ok()),
                            Some("Bearer tok-v271-workflows-secret")
                        );
                        let guard = st.lock().unwrap();
                        let list: Vec<Value> = guard.workflows.values().cloned().collect();
                        Json(json!({
                            "workflows": list,
                            "total": list.len(),
                            "runtime": "fabushi_internal"
                        }))
                    }
                })
                .post(move |headers: HeaderMap, Json(body): Json<Value>| {
                    let st = Arc::clone(&s_create);
                    async move {
                        assert_eq!(
                            headers
                                .get("authorization")
                                .and_then(|v| v.to_str().ok()),
                            Some("Bearer tok-v271-workflows-secret")
                        );
                        let wf_id = body
                            .get("workflow_id")
                            .and_then(Value::as_str)
                            .unwrap_or("wf_monthly_tax")
                            .to_string();
                        let name = body
                            .get("name")
                            .and_then(Value::as_str)
                            .unwrap_or("Monthly Tax")
                            .to_string();
                        let rec = json!({
                            "id": wf_id,
                            "workflow_id": wf_id,
                            "name": name,
                            "description": body.get("description").and_then(Value::as_str).unwrap_or(""),
                            "mode": body.get("mode").and_then(Value::as_str).unwrap_or("zero_token_script"),
                            "execution_mode": body.get("mode").and_then(Value::as_str).unwrap_or("zero_token_script"),
                            "runtime": "fabushi_internal",
                            "enabled": true,
                            "version": 1,
                            "created_at_ms": 1765000000000_i64,
                            "updated_at_ms": 1765000000000_i64,
                            "next_run_at_ms": 1767229200000_i64,
                            "next_run_formatted": "2026-01-01T09:00:00+08:00",
                            "workflow": {
                                "workflow_id": wf_id,
                                "name": name,
                                "version": 1,
                                "description": "",
                                "nodes": [
                                    { "id": "trig", "title": "Schedule", "kind": { "type": "trigger", "source": "schedule" } },
                                    { "id": "run_1", "title": "Run Script", "kind": { "type": "run", "ops": [] } }
                                ]
                            }
                        });
                        st.lock().unwrap().workflows.insert(wf_id, rec.clone());
                        (StatusCode::CREATED, Json(rec))
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/workflows/validate",
                post(|Json(body): Json<Value>| async move {
                    let has_launchctl = body.to_string().contains("launchctl");
                    if has_launchctl {
                        Json(json!({
                            "valid": false,
                            "issues": [{ "code": "external_os_scheduler_forbidden", "message": "External OS schedulers are forbidden" }]
                        }))
                    } else {
                        Json(json!({ "valid": true, "issues": [] }))
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/workflows/{id}",
                get(move |Path(id): Path<String>| {
                    let st = Arc::clone(&s_get);
                    async move {
                        let guard = st.lock().unwrap();
                        match guard.workflows.get(&id) {
                            Some(wf) => (StatusCode::OK, Json(wf.clone())),
                            None => (StatusCode::NOT_FOUND, Json(json!({ "error": "not_found" }))),
                        }
                    }
                })
                .put(move |Path(id): Path<String>, Json(body): Json<Value>| {
                    let st = Arc::clone(&s_update);
                    async move {
                        let mut guard = st.lock().unwrap();
                        if let Some(wf) = guard.workflows.get_mut(&id) {
                            if let Some(name) = body.get("name").and_then(Value::as_str) {
                                wf["name"] = json!(name);
                            }
                            wf["version"] = json!(2);
                            (StatusCode::OK, Json(wf.clone()))
                        } else {
                            (StatusCode::NOT_FOUND, Json(json!({ "error": "not_found" })))
                        }
                    }
                })
                .delete(move |Path(id): Path<String>| {
                    let st = Arc::clone(&s_delete);
                    async move {
                        let removed = st.lock().unwrap().workflows.remove(&id).is_some();
                        Json(json!({ "deleted": removed, "workflow_id": id }))
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/workflows/{id}/pause",
                post(move |Path(id): Path<String>| {
                    let st = Arc::clone(&s_pause);
                    async move {
                        let mut guard = st.lock().unwrap();
                        if let Some(wf) = guard.workflows.get_mut(&id) {
                            wf["enabled"] = json!(false);
                            (StatusCode::OK, Json(wf.clone()))
                        } else {
                            (StatusCode::NOT_FOUND, Json(json!({ "error": "not_found" })))
                        }
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/workflows/{id}/resume",
                post(move |Path(id): Path<String>| {
                    let st = Arc::clone(&s_resume_sched);
                    async move {
                        let mut guard = st.lock().unwrap();
                        if let Some(wf) = guard.workflows.get_mut(&id) {
                            wf["enabled"] = json!(true);
                            (StatusCode::OK, Json(wf.clone()))
                        } else {
                            (StatusCode::NOT_FOUND, Json(json!({ "error": "not_found" })))
                        }
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/workflows/{id}/run",
                post(move |Path(id): Path<String>, Json(body): Json<Value>| {
                    let st = Arc::clone(&s_run);
                    async move {
                        let dry_run = body.get("dry_run").and_then(Value::as_bool).unwrap_or(false);
                        let scenario = body
                            .get("inputs")
                            .and_then(|v| v.get("scenario"))
                            .and_then(Value::as_str)
                            .unwrap_or("approval");
                        let (run_id, status, pending_approval, pending_takeover) = match scenario {
                            "takeover" => (
                                "run_takeover_1",
                                "paused_for_takeover",
                                Value::Null,
                                json!({
                                    "run_id": "run_takeover_1",
                                    "node_id": "browser_login",
                                    "reason": "Complete MFA login on billing portal",
                                    "page_url": "https://portal.example.com/mfa",
                                    "checkpoint_kind": "login_wall",
                                    "step_index": 2
                                }),
                            ),
                            "cancel_target" => (
                                "run_cancel_1",
                                "paused_for_approval",
                                json!("Awaiting confirmation before export"),
                                Value::Null,
                            ),
                            _ => (
                                "run_approval_1",
                                "paused_for_approval",
                                json!("Confirm monthly filing submission"),
                                Value::Null,
                            ),
                        };
                        let report = json!({
                            "run_id": run_id,
                            "workflow_id": id,
                            "runtime": "fabushi_internal",
                            "status": status,
                            "dry_run": dry_run,
                            "trigger_source": "manual",
                            "llm_tokens_used": 0,
                            "steps_executed": 1,
                            "steps_skipped": 0,
                            "steps_replayed_from_checkpoint": 0,
                            "started_at_ms": 1765000010000_i64,
                            "duration_ms": 18,
                            "step_outputs": {},
                            "traces": [],
                            "pending_takeover": pending_takeover,
                            "pending_approval_reason": pending_approval,
                            "pending_event_key": Value::Null,
                            "resume_after_ms": Value::Null,
                            "error": Value::Null
                        });
                        st.lock().unwrap().runs.insert(run_id.to_string(), report.clone());
                        Json(report)
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/workflows/{id}/runs",
                get(move |Path(id): Path<String>| {
                    let st = Arc::clone(&s_list_runs);
                    async move {
                        let guard = st.lock().unwrap();
                        let runs: Vec<Value> = guard
                            .runs
                            .values()
                            .filter(|r| r["workflow_id"].as_str() == Some(id.as_str()))
                            .cloned()
                            .collect();
                        Json(json!({
                            "workflow_id": id,
                            "runs": runs,
                            "total": runs.len()
                        }))
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/workflows/runs/{run_id}",
                get(move |Path(run_id): Path<String>| {
                    let st = Arc::clone(&s_get_run);
                    async move {
                        let guard = st.lock().unwrap();
                        match guard.runs.get(&run_id) {
                            Some(run) => (StatusCode::OK, Json(run.clone())),
                            None => (StatusCode::NOT_FOUND, Json(json!({ "error": "run_not_found" }))),
                        }
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/workflows/runs/{run_id}/resume",
                post(move |Path(run_id): Path<String>, Json(body): Json<Value>| {
                    let st = Arc::clone(&s_resume_run);
                    async move {
                        let action = body.get("action").and_then(Value::as_str).unwrap_or("");
                        let mut guard = st.lock().unwrap();
                        if let Some(run) = guard.runs.get_mut(&run_id) {
                            let new_status = match action {
                                "approve" | "takeover_completed" | "event_received" | "sleep_elapsed" => "completed",
                                "reject" => "cancelled",
                                _ => "failed",
                            };
                            run["status"] = json!(new_status);
                            run["pending_takeover"] = Value::Null;
                            run["pending_approval_reason"] = Value::Null;
                            run["steps_replayed_from_checkpoint"] = json!(1);
                            run["llm_tokens_used"] = json!(0);
                            run["resume_action_echo"] = json!(action);
                            if let Some(idx) = body.get("resume_step_index") {
                                run["resume_step_index_echo"] = idx.clone();
                            }
                            (StatusCode::OK, Json(run.clone()))
                        } else {
                            (StatusCode::NOT_FOUND, Json(json!({ "error": "run_not_found" })))
                        }
                    }
                }),
            );

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let local_addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
        local_addr
    });

    unsafe {
        let host = create_authenticated_host(dir.path(), &format!("http://{addr}"));
        // Drain any auth/connection startup events before workflow assertions.
        let _ = poll_events(host, 64, 10);

        // 1. Create workflow
        let created = dispatch(
            host,
            &json!({
                "id": "wf-1",
                "method": "workflows.create",
                "params": {
                    "workflow_id": "wf_monthly_tax",
                    "name": "Monthly Tax Zero-Token",
                    "mode": "zero_token_script",
                    "interpreter": "sh",
                    "inline_script": "echo ok",
                    "schedule_cron": "0 9 1 * *",
                    "timezone": "Asia/Shanghai"
                }
            }),
        );
        assert_eq!(created["ok"], true, "workflows.create failed: {created}");
        assert_eq!(created["result"]["workflow_id"], "wf_monthly_tax");

        // 2. List, Get, Update, Pause, Resume schedule, Validate
        let listed = dispatch(host, &json!({ "id": "wf-2", "method": "workflows.list", "params": {} }));
        assert_eq!(listed["ok"], true);
        assert_eq!(listed["result"]["total"], 1);

        let fetched = dispatch(
            host,
            &json!({ "id": "wf-3", "method": "workflows.get", "params": { "workflow_id": "wf_monthly_tax" } }),
        );
        assert_eq!(fetched["ok"], true);
        assert_eq!(fetched["result"]["name"], "Monthly Tax Zero-Token");

        let updated = dispatch(
            host,
            &json!({
                "id": "wf-4",
                "method": "workflows.update",
                "params": { "workflow_id": "wf_monthly_tax", "name": "Monthly Tax v2" }
            }),
        );
        assert_eq!(updated["ok"], true);
        assert_eq!(updated["result"]["version"], 2);

        let paused = dispatch(
            host,
            &json!({ "id": "wf-5", "method": "workflows.pause", "params": { "workflow_id": "wf_monthly_tax" } }),
        );
        assert_eq!(paused["ok"], true);
        assert_eq!(paused["result"]["enabled"], false);

        let resumed_sched = dispatch(
            host,
            &json!({ "id": "wf-6", "method": "workflows.resumeSchedule", "params": { "workflow_id": "wf_monthly_tax" } }),
        );
        assert_eq!(resumed_sched["ok"], true);
        assert_eq!(resumed_sched["result"]["enabled"], true);

        let validated = dispatch(
            host,
            &json!({
                "id": "wf-7",
                "method": "workflows.validate",
                "params": { "name": "Clean", "schedule_cron": "0 9 1 * *", "timezone": "UTC" }
            }),
        );
        assert_eq!(validated["ok"], true);
        assert_eq!(validated["result"]["valid"], true);

        // 3. Trigger run -> paused_for_approval -> resumeRun(approve) + verify EVENT_WORKFLOW_RUN_UPDATED
        let run_approval = dispatch(
            host,
            &json!({
                "id": "wf-8",
                "method": "workflows.run",
                "params": {
                    "workflow_id": "wf_monthly_tax",
                    "dry_run": false,
                    "inputs": { "scenario": "approval" }
                }
            }),
        );
        assert_eq!(run_approval["ok"], true);
        assert_eq!(run_approval["result"]["status"], "paused_for_approval");

        let events_after_run = poll_events(host, 32, 50);
        assert!(
            events_after_run.iter().any(|ev| {
                ev["type"] == "workflowRunUpdated"
                    && ev["payload"]["run_id"] == "run_approval_1"
                    && ev["payload"]["status"] == "paused_for_approval"
            }),
            "expected workflowRunUpdated after workflows.run, got: {events_after_run:?}"
        );

        let approved = dispatch(
            host,
            &json!({
                "id": "wf-9",
                "method": "workflows.resumeRun",
                "params": {
                    "run_id": "run_approval_1",
                    "action": "approve",
                    "payload": { "operator": "ios" }
                }
            }),
        );
        assert_eq!(approved["ok"], true, "resumeRun(approve) failed: {approved}");
        assert_eq!(approved["result"]["status"], "completed");
        assert_eq!(approved["result"]["llm_tokens_used"], 0);

        let events_after_approve = poll_events(host, 32, 50);
        assert!(
            events_after_approve.iter().any(|ev| {
                ev["type"] == "workflowRunUpdated"
                    && ev["payload"]["run_id"] == "run_approval_1"
                    && ev["payload"]["status"] == "completed"
            }),
            "expected workflowRunUpdated after approve"
        );

        // 4. Trigger run -> HumanCheckpoint paused_for_takeover -> resumeRun(takeover_completed)
        let run_takeover = dispatch(
            host,
            &json!({
                "id": "wf-10",
                "method": "workflows.run",
                "params": {
                    "workflow_id": "wf_monthly_tax",
                    "inputs": { "scenario": "takeover" }
                }
            }),
        );
        assert_eq!(run_takeover["ok"], true);
        assert_eq!(run_takeover["result"]["status"], "paused_for_takeover");
        assert_eq!(
            run_takeover["result"]["pending_takeover"]["page_url"],
            "https://portal.example.com/mfa"
        );

        let resumed_takeover = dispatch(
            host,
            &json!({
                "id": "wf-11",
                "method": "workflows.resumeRun",
                "params": {
                    "run_id": "run_takeover_1",
                    "action": "takeover_completed",
                    "resume_step_index": 2,
                    "payload": { "note": "MFA verified on iPhone" }
                }
            }),
        );
        assert_eq!(resumed_takeover["ok"], true);
        assert_eq!(resumed_takeover["result"]["status"], "completed");
        assert_eq!(resumed_takeover["result"]["resume_action_echo"], "takeover_completed");
        assert_eq!(resumed_takeover["result"]["resume_step_index_echo"], 2);

        // 5. listRuns, getRun, cancelRun fallback to resume(reject)
        let run_cancel = dispatch(
            host,
            &json!({
                "id": "wf-12",
                "method": "workflows.run",
                "params": {
                    "workflow_id": "wf_monthly_tax",
                    "inputs": { "scenario": "cancel_target" }
                }
            }),
        );
        assert_eq!(run_cancel["ok"], true);

        let runs_list = dispatch(
            host,
            &json!({ "id": "wf-13", "method": "workflows.listRuns", "params": { "workflow_id": "wf_monthly_tax", "limit": 10 } }),
        );
        assert_eq!(runs_list["ok"], true);
        assert_eq!(runs_list["result"]["total"], 3);

        let run_detail = dispatch(
            host,
            &json!({ "id": "wf-14", "method": "workflows.getRun", "params": { "run_id": "run_cancel_1" } }),
        );
        assert_eq!(run_detail["ok"], true);
        assert_eq!(run_detail["result"]["run_id"], "run_cancel_1");

        let cancelled = dispatch(
            host,
            &json!({ "id": "wf-15", "method": "workflows.cancelRun", "params": { "run_id": "run_cancel_1", "reason": "operator_stop" } }),
        );
        assert_eq!(cancelled["ok"], true, "cancelRun failed: {cancelled}");
        assert_eq!(cancelled["result"]["status"], "cancelled");

        // 6. Delete workflow
        let deleted = dispatch(
            host,
            &json!({ "id": "wf-16", "method": "workflows.delete", "params": { "workflow_id": "wf_monthly_tax" } }),
        );
        assert_eq!(deleted["ok"], true);
        assert_eq!(deleted["result"]["deleted"], true);

        fabushi_host_destroy(host);
    }
}

#[test]
fn test_workflows_cron_preview_validation_unified_cron_and_offline_cache() {
    let dir = tempdir().unwrap();
    let state = Arc::new(Mutex::new(WorkflowLoopbackState::default()));

    let server_rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let state_for_routes = Arc::clone(&state);
    let addr = server_rt.block_on(async move {
        let s_preview = Arc::clone(&state_for_routes);
        let s_cron_list = Arc::clone(&state_for_routes);
        let s_cron_create = Arc::clone(&state_for_routes);
        let s_cron_update = Arc::clone(&state_for_routes);
        let s_cron_delete = Arc::clone(&state_for_routes);

        let app = Router::new()
            .route(
                "/api/v1/fabushi/schedules/preview",
                post(move |Json(body): Json<Value>| {
                    let st = Arc::clone(&s_preview);
                    async move {
                        st.lock().unwrap().preview_requests.push(body.clone());
                        let expr = body
                            .get("expression")
                            .or_else(|| body.get("cron"))
                            .and_then(Value::as_str)
                            .unwrap_or("0 9 1 * *");
                        let tz = body
                            .get("timezone")
                            .and_then(Value::as_str)
                            .unwrap_or("UTC");
                        Json(json!({
                            "schedule": { "kind": "cron", "expression": expr, "timezone": tz },
                            "count": 3,
                            "runs": [
                                { "timestamp_ms": 1767229200000_i64, "rfc3339": "2026-01-01T09:00:00+08:00", "timezone": tz },
                                { "timestamp_ms": 1769907600000_i64, "rfc3339": "2026-02-01T09:00:00+08:00", "timezone": tz },
                                { "timestamp_ms": 1772326800000_i64, "rfc3339": "2026-03-01T09:00:00+08:00", "timezone": tz }
                            ]
                        }))
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/cron",
                get(move || {
                    let st = Arc::clone(&s_cron_list);
                    async move {
                        let jobs: Vec<Value> = st.lock().unwrap().cron_jobs.values().cloned().collect();
                        Json(json!({ "jobs": jobs, "total": jobs.len() }))
                    }
                })
                .post(move |Json(body): Json<Value>| {
                    let st = Arc::clone(&s_cron_create);
                    async move {
                        let job_id = body
                            .get("job_id")
                            .and_then(Value::as_str)
                            .unwrap_or("cron_zero_1")
                            .to_string();
                        let job = json!({
                            "job_id": job_id,
                            "id": job_id,
                            "workflow_id": job_id,
                            "name": body.get("name").and_then(Value::as_str).unwrap_or("Morning Digest"),
                            "schedule": body.get("schedule").and_then(Value::as_str).unwrap_or("0 9 * * 1-5"),
                            "timezone": body.get("timezone").and_then(Value::as_str).unwrap_or("Asia/Shanghai"),
                            "execution_mode": "zero_token_script",
                            "runtime": "fabushi_internal",
                            "enabled": body.get("enabled").and_then(Value::as_bool).unwrap_or(true),
                            "version": 1,
                            "created_at_ms": 1765000000000_i64,
                            "updated_at_ms": 1765000000000_i64
                        });
                        st.lock().unwrap().cron_jobs.insert(job_id, job.clone());
                        (StatusCode::CREATED, Json(job))
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/cron/{id}",
                put(move |Path(id): Path<String>, Json(body): Json<Value>| {
                    let st = Arc::clone(&s_cron_update);
                    async move {
                        let mut guard = st.lock().unwrap();
                        if let Some(job) = guard.cron_jobs.get_mut(&id) {
                            if let Some(enabled) = body.get("enabled").and_then(Value::as_bool) {
                                job["enabled"] = json!(enabled);
                            }
                            (StatusCode::OK, Json(job.clone()))
                        } else {
                            (StatusCode::NOT_FOUND, Json(json!({ "error": "cron_not_found" })))
                        }
                    }
                })
                .delete(move |Path(id): Path<String>| {
                    let st = Arc::clone(&s_cron_delete);
                    async move {
                        let removed = st.lock().unwrap().cron_jobs.remove(&id).is_some();
                        Json(json!({ "deleted": removed, "job_id": id }))
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/cron/{id}/run",
                post(|Path(id): Path<String>| async move {
                    Json(json!({
                        "run_id": "cron_run_1",
                        "job_id": id,
                        "workflow_id": id,
                        "status": "completed",
                        "llm_tokens_used": 0,
                        "response_text": "CRON_REAL_SCRIPT_RAN"
                    }))
                }),
            )
            .route(
                "/api/v1/fabushi/cron/{id}/history",
                get(|Path(id): Path<String>| async move {
                    Json(json!({
                        "job_id": id,
                        "runs": [{ "run_id": "cron_run_1", "status": "completed", "llm_tokens_used": 0 }],
                        "total": 1
                    }))
                }),
            );

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let local_addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
        local_addr
    });

    unsafe {
        let host = create_authenticated_host(dir.path(), &format!("http://{addr}"));

        // 1. Local pure-Rust 5-field cron validation rejects malformed expressions BEFORE hitting network
        let bad_preview = dispatch(
            host,
            &json!({
                "id": "cron-bad",
                "method": "workflows.previewSchedule",
                "params": { "expression": "60 25 * * *", "timezone": "UTC", "count": 3 }
            }),
        );
        assert_eq!(bad_preview["ok"], false);
        assert_eq!(bad_preview["error"]["code"], "invalid_arguments");
        assert_eq!(state.lock().unwrap().preview_requests.len(), 0);

        // 2. Valid 5-field cron preview hits `/api/v1/fabushi/schedules/preview`
        let preview = dispatch(
            host,
            &json!({
                "id": "cron-preview",
                "method": "workflows.previewSchedule",
                "params": { "expression": "0 9 1 * *", "timezone": "Asia/Shanghai", "count": 3 }
            }),
        );
        assert_eq!(preview["ok"], true, "previewSchedule failed: {preview}");
        assert_eq!(preview["result"]["count"], 3);
        assert_eq!(state.lock().unwrap().preview_requests.len(), 1);

        // 3. Unified cron CRUD (`createCron`, `listCron`, `toggleCron`, `cronRun`, `cronHistory`, `deleteCron`)
        let created = dispatch(
            host,
            &json!({
                "id": "cron-create",
                "method": "workflows.createCron",
                "params": {
                    "job_id": "cron_zero_1",
                    "name": "Weekday Briefing",
                    "schedule": "0 9 * * 1-5",
                    "timezone": "Asia/Shanghai",
                    "execution_mode": "zero_token_script",
                    "interpreter": "sh",
                    "inline_script": "echo hi"
                }
            }),
        );
        assert_eq!(created["ok"], true);
        assert_eq!(created["result"]["job_id"], "cron_zero_1");

        let listed = dispatch(host, &json!({ "id": "cron-list", "method": "workflows.listCron", "params": {} }));
        assert_eq!(listed["ok"], true);
        assert_eq!(listed["result"]["total"], 1);

        let toggled = dispatch(
            host,
            &json!({
                "id": "cron-toggle",
                "method": "workflows.toggleCron",
                "params": { "job_id": "cron_zero_1", "enabled": false }
            }),
        );
        assert_eq!(toggled["ok"], true);
        assert_eq!(toggled["result"]["enabled"], false);

        let ran = dispatch(
            host,
            &json!({ "id": "cron-run", "method": "workflows.cronRun", "params": { "job_id": "cron_zero_1" } }),
        );
        assert_eq!(ran["ok"], true);
        assert_eq!(ran["result"]["llm_tokens_used"], 0);

        let history = dispatch(
            host,
            &json!({ "id": "cron-hist", "method": "workflows.cronHistory", "params": { "job_id": "cron_zero_1", "limit": 10 } }),
        );
        assert_eq!(history["ok"], true);
        assert_eq!(history["result"]["total"], 1);

        // Create and delete a second cron job to cover workflows.deleteCron while keeping cron_zero_1 cached.
        let created_temp = dispatch(
            host,
            &json!({
                "id": "cron-create-temp",
                "method": "workflows.createCron",
                "params": {
                    "job_id": "cron_temp_delete",
                    "name": "Temp Cron",
                    "schedule": "@daily",
                    "timezone": "UTC",
                    "execution_mode": "zero_token_script",
                    "interpreter": "sh",
                    "inline_script": "echo temp"
                }
            }),
        );
        assert_eq!(created_temp["ok"], true);
        let deleted_temp = dispatch(
            host,
            &json!({ "id": "cron-delete-temp", "method": "workflows.deleteCron", "params": { "job_id": "cron_temp_delete" } }),
        );
        assert_eq!(deleted_temp["ok"], true);
        assert_eq!(deleted_temp["result"]["deleted"], true);

        // Refresh cron cache while server is live, then shut down loopback server to verify offline read cache + local preview!
        let live_list = dispatch(host, &json!({ "id": "cron-list-cache", "method": "workflows.listCron", "params": {} }));
        assert_eq!(live_list["ok"], true);

        drop(server_rt);

        let offline_list = dispatch(host, &json!({ "id": "cron-list-offline", "method": "workflows.listCron", "params": {} }));
        assert_eq!(offline_list["ok"], true, "expected cached cron list while offline: {offline_list}");
        assert_eq!(offline_list["result"]["_cached"], true);
        assert_eq!(offline_list["result"]["total"], 1);

        let offline_preview = dispatch(
            host,
            &json!({
                "id": "cron-preview-offline",
                "method": "workflows.previewSchedule",
                "params": { "expression": "*/15 * * * *", "timezone": "UTC", "count": 4 }
            }),
        );
        assert_eq!(offline_preview["ok"], true);
        assert_eq!(offline_preview["result"]["local_fallback"], true);
        assert_eq!(offline_preview["result"]["count"], 4);

        // Clearing session wipes account-scoped v271_kv_cache!
        let cleared = dispatch(host, &json!({ "id": "sess-clear", "method": "session.clearSession", "params": {} }));
        assert_eq!(cleared["ok"], true);

        let after_clear = dispatch(host, &json!({ "id": "cron-after-clear", "method": "workflows.listCron", "params": {} }));
        assert_eq!(after_clear["ok"], false, "offline cache must be wiped after session.clearSession");

        fabushi_host_destroy(host);
    }
}

#[test]
fn test_mcp_v271_list_audit_list_connectors_and_call_connector_tool() {
    let dir = tempdir().unwrap();

    let server_rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let addr = server_rt.block_on(async {
        let app = Router::new()
            .route(
                "/api/v1/mcp/audit",
                get(|headers: HeaderMap, Query(q): Query<HashMap<String, String>>| async move {
                    assert_eq!(
                        headers.get("authorization").and_then(|v| v.to_str().ok()),
                        Some("Bearer tok-v271-workflows-secret")
                    );
                    assert_eq!(q.get("limit").map(String::as_str), Some("25"));
                    Json(json!({
                        "entries": [
                            {
                                "audit_id": "aud_101",
                                "user_id": 901,
                                "client_id": "cli_claude",
                                "family_id": "fam_901",
                                "session_id": "mcp_sess_1",
                                "tool_name": "call_connector_tool",
                                "target_node_id": Value::Null,
                                "args_summary": "{\"connector\":\"connector:github\",\"tool_name\":\"github_list_issues\"}",
                                "ok": true,
                                "error_code": Value::Null,
                                "duration_ms": 48,
                                "created_at_ms": 1765000100000_i64
                            },
                            {
                                "audit_id": "aud_102",
                                "user_id": 901,
                                "client_id": "cli_claude",
                                "family_id": "fam_901",
                                "session_id": "mcp_sess_1",
                                "tool_name": "list_connectors",
                                "target_node_id": Value::Null,
                                "args_summary": "{}",
                                "ok": true,
                                "error_code": Value::Null,
                                "duration_ms": 12,
                                "created_at_ms": 1765000090000_i64
                            }
                        ],
                        "total": 2
                    }))
                }),
            )
            .route(
                "/mcp",
                post(|headers: HeaderMap, Json(body): Json<Value>| async move {
                    assert_eq!(
                        headers.get("mcp-protocol-version").and_then(|v| v.to_str().ok()),
                        Some("2025-11-25")
                    );
                    let id = body.get("id").cloned().unwrap_or(json!("1"));
                    let method = body.get("method").and_then(Value::as_str).unwrap_or("");
                    assert_eq!(method, "tools/call");
                    let tool_name = body["params"]["name"].as_str().unwrap_or("");
                    match tool_name {
                        "list_connectors" => {
                            let inv = json!({
                                "connectors": [
                                    {
                                        "app_id": "connector:github",
                                        "slug": "github",
                                        "name": "GitHub",
                                        "kind": "connector",
                                        "status": "connected",
                                        "health_state": "healthy",
                                        "requires_reauth": false,
                                        "account_label": "@octocat",
                                        "transport": "http",
                                        "remote_executable": true,
                                        "tool_count": 2,
                                        "tools": [
                                            { "name": "github_list_issues", "upstream_name": "list_issues", "description": "[GitHub] List issues" },
                                            { "name": "github_get_pr", "upstream_name": "get_pr", "description": "[GitHub] Get pull request" }
                                        ]
                                    },
                                    {
                                        "app_id": "plugin:linear",
                                        "slug": "linear",
                                        "name": "Linear",
                                        "kind": "plugin",
                                        "status": "connected",
                                        "health_state": "healthy",
                                        "requires_reauth": false,
                                        "transport": "streamable_http",
                                        "remote_executable": true,
                                        "tool_count": 1,
                                        "tools": [
                                            { "name": "linear__create_issue", "upstream_name": "create_issue", "description": "[Linear] Create issue" }
                                        ]
                                    }
                                ],
                                "total": 2,
                                "connected_remote_count": 2,
                                "exposed_tool_count": 3
                            });
                            Json(json!({
                                "jsonrpc": "2.0",
                                "id": id,
                                "result": {
                                    "content": [{ "type": "text", "text": inv.to_string() }],
                                    "isError": false
                                }
                            }))
                        }
                        "call_connector_tool" => {
                            let args = &body["params"]["arguments"];
                            let connector = args["connector"].as_str().unwrap_or("");
                            let target_tool = args["tool_name"].as_str().unwrap_or("");
                            if connector == "connector:blocked" {
                                return Json(json!({
                                    "jsonrpc": "2.0",
                                    "id": id,
                                    "error": {
                                        "code": -32003,
                                        "message": "Connector not in authorized connector allowlist"
                                    }
                                }));
                            }
                            Json(json!({
                                "jsonrpc": "2.0",
                                "id": id,
                                "result": {
                                    "content": [{ "type": "text", "text": format!("Ran {target_tool} on {connector}") }],
                                    "structuredContent": {
                                        "connector": connector,
                                        "tool": target_tool,
                                        "echo_args": args["arguments"],
                                        "issues": [{ "number": 42, "title": "v2.7.1 parity" }]
                                    },
                                    "isError": false
                                }
                            }))
                        }
                        _ => Json(json!({
                            "jsonrpc": "2.0",
                            "id": id,
                            "error": { "code": -32601, "message": "Unknown tool" }
                        })),
                    }
                }),
            );

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let local_addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
        local_addr
    });

    unsafe {
        let host = create_authenticated_host(dir.path(), &format!("http://{addr}"));

        // 1. mcp.listAudit -> GET /api/v1/mcp/audit?limit=25
        let audit = dispatch(
            host,
            &json!({
                "id": "mcp-audit-1",
                "method": "mcp.listAudit",
                "params": { "limit": 25 }
            }),
        );
        assert_eq!(audit["ok"], true, "mcp.listAudit failed: {audit}");
        assert_eq!(audit["result"]["total"], 2);
        assert_eq!(audit["result"]["entries"][0]["audit_id"], "aud_101");
        assert_eq!(audit["result"]["entries"][0]["tool_name"], "call_connector_tool");

        // 2. mcp.listConnectors -> POST /mcp tools/call list_connectors
        let conns = dispatch(
            host,
            &json!({
                "id": "mcp-conn-1",
                "method": "mcp.listConnectors",
                "params": {}
            }),
        );
        assert_eq!(conns["ok"], true, "mcp.listConnectors failed: {conns}");
        assert_eq!(conns["result"]["total"], 2);
        assert_eq!(conns["result"]["connected_remote_count"], 2);
        assert_eq!(conns["result"]["exposed_tool_count"], 3);
        assert_eq!(conns["result"]["connectors"][0]["app_id"], "connector:github");

        // 3. mcp.callConnectorTool -> POST /mcp tools/call call_connector_tool
        let call_res = dispatch(
            host,
            &json!({
                "id": "mcp-call-1",
                "method": "mcp.callConnectorTool",
                "params": {
                    "connector": "connector:github",
                    "tool_name": "github_list_issues",
                    "arguments": { "repo": "fabushi-ios", "state": "open" }
                }
            }),
        );
        assert_eq!(call_res["ok"], true, "mcp.callConnectorTool failed: {call_res}");
        assert_eq!(call_res["result"]["isError"], false);
        assert_eq!(
            call_res["result"]["structuredContent"]["issues"][0]["number"],
            42
        );

        // 4. Non-object arguments rejected fail-closed before network
        let bad_args = dispatch(
            host,
            &json!({
                "id": "mcp-call-bad",
                "method": "mcp.callConnectorTool",
                "params": {
                    "connector": "connector:github",
                    "tool_name": "github_list_issues",
                    "arguments": "not-an-object"
                }
            }),
        );
        assert_eq!(bad_args["ok"], false);
        assert_eq!(bad_args["error"]["code"], "invalid_arguments");

        // 5. JSON-RPC -32003 connector allowlist denial maps cleanly to permission_denied
        let denied = dispatch(
            host,
            &json!({
                "id": "mcp-call-denied",
                "method": "mcp.callConnectorTool",
                "params": {
                    "connector": "connector:blocked",
                    "tool_name": "secret_op",
                    "arguments": {}
                }
            }),
        );
        assert_eq!(denied["ok"], false);
        assert_eq!(denied["error"]["code"], "permission_denied");

        fabushi_host_destroy(host);
    }
}
