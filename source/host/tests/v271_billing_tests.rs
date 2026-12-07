use std::ffi::{c_void, CStr, CString};
use std::sync::{Arc, Mutex};

use axum::extract::{Path, Query, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::IntoResponse;
use axum::routing::{delete, get, patch, post, put};
use axum::{Json, Router};
use mahayana_app_host::{
    fabushi_host_create, fabushi_host_destroy, fabushi_host_dispatch, fabushi_host_free_string,
};
use serde_json::{json, Value};
use tempfile::tempdir;
use tokio::sync::oneshot;

const TEST_BEARER: &str = "tok-billing-v271-live";

unsafe fn dispatch(handle: *mut c_void, payload: &Value) -> Value {
    let req_c = CString::new(payload.to_string()).unwrap();
    let ptr = unsafe { fabushi_host_dispatch(handle, req_c.as_ptr()) };
    assert!(!ptr.is_null());
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    unsafe { fabushi_host_free_string(ptr) };
    serde_json::from_str(&text).unwrap()
}

#[derive(Default)]
struct BillingMockState {
    extra_usage_enabled: bool,
    credit_balance_micros: i64,
    plan_tier: String,
    active_credential_id: String,
    credential_label: String,
    oauth_completed_redirect: Option<String>,
    last_iap_jws: Option<String>,
    captured_start_loopback: Option<bool>,
}

fn has_valid_bearer(headers: &HeaderMap) -> bool {
    headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .map(|s| s == format!("Bearer {TEST_BEARER}"))
        .unwrap_or(false)
}

fn unauthorized_resp() -> (StatusCode, Json<Value>) {
    (
        StatusCode::UNAUTHORIZED,
        Json(json!({ "error": "unauthorized", "message": "Missing or invalid bearer token" })),
    )
}

fn build_billing_router(state: Arc<Mutex<BillingMockState>>) -> Router {
    Router::new()
        .route(
            "/api/v1/auth/login",
            post(|| async {
                Json(json!({
                    "user_id": 505,
                    "username": "billing_tester",
                    "session_id": "sess-billing-505",
                    "token": TEST_BEARER,
                    "first_name": "Billing"
                }))
            }),
        )
        .route("/api/v1/auth/logout", post(|| async { Json(json!({ "ok": true })) }))
        .route(
            "/api/v1/billing/plans",
            get(|| async {
                Json(json!({
                    "plans": [
                        {
                            "plan_id": "free",
                            "name": "Free",
                            "monthly_usd_micros": 0,
                            "monthly_cny_fen": 0,
                            "min_seats": 1,
                            "per_seat": false,
                            "extra_usage_default": false,
                            "features": ["Free inference tier"],
                            "included_models": ["fabushi-mini"],
                            "processing_fee_bps": 0,
                            "processing_fee_fixed_micros": 0
                        },
                        {
                            "plan_id": "go",
                            "name": "Fabushi Go",
                            "monthly_usd_micros": 10_000_000,
                            "monthly_cny_fen": 6800,
                            "min_seats": 1,
                            "per_seat": false,
                            "extra_usage_default": false,
                            "features": ["5h rolling, weekly & monthly allowance"],
                            "included_models": ["gpt-5", "claude-sonnet-4"],
                            "processing_fee_bps": 0,
                            "processing_fee_fixed_micros": 0
                        }
                    ],
                    "models": []
                }))
            }),
        )
        .route(
            "/api/v1/billing/summary",
            get(|headers: HeaderMap, State(st): State<Arc<Mutex<BillingMockState>>>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                let guard = st.lock().unwrap();
                Json(json!({
                    "workspace_id": "ws_505",
                    "workspace_name": "Personal Workspace",
                    "plan_tier": guard.plan_tier,
                    "currency": "USD",
                    "credit_balance_micros": guard.credit_balance_micros,
                    "credit_limit_micros": 0,
                    "invoiced_billing": false,
                    "extra_usage_enabled": guard.extra_usage_enabled,
                    "pay_sub_with_credit": false,
                    "auto_recharge": {
                        "enabled": true,
                        "trigger_usd_micros": 5_000_000,
                        "topup_usd_micros": 20_000_000
                    },
                    "subscription": {
                        "sub_id": "sub_505",
                        "workspace_id": "ws_505",
                        "subscriber_user_id": 505,
                        "plan_tier": guard.plan_tier,
                        "plan_id": guard.plan_tier,
                        "status": "active",
                        "seat_count": 1,
                        "payment_rail": "apple_iap",
                        "current_period_start_ms": 1765000000000i64,
                        "current_period_end_ms": 1767592000000i64,
                        "cancel_at_period_end": false,
                        "retry_attempt": 0,
                        "created_at_ms": 1765000000000i64,
                        "updated_at_ms": 1765000000000i64
                    },
                    "go_usage": {
                        "rolling": {
                            "status": "ok",
                            "percent": 25.0,
                            "used_ppm": 250000,
                            "limit_ppm": 1000000,
                            "resetsAt": "2026-12-07T09:00:00Z",
                            "resets_at_ms": 1796634000000i64
                        },
                        "weekly": {
                            "status": "ok",
                            "percent": 60.0,
                            "used_ppm": 600000,
                            "limit_ppm": 1000000,
                            "resetsAt": "2026-12-14T00:00:00Z",
                            "resets_at_ms": 1797206400000i64
                        },
                        "monthly": {
                            "status": "ok",
                            "percent": 40.0,
                            "used_ppm": 400000,
                            "limit_ppm": 1000000,
                            "resetsAt": "2027-01-01T00:00:00Z",
                            "resets_at_ms": 1798761600000i64
                        }
                    },
                    "invoices": [],
                    "catalog": []
                }))
                .into_response()
            }),
        )
        .route(
            "/api/v1/billing/usage/limits",
            get(|headers: HeaderMap, State(st): State<Arc<Mutex<BillingMockState>>>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                let guard = st.lock().unwrap();
                Json(json!({
                    "workspace": {
                        "id": "ws_505",
                        "name": "Personal Workspace",
                        "usageURL": "https://connect.ombhrum.com/billing/usage"
                    },
                    "go": {
                        "rolling": {
                            "status": "ok",
                            "percent": 25.0,
                            "used_ppm": 250000,
                            "limit_ppm": 1000000,
                            "resetsAt": "2026-12-07T09:00:00Z",
                            "resets_at_ms": 1796634000000i64
                        },
                        "weekly": {
                            "status": "ok",
                            "percent": 82.0,
                            "used_ppm": 820000,
                            "limit_ppm": 1000000,
                            "resetsAt": "2026-12-14T00:00:00Z",
                            "resets_at_ms": 1797206400000i64
                        },
                        "monthly": {
                            "status": "ok",
                            "percent": 40.0,
                            "used_ppm": 400000,
                            "limit_ppm": 1000000,
                            "resetsAt": "2027-01-01T00:00:00Z",
                            "resets_at_ms": 1798761600000i64
                        }
                    },
                    "budgets": [],
                    "credit_balance_micros": guard.credit_balance_micros,
                    "extra_usage_enabled": guard.extra_usage_enabled
                }))
                .into_response()
            }),
        )
        .route(
            "/api/v1/inference/go/v1/usage",
            get(|headers: HeaderMap| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({
                    "usage": {
                        "rolling": { "status": "ok", "percent": 25.0, "used_ppm": 250000, "limit_ppm": 1000000, "resetsAt": "2026-12-07T09:00:00Z", "resets_at_ms": 1796634000000i64 },
                        "weekly": { "status": "ok", "percent": 82.0, "used_ppm": 820000, "limit_ppm": 1000000, "resetsAt": "2026-12-14T00:00:00Z", "resets_at_ms": 1797206400000i64 },
                        "monthly": { "status": "ok", "percent": 40.0, "used_ppm": 400000, "limit_ppm": 1000000, "resetsAt": "2027-01-01T00:00:00Z", "resets_at_ms": 1798761600000i64 }
                    }
                }))
                .into_response()
            }),
        )
        .route(
            "/api/v1/billing/usage/export",
            get(|headers: HeaderMap, Query(q): Query<std::collections::HashMap<String, String>>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                let fmt = q.get("format").map(|s| s.as_str()).unwrap_or("json");
                if fmt == "csv" {
                    (
                        StatusCode::OK,
                        [(header::CONTENT_TYPE, "text/csv; charset=utf-8")],
                        "event_id,model_id,charged_micros\nev_1,gpt-5,1500\n",
                    )
                        .into_response()
                } else {
                    Json(json!({
                        "workspace_id": "ws_505",
                        "days": 30,
                        "rows": [{ "event_id": "ev_1", "model_id": "gpt-5", "charged_micros": 1500 }]
                    }))
                    .into_response()
                }
            }),
        )
        .route(
            "/api/v1/billing/iap/verify",
            post(
                |headers: HeaderMap,
                 State(st): State<Arc<Mutex<BillingMockState>>>,
                 Json(body): Json<Value>| async move {
                    if !has_valid_bearer(&headers) {
                        return unauthorized_resp().into_response();
                    }
                    let jws = body
                        .get("signed_transaction_info")
                        .or_else(|| body.get("jws"))
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string();
                    let mut guard = st.lock().unwrap();
                    guard.last_iap_jws = Some(jws);
                    guard.plan_tier = "go_plus".to_string();
                    Json(json!({
                        "ok": true,
                        "deduplicated": false,
                        "provider": "apple_iap",
                        "transaction_id": "2000000999888777",
                        "product_id": "fabushi.go_plus",
                        "invoice": {
                            "invoice_id": "inv_iap_1",
                            "workspace_id": "ws_505",
                            "order_id": "iap_2000000999888777",
                            "entry_kind": "subscription:go_plus:1",
                            "rail": "apple_iap",
                            "external_invoice_id": "2000000999888777",
                            "currency": "USD",
                            "subtotal_micros": 20_000_000,
                            "fee_micros": 0,
                            "total_micros": 20_000_000,
                            "status": "paid",
                            "created_at_ms": 1765000001000i64
                        }
                    }))
                    .into_response()
                },
            ),
        )
        .route(
            "/api/v1/billing/redeem",
            post(
                |headers: HeaderMap,
                 State(st): State<Arc<Mutex<BillingMockState>>>,
                 Json(body): Json<Value>| async move {
                    if !has_valid_bearer(&headers) {
                        return unauthorized_resp().into_response();
                    }
                    let code = body.get("code").and_then(Value::as_str).unwrap_or("");
                    if code == "QUOTA-402" {
                        return (
                            StatusCode::PAYMENT_REQUIRED,
                            [(header::RETRY_AFTER, "120")],
                            Json(json!({
                                "error": "provider.go-limit",
                                "limitName": "rolling_5h",
                                "message": "5-hour Go allowance exhausted"
                            })),
                        )
                            .into_response();
                    }
                    let mut guard = st.lock().unwrap();
                    guard.credit_balance_micros += 15_000_000;
                    Json(json!({
                        "ok": true,
                        "code": code,
                        "granted_plan": "go",
                        "granted_days": 30,
                        "granted_credit_micros": 15_000_000,
                        "expires_at_ms": 1767592000000i64,
                        "new_credit_balance_micros": guard.credit_balance_micros
                    }))
                    .into_response()
                },
            ),
        )
        .route(
            "/api/v1/billing/extra-usage",
            post(
                |headers: HeaderMap,
                 State(st): State<Arc<Mutex<BillingMockState>>>,
                 Json(body): Json<Value>| async move {
                    if !has_valid_bearer(&headers) {
                        return unauthorized_resp().into_response();
                    }
                    let enabled = body.get("enabled").and_then(Value::as_bool).unwrap_or(false);
                    st.lock().unwrap().extra_usage_enabled = enabled;
                    Json(json!({
                        "ok": true,
                        "workspace_id": "ws_505",
                        "extra_usage_enabled": enabled
                    }))
                    .into_response()
                },
            ),
        )
        .route(
            "/api/v1/billing/auto-recharge",
            put(|headers: HeaderMap, Json(body): Json<Value>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({
                    "ok": true,
                    "workspace_id": "ws_505",
                    "auto_recharge": body
                }))
                .into_response()
            }),
        )
        .route(
            "/api/v1/billing/checkout/subscription",
            post(|headers: HeaderMap, Json(body): Json<Value>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({
                    "checkout_id": "chk_sub_1",
                    "order_id": "ord_sub_1",
                    "rail": body.get("rail").cloned().unwrap_or(json!("stripe")),
                    "status": "open",
                    "currency": "USD",
                    "subtotal_micros": 10_000_000,
                    "fee_micros": 0,
                    "total_micros": 10_000_000,
                    "checkout_url": "https://checkout.stripe.com/c/pay/test_sub"
                }))
                .into_response()
            }),
        )
        .route(
            "/api/v1/billing/checkout/credits",
            post(|headers: HeaderMap, Json(body): Json<Value>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                let subtotal = body
                    .get("amount_usd_micros")
                    .and_then(Value::as_i64)
                    .unwrap_or(10_000_000);
                let fee = 770_000;
                Json(json!({
                    "checkout_id": "chk_cred_1",
                    "order_id": "ord_cred_1",
                    "rail": body.get("rail").cloned().unwrap_or(json!("stripe")),
                    "status": "open",
                    "currency": "USD",
                    "subtotal_micros": subtotal,
                    "fee_micros": fee,
                    "total_micros": subtotal + fee,
                    "checkout_url": "https://checkout.stripe.com/c/pay/test_cred"
                }))
                .into_response()
            }),
        )
        .route(
            "/api/v1/billing/budgets",
            get(|headers: HeaderMap| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({ "workspace_id": "ws_505", "budgets": [] })).into_response()
            })
            .post(|headers: HeaderMap, Json(body): Json<Value>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                (
                    StatusCode::CREATED,
                    Json(json!({
                        "policy_id": "pol_1",
                        "workspace_id": "ws_505",
                        "audience_type": body.get("audience_type").cloned().unwrap_or(json!("workspace")),
                        "audience_targets": [],
                        "scope": "combined",
                        "per": "set",
                        "coverage": "all",
                        "models": [],
                        "vendors": [],
                        "monthly_limit_micros": body.get("monthly_limit_micros").cloned().unwrap_or(json!(50_000_000)),
                        "enabled": true,
                        "created_at_ms": 1765000000000i64,
                        "updated_at_ms": 1765000000000i64
                    })),
                )
                    .into_response()
            }),
        )
        .route(
            "/api/v1/billing/budgets/{id}",
            patch(|headers: HeaderMap, Path(id): Path<String>, Json(body): Json<Value>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({
                    "policy_id": id,
                    "workspace_id": "ws_505",
                    "monthly_limit_micros": body.get("monthly_limit_micros").cloned().unwrap_or(json!(75_000_000)),
                    "enabled": body.get("enabled").cloned().unwrap_or(json!(true))
                }))
                .into_response()
            })
            .delete(|headers: HeaderMap, Path(id): Path<String>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({ "ok": true, "policy_id": id })).into_response()
            }),
        )
        .route(
            "/api/v1/billing/api-keys",
            get(|headers: HeaderMap| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({
                    "workspace_id": "ws_505",
                    "api_keys": [{
                        "key_id": "key_1",
                        "workspace_id": "ws_505",
                        "owner_user_id": 505,
                        "account_kind": "personal",
                        "name": "iOS Dev Key",
                        "key_prefix": "fb_sk_1234",
                        "permission_level": "restricted",
                        "scopes": ["models:read", "usage:read"],
                        "created_at_ms": 1765000000000i64
                    }]
                }))
                .into_response()
            })
            .post(|headers: HeaderMap, Json(body): Json<Value>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                (
                    StatusCode::CREATED,
                    Json(json!({
                        "key_id": "key_new_2",
                        "workspace_id": "ws_505",
                        "owner_user_id": 505,
                        "account_kind": "personal",
                        "name": body.get("name").cloned().unwrap_or(json!("CI Key")),
                        "key_prefix": "fb_sk_9876",
                        "permission_level": "all",
                        "scopes": [],
                        "created_at_ms": 1765000002000i64,
                        "secret_once": "fb_sk_9876_secret_once_token"
                    })),
                )
                    .into_response()
            }),
        )
        .route(
            "/api/v1/billing/api-keys/{id}",
            delete(|headers: HeaderMap, Path(id): Path<String>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({ "ok": true, "key_id": id, "revoked_at_ms": 1765000009000i64 }))
                    .into_response()
            }),
        )
        .route(
            "/api/v1/billing/byok-providers",
            get(|headers: HeaderMap| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({ "workspace_id": "ws_505", "providers": [] })).into_response()
            })
            .post(|headers: HeaderMap, Json(body): Json<Value>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                (
                    StatusCode::CREATED,
                    Json(json!({
                        "slug": body.get("slug").cloned().unwrap_or(json!("acme-llm")),
                        "workspace_id": "ws_505",
                        "provider_kind": body.get("provider_kind").cloned().unwrap_or(json!("openai_compatible")),
                        "display_name": "Acme LLM",
                        "base_url": body.get("base_url").cloned().unwrap_or(json!("https://llm.acme.example/v1")),
                        "send_identity": false,
                        "enabled": true,
                        "models": ["acme-1"],
                        "created_at_ms": 1765000000000i64,
                        "updated_at_ms": 1765000000000i64
                    })),
                )
                    .into_response()
            }),
        )
        .route(
            "/api/v1/billing/byok-providers/{slug}",
            delete(|headers: HeaderMap, Path(slug): Path<String>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({ "ok": true, "slug": slug })).into_response()
            }),
        )
        .route(
            "/api/v1/inference/models",
            get(|headers: HeaderMap| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({
                    "object": "list",
                    "data": [{ "id": "gpt-5", "owned_by": "openai" }]
                }))
                .into_response()
            }),
        )
        // --- Integrations & Credentials ---
        .route(
            "/api/v1/integrations",
            get(|headers: HeaderMap| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({
                    "integrations": [
                        {
                            "id": "anthropic",
                            "name": "Claude Pro / Max",
                            "description": "Link Claude subscription via OAuth PKCE or API key",
                            "popular": true,
                            "methods": [
                                { "id": "oauth", "kind": "oauth", "label": "Sign in with Claude", "mode": "auto", "paste": true, "fields": [] },
                                { "id": "key", "kind": "key", "label": "API Key", "paste": false, "fields": [] }
                            ],
                            "connections": [],
                            "connected_count": 0
                        },
                        {
                            "id": "github-copilot",
                            "name": "GitHub Copilot",
                            "description": "Device flow sign-in",
                            "popular": true,
                            "methods": [
                                { "id": "device", "kind": "oauth", "label": "Device Code", "mode": "code", "paste": false, "fields": [] }
                            ],
                            "connections": [],
                            "connected_count": 0
                        }
                    ],
                    "total": 2
                }))
                .into_response()
            }),
        )
        .route(
            "/api/v1/integrations/{id}/connect/oauth",
            post(
                |headers: HeaderMap,
                 Path(id): Path<String>,
                 State(st): State<Arc<Mutex<BillingMockState>>>,
                 Json(body): Json<Value>| async move {
                    if !has_valid_bearer(&headers) {
                        return unauthorized_resp().into_response();
                    }
                    st.lock().unwrap().captured_start_loopback =
                        body.get("start_loopback").and_then(Value::as_bool);
                    let method_id = body
                        .get("method_id")
                        .and_then(Value::as_str)
                        .unwrap_or("oauth");
                    let is_device = method_id == "device";
                    Json(json!({
                        "attempt_id": if is_device { "att_dev_1" } else { "att_pkce_1" },
                        "attemptID": if is_device { "att_dev_1" } else { "att_pkce_1" },
                        "integration_id": id,
                        "method_id": method_id,
                        "mode": if is_device { "code" } else { "auto" },
                        "authorize_url": "https://auth.provider.example/authorize?state=st_xyz&code_challenge=pkce123",
                        "url": "https://auth.provider.example/authorize?state=st_xyz&code_challenge=pkce123",
                        "verification_uri": if is_device { json!("https://github.com/login/device") } else { Value::Null },
                        "user_code": if is_device { json!("ABCD-1234") } else { Value::Null },
                        "instructions": "Complete sign-in or paste the redirect URL.",
                        "paste_supported": !is_device,
                        "paste": !is_device,
                        "state": "st_xyz",
                        "redirect_uri": "http://127.0.0.1:1455/callback",
                        "time": { "created": 1765000000000i64, "expires": 1765000600000i64 }
                    }))
                    .into_response()
                },
            ),
        )
        .route(
            "/api/v1/integrations/{id}/connect/oauth/{attempt_id}",
            get(|headers: HeaderMap, Path((id, attempt_id)): Path<(String, String)>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({
                    "attempt_id": attempt_id,
                    "attemptID": attempt_id,
                    "integration_id": id,
                    "method_id": "device",
                    "status": "complete",
                    "message": "Connected",
                    "credential_id": "cred_dev_1",
                    "user_code": "ABCD-1234",
                    "verification_uri": "https://github.com/login/device",
                    "time": { "created": 1765000000000i64, "expires": 1765000600000i64 }
                }))
                .into_response()
            })
            .delete(|headers: HeaderMap, Path((id, attempt_id)): Path<(String, String)>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({
                    "attempt_id": attempt_id,
                    "integration_id": id,
                    "method_id": "oauth",
                    "status": "failed",
                    "message": "Cancelled by user",
                    "time": { "created": 1765000000000i64, "expires": 1765000600000i64 }
                }))
                .into_response()
            }),
        )
        .route(
            "/api/v1/integrations/{id}/connect/oauth/{attempt_id}/complete",
            post(
                |headers: HeaderMap,
                 Path((id, attempt_id)): Path<(String, String)>,
                 State(st): State<Arc<Mutex<BillingMockState>>>,
                 Json(body): Json<Value>| async move {
                    if !has_valid_bearer(&headers) {
                        return unauthorized_resp().into_response();
                    }
                    let redirect = body
                        .get("redirect_url")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string();
                    st.lock().unwrap().oauth_completed_redirect = Some(redirect);
                    Json(json!({
                        "attempt_id": attempt_id,
                        "attemptID": attempt_id,
                        "integration_id": id,
                        "method_id": "oauth",
                        "status": "complete",
                        "message": "OAuth linked via paste-redirect fallback",
                        "credential_id": "cred_oauth_1",
                        "time": { "created": 1765000000000i64, "expires": 1765000600000i64 },
                        "credential": {
                            "id": "cred_oauth_1",
                            "credential_id": "cred_oauth_1",
                            "integration_id": id,
                            "label": "Claude Pro (Personal)",
                            "value_kind": "oauth",
                            "method_id": "oauth",
                            "active": true,
                            "metadata": {},
                            "email": "user@example.com",
                            "has_refresh_token": true,
                            "has_dpop_key": false,
                            "created_at_ms": 1765000000000i64,
                            "updated_at_ms": 1765000000000i64
                        }
                    }))
                    .into_response()
                },
            ),
        )
        .route(
            "/api/v1/integrations/{id}/connect/key",
            post(|headers: HeaderMap, Path(id): Path<String>, Json(body): Json<Value>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                (
                    StatusCode::CREATED,
                    Json(json!({
                        "id": "cred_key_2",
                        "credential_id": "cred_key_2",
                        "integration_id": id,
                        "label": body.get("label").cloned().unwrap_or(json!("API Key")),
                        "value_kind": "key",
                        "method_id": "key",
                        "active": true,
                        "metadata": {},
                        "has_refresh_token": false,
                        "has_dpop_key": false,
                        "created_at_ms": 1765000000000i64,
                        "updated_at_ms": 1765000000000i64
                    })),
                )
                    .into_response()
            }),
        )
        .route(
            "/api/v1/credentials",
            get(|headers: HeaderMap, State(st): State<Arc<Mutex<BillingMockState>>>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                let guard = st.lock().unwrap();
                Json(json!({
                    "credentials": [{
                        "id": "cred_oauth_1",
                        "credential_id": "cred_oauth_1",
                        "integration_id": "anthropic",
                        "label": guard.credential_label,
                        "value_kind": "oauth",
                        "method_id": "oauth",
                        "active": guard.active_credential_id == "cred_oauth_1",
                        "metadata": {},
                        "email": "user@example.com",
                        "expires_at_ms": 1893456000000i64,
                        "has_refresh_token": true,
                        "has_dpop_key": false,
                        "created_at_ms": 1765000000000i64,
                        "updated_at_ms": 1765000000000i64
                    }],
                    "total": 1
                }))
                .into_response()
            }),
        )
        .route(
            "/api/v1/credentials/{id}",
            get(|headers: HeaderMap, Path(id): Path<String>, State(st): State<Arc<Mutex<BillingMockState>>>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                let guard = st.lock().unwrap();
                Json(json!({
                    "id": id,
                    "credential_id": id,
                    "integration_id": "anthropic",
                    "label": guard.credential_label,
                    "value_kind": "oauth",
                    "method_id": "oauth",
                    "active": true,
                    "metadata": {},
                    "expires_at_ms": 1893456000000i64,
                    "has_refresh_token": true,
                    "has_dpop_key": false,
                    "created_at_ms": 1765000000000i64,
                    "updated_at_ms": 1765000000000i64
                }))
                .into_response()
            })
            .patch(|headers: HeaderMap, Path(id): Path<String>, State(st): State<Arc<Mutex<BillingMockState>>>, Json(body): Json<Value>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                let mut guard = st.lock().unwrap();
                if let Some(lbl) = body.get("label").and_then(Value::as_str) {
                    guard.credential_label = lbl.to_string();
                }
                Json(json!({
                    "id": id,
                    "credential_id": id,
                    "integration_id": "anthropic",
                    "label": guard.credential_label,
                    "value_kind": "oauth",
                    "method_id": "oauth",
                    "active": true,
                    "metadata": {},
                    "has_refresh_token": true,
                    "has_dpop_key": false,
                    "created_at_ms": 1765000000000i64,
                    "updated_at_ms": 1765000000000i64
                }))
                .into_response()
            })
            .delete(|headers: HeaderMap, Path(id): Path<String>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                Json(json!({
                    "ok": true,
                    "deleted_credential_id": id,
                    "integration_id": "anthropic",
                    "was_active": true,
                    "fallback_active_credential_id": null
                }))
                .into_response()
            }),
        )
        .route(
            "/api/v1/credentials/{id}/activate",
            post(|headers: HeaderMap, Path(id): Path<String>, State(st): State<Arc<Mutex<BillingMockState>>>| async move {
                if !has_valid_bearer(&headers) {
                    return unauthorized_resp().into_response();
                }
                st.lock().unwrap().active_credential_id = id.clone();
                Json(json!({
                    "id": id,
                    "credential_id": id,
                    "integration_id": "anthropic",
                    "label": "Claude Pro",
                    "value_kind": "oauth",
                    "method_id": "oauth",
                    "active": true,
                    "metadata": {},
                    "has_refresh_token": true,
                    "has_dpop_key": false,
                    "created_at_ms": 1765000000000i64,
                    "updated_at_ms": 1765000000000i64
                }))
                .into_response()
            }),
        )
        .with_state(state)
}

#[test]
fn test_v271_billing_iap_integrations_credentials_fencing_and_offline_cache() {
    let dir = tempdir().unwrap();
    let mock_state = Arc::new(Mutex::new(BillingMockState {
        extra_usage_enabled: false,
        credit_balance_micros: 10_000_000,
        plan_tier: "go".to_string(),
        active_credential_id: "cred_oauth_1".to_string(),
        credential_label: "Claude Pro (Personal)".to_string(),
        oauth_completed_redirect: None,
        last_iap_jws: None,
        captured_start_loopback: None,
    }));

    let server_rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();
    let state_for_router = Arc::clone(&mock_state);
    let (addr, server_handle) = server_rt.block_on(async move {
        let app = build_billing_router(state_for_router);
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let local_addr = listener.local_addr().unwrap();
        let handle = tokio::spawn(async move {
            let _ = axum::serve(listener, app)
                .with_graceful_shutdown(async move {
                    let _ = shutdown_rx.await;
                })
                .await;
        });
        (local_addr, handle)
    });

    let cfg_c = CString::new(
        json!({
            "app_data_dir": dir.path().to_string_lossy(),
            "server_url": format!("http://{addr}"),
            "http_timeout_secs": 3
        })
        .to_string(),
    )
    .unwrap();

    unsafe {
        let host = fabushi_host_create(cfg_c.as_ptr());
        assert!(!host.is_null());

        // 1. Unauthenticated authenticated route MUST fail closed with unauthorized
        let unauth_summary = dispatch(
            host,
            &json!({ "id": "b-unauth", "method": "billing.getSummary" }),
        );
        assert_eq!(unauth_summary["ok"], false);
        assert_eq!(unauth_summary["error"]["code"], "unauthorized");

        // Public plans catalog succeeds before login
        let plans = dispatch(host, &json!({ "id": "b-plans", "method": "billing.plans" }));
        assert_eq!(plans["ok"], true, "plans failed: {plans}");
        assert_eq!(plans["result"]["plans"].as_array().unwrap().len(), 2);

        // 2. Authenticate via real loopback login (bumps generation)
        let login = dispatch(
            host,
            &json!({
                "id": "b-login",
                "method": "auth.login",
                "params": { "username": "billing_tester", "password": "pw", "device_name": "iPhone" }
            }),
        );
        assert_eq!(login["ok"], true, "login failed: {login}");
        let active_gen = login["generation"].as_u64().unwrap();
        assert!(active_gen >= 2);

        // 3. billing.getSummary & usageLimits & inferenceModels
        let summary = dispatch(
            host,
            &json!({ "id": "b-sum", "method": "billing.getSummary", "generation": active_gen }),
        );
        assert_eq!(summary["ok"], true, "summary failed: {summary}");
        assert_eq!(summary["result"]["plan_tier"], "go");
        assert_eq!(summary["result"]["credit_balance_micros"], 10_000_000);
        assert_eq!(summary["result"]["go_usage"]["rolling"]["percent"], 25.0);

        let limits = dispatch(
            host,
            &json!({ "id": "b-lim", "method": "billing.usageLimits", "generation": active_gen }),
        );
        assert_eq!(limits["ok"], true, "limits failed: {limits}");
        assert_eq!(limits["result"]["go"]["weekly"]["percent"], 82.0);

        let models = dispatch(
            host,
            &json!({ "id": "b-mod", "method": "billing.inferenceModels", "generation": active_gen }),
        );
        assert_eq!(models["ok"], true, "inferenceModels failed: {models}");
        assert_eq!(models["result"]["data"][0]["id"], "gpt-5");

        // 4. billing.verifyIap (StoreKit 2 JWS binding)
        let bad_iap = dispatch(
            host,
            &json!({ "id": "b-iap-bad", "method": "billing.verifyIap", "params": { "provider": "apple" } }),
        );
        assert_eq!(bad_iap["ok"], false);
        assert_eq!(bad_iap["error"]["code"], "invalid_arguments");

        let iap = dispatch(
            host,
            &json!({
                "id": "b-iap-ok",
                "method": "billing.verifyIap",
                "generation": active_gen,
                "params": {
                    "provider": "apple",
                    "signed_transaction_info": "eyJhbGciOiJFUzI1NiJ9.eyJwcm9kdWN0SWQiOiJmYWJ1c2hpLmdvX3BsdXMifQ.sig123"
                }
            }),
        );
        assert_eq!(iap["ok"], true, "verifyIap failed: {iap}");
        assert_eq!(iap["result"]["ok"], true);
        assert_eq!(iap["result"]["provider"], "apple_iap");
        assert_eq!(iap["result"]["product_id"], "fabushi.go_plus");
        assert_eq!(
            mock_state.lock().unwrap().last_iap_jws.as_deref(),
            Some("eyJhbGciOiJFUzI1NiJ9.eyJwcm9kdWN0SWQiOiJmYWJ1c2hpLmdvX3BsdXMifQ.sig123")
        );

        // 5. billing.redeem (success + HTTP 402 structured limit error preservation)
        let redeemed = dispatch(
            host,
            &json!({
                "id": "b-redeem",
                "method": "billing.redeem",
                "generation": active_gen,
                "params": { "code": "FABUSHI-V271-GIFT" }
            }),
        );
        assert_eq!(redeemed["ok"], true, "redeem failed: {redeemed}");
        assert_eq!(redeemed["result"]["granted_days"], 30);
        assert_eq!(redeemed["result"]["new_credit_balance_micros"], 25_000_000);

        let limit_err = dispatch(
            host,
            &json!({
                "id": "b-redeem-402",
                "method": "billing.redeem",
                "generation": active_gen,
                "params": { "code": "QUOTA-402" }
            }),
        );
        assert_eq!(limit_err["ok"], false);
        assert_eq!(limit_err["error"]["code"], "payment_required");
        let err_msg = limit_err["error"]["message"].as_str().unwrap();
        assert!(err_msg.contains("provider.go-limit"), "missing limit error code: {err_msg}");
        assert!(err_msg.contains("120"), "missing Retry-After preservation: {err_msg}");

        // 6. Extra usage, auto-recharge, budgets, API keys, BYOK, usage export (JSON + CSV)
        let extra = dispatch(
            host,
            &json!({ "id": "b-extra", "method": "billing.extraUsage", "params": { "enabled": true } }),
        );
        assert_eq!(extra["ok"], true);
        assert_eq!(extra["result"]["extra_usage_enabled"], true);

        let ar = dispatch(
            host,
            &json!({
                "id": "b-ar",
                "method": "billing.autoRecharge",
                "params": { "enabled": true, "trigger_usd_micros": 5_000_000, "topup_usd_micros": 20_000_000 }
            }),
        );
        assert_eq!(ar["ok"], true);

        let budget = dispatch(
            host,
            &json!({
                "id": "b-bud-create",
                "method": "billing.createBudget",
                "params": { "audience_type": "workspace", "monthly_limit_micros": 50_000_000 }
            }),
        );
        assert_eq!(budget["ok"], true);
        assert_eq!(budget["result"]["policy_id"], "pol_1");

        let api_key = dispatch(
            host,
            &json!({
                "id": "b-key-create",
                "method": "billing.createApiKey",
                "params": { "name": "CI Key", "permission_level": "all" }
            }),
        );
        assert_eq!(api_key["ok"], true);
        assert_eq!(api_key["result"]["secret_once"], "fb_sk_9876_secret_once_token");

        let revoked_key = dispatch(
            host,
            &json!({
                "id": "b-key-rev",
                "method": "billing.revokeApiKey",
                "params": { "id": "key_new_2" }
            }),
        );
        assert_eq!(revoked_key["ok"], true);

        let csv_export = dispatch(
            host,
            &json!({ "id": "b-csv", "method": "billing.usageExport", "params": { "days": 7, "format": "csv" } }),
        );
        assert_eq!(csv_export["ok"], true, "csv export failed: {csv_export}");
        assert!(csv_export["result"]["csv"].as_str().unwrap().contains("ev_1,gpt-5,1500"));

        // 7. integrations.list + startOAuth + completeOAuth (Paste-Redirect Fallback) + device flow + connectKey
        let providers = dispatch(
            host,
            &json!({ "id": "i-list", "method": "integrations.list", "generation": active_gen }),
        );
        assert_eq!(providers["ok"], true);
        assert_eq!(providers["result"]["total"], 2);

        let started = dispatch(
            host,
            &json!({
                "id": "i-oauth-start",
                "method": "integrations.startOAuth",
                "generation": active_gen,
                "params": { "integration_id": "anthropic" }
            }),
        );
        assert_eq!(started["ok"], true, "startOAuth failed: {started}");
        assert_eq!(started["result"]["attempt_id"], "att_pkce_1");
        assert_eq!(started["result"]["paste_supported"], true);
        assert_eq!(mock_state.lock().unwrap().captured_start_loopback, Some(false));

        let completed = dispatch(
            host,
            &json!({
                "id": "i-oauth-complete",
                "method": "integrations.completeOAuth",
                "generation": active_gen,
                "params": {
                    "integration_id": "anthropic",
                    "attempt_id": "att_pkce_1",
                    "redirect_url": "http://127.0.0.1:1455/callback?code=authcode_99&state=st_xyz"
                }
            }),
        );
        assert_eq!(completed["ok"], true, "completeOAuth failed: {completed}");
        assert_eq!(completed["result"]["status"], "complete");
        assert_eq!(completed["result"]["credential_id"], "cred_oauth_1");
        assert_eq!(
            mock_state.lock().unwrap().oauth_completed_redirect.as_deref(),
            Some("http://127.0.0.1:1455/callback?code=authcode_99&state=st_xyz")
        );

        let dev_start = dispatch(
            host,
            &json!({
                "id": "i-dev-start",
                "method": "integrations.deviceStart",
                "params": { "integration_id": "github-copilot" }
            }),
        );
        assert_eq!(dev_start["ok"], true);
        assert_eq!(dev_start["result"]["user_code"], "ABCD-1234");

        let dev_poll = dispatch(
            host,
            &json!({
                "id": "i-dev-poll",
                "method": "integrations.devicePoll",
                "params": { "integration_id": "github-copilot", "attempt_id": "att_dev_1" }
            }),
        );
        assert_eq!(dev_poll["ok"], true);
        assert_eq!(dev_poll["result"]["status"], "complete");

        let key_conn = dispatch(
            host,
            &json!({
                "id": "i-key-conn",
                "method": "integrations.connectKey",
                "params": { "integration_id": "anthropic", "key": "sk-ant-test-key", "label": "Work Key" }
            }),
        );
        assert_eq!(key_conn["ok"], true);
        assert_eq!(key_conn["result"]["credential_id"], "cred_key_2");

        // 8. credentials.list, rename, activate, test, revoke & path traversal fail-closed guard
        let creds = dispatch(
            host,
            &json!({ "id": "c-list", "method": "credentials.list", "generation": active_gen }),
        );
        assert_eq!(creds["ok"], true, "credentials.list failed: {creds}");
        assert_eq!(creds["result"]["total"], 1);

        let renamed = dispatch(
            host,
            &json!({
                "id": "c-rename",
                "method": "credentials.update",
                "params": { "id": "cred_oauth_1", "label": "Claude Pro (Renamed)" }
            }),
        );
        assert_eq!(renamed["ok"], true);
        assert_eq!(renamed["result"]["label"], "Claude Pro (Renamed)");

        let tested = dispatch(
            host,
            &json!({ "id": "c-test", "method": "credentials.test", "params": { "id": "cred_oauth_1" } }),
        );
        assert_eq!(tested["ok"], true, "credentials.test failed: {tested}");
        assert_eq!(tested["result"]["ok"], true);
        assert_eq!(tested["result"]["needs_reauth"], false);

        let traversal = dispatch(
            host,
            &json!({
                "id": "c-traversal",
                "method": "credentials.revoke",
                "params": { "id": "../admin" }
            }),
        );
        assert_eq!(traversal["ok"], false);
        assert_eq!(traversal["error"]["code"], "invalid_arguments");

        // 9. Re-prime fresh billing.getSummary & credentials.list cache before shutting server down
        let fresh_sum = dispatch(
            host,
            &json!({ "id": "b-sum-prime", "method": "billing.getSummary", "generation": active_gen }),
        );
        assert_eq!(fresh_sum["ok"], true);
        assert_eq!(fresh_sum["result"]["plan_tier"], "go_plus");

        let fresh_creds = dispatch(
            host,
            &json!({ "id": "c-list-prime", "method": "credentials.list", "generation": active_gen }),
        );
        assert_eq!(fresh_creds["ok"], true);

        // 10. Generation fencing: stale generation MUST fail closed with stale_generation
        let stale = dispatch(
            host,
            &json!({ "id": "b-stale", "method": "billing.getSummary", "generation": active_gen - 1 }),
        );
        assert_eq!(stale["ok"], false);
        assert_eq!(stale["error"]["code"], "stale_generation");

        // 11. Stop loopback server -> offline SQLite cache fallback returns cached JSON with _cached=true
        let _ = shutdown_tx.send(());
        let _ = server_rt.block_on(server_handle);
        drop(server_rt);

        let offline_sum = dispatch(
            host,
            &json!({ "id": "b-sum-offline", "method": "billing.getSummary", "generation": active_gen }),
        );
        assert_eq!(offline_sum["ok"], true, "offline summary cache fallback failed: {offline_sum}");
        assert_eq!(offline_sum["result"]["plan_tier"], "go_plus");
        assert_eq!(offline_sum["result"]["_cached"], true);
        assert!(offline_sum["result"]["_cached_at_ms"].as_i64().unwrap() > 0);

        let offline_creds = dispatch(
            host,
            &json!({ "id": "c-list-offline", "method": "credentials.list", "generation": active_gen }),
        );
        assert_eq!(offline_creds["ok"], true, "offline credentials cache fallback failed: {offline_creds}");
        assert_eq!(offline_creds["result"]["_cached"], true);

        // 12. Logout wipes session & account-scoped v271_kv_cache even when server is offline
        let logout = dispatch(host, &json!({ "id": "b-logout", "method": "auth.logout" }));
        let post_logout_gen = logout["generation"].as_u64().unwrap();
        assert!(
            post_logout_gen > active_gen,
            "logout must advance generation even when offline: {logout}"
        );

        let post_logout = dispatch(
            host,
            &json!({ "id": "b-post-logout", "method": "billing.getSummary" }),
        );
        assert_eq!(post_logout["ok"], false);
        assert_eq!(post_logout["error"]["code"], "unauthorized");

        // 13. Switching to a second account while offline MUST NOT read previous user's cache
        let second_login = dispatch(
            host,
            &json!({
                "id": "b-user2",
                "method": "session.setAuthSession",
                "params": {
                    "user_id": 606,
                    "username": "second_user",
                    "session_id": "sess-606",
                    "token": "tok-second-user",
                    "first_name": "Second"
                }
            }),
        );
        assert_eq!(second_login["ok"], true, "setAuthSession failed: {second_login}");
        let second_gen = second_login["generation"].as_u64().unwrap();
        let second_offline = dispatch(
            host,
            &json!({ "id": "b-user2-sum", "method": "billing.getSummary", "generation": second_gen }),
        );
        assert_eq!(second_offline["ok"], false, "second user must not inherit first user's cache: {second_offline}");
        assert_eq!(second_offline["error"]["code"], "network_error");

        fabushi_host_destroy(host);
    }
}
