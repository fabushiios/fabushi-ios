//! RPC handlers for the `billing.*`, `integrations.*`, and `credentials.*` namespaces.
//!
//! Covers Milestone B Pillar 2 (`bhrumom/gpui-fabushi` v2.7.1):
//! - Paid Subscriptions, Go Allowance Windows, Usage Limits/Export, Budgets, Scoped `fb_sk_*`
//!   API Keys, BYOK Providers, Inference Models, and StoreKit 2 / Google Play IAP receipt binding
//!   (`POST /api/v1/billing/iap/verify`).
//! - Unified 5-Method Link-Subscription Integrations (`oauth` PKCE + Paste-Redirect Fallback +
//!   RFC 8628 Device Flow, `key`, `external`, `command`, `/.well-known/opencode` discovery).
//! - Encrypted Multi-Account Provider Credentials CRUD, activation, export/import, and live check.
//!
//! All requests execute through `crate::v271_http` (generation-fenced Bearer auth, active proxy
//! policy, cooperative cancellation, structured HTTP 402/429 preservation, and account-scoped
//! SQLite `v271_kv_cache` read fallback).

use chrono::Utc;
use reqwest::Method;
use serde_json::{json, Map, Value};

use crate::error::{HostError, HostResult};
use crate::host::FabushiAppHost;
use crate::v271_http::{
    authed_http_json_with_headers, cache_clear_scope, cache_read_json, cache_write_json,
    encode_path_segment, require_bearer_token, v271_get_bytes, v271_get_json_cached,
    DEFAULT_MAX_DOWNLOAD_BYTES,
};

const CACHE_SCOPE_BILLING: &str = "billing";
const CACHE_SCOPE_INTEGRATIONS: &str = "integrations";
const CACHE_SCOPE_CREDENTIALS: &str = "credentials";
const MICROS_PER_USD: i64 = 1_000_000;

fn opt_non_empty_str<'a>(params: &'a Value, keys: &[&str]) -> Option<&'a str> {
    for key in keys {
        if let Some(s) = params
            .get(*key)
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|v| !v.is_empty())
        {
            return Some(s);
        }
    }
    None
}

fn req_non_empty_str<'a>(params: &'a Value, keys: &[&str], field_label: &str) -> HostResult<&'a str> {
    opt_non_empty_str(params, keys).ok_or_else(|| {
        HostError::invalid_arguments(format!("Missing required non-empty '{field_label}'"))
    })
}

fn opt_bool(params: &Value, keys: &[&str]) -> Option<bool> {
    for key in keys {
        if let Some(v) = params.get(*key).and_then(Value::as_bool) {
            return Some(v);
        }
    }
    None
}

fn opt_i64(params: &Value, keys: &[&str]) -> Option<i64> {
    for key in keys {
        if let Some(v) = params.get(*key).and_then(Value::as_i64) {
            return Some(v);
        }
    }
    None
}

fn opt_u64(params: &Value, keys: &[&str]) -> Option<u64> {
    for key in keys {
        if let Some(v) = params.get(*key).and_then(Value::as_u64) {
            return Some(v);
        }
    }
    None
}

fn workspace_headers(params: &Value) -> Vec<(&'static str, String)> {
    let mut headers = Vec::new();
    if let Some(ws) = opt_non_empty_str(params, &["workspace_id", "workspaceId", "org_id", "orgId"])
    {
        headers.push(("x-workspace-id", ws.to_string()));
    }
    headers
}

fn scoped_cache_key(base_key: &str, params: &Value) -> String {
    match opt_non_empty_str(params, &["workspace_id", "workspaceId", "org_id", "orgId"]) {
        Some(ws) => format!("{base_key}|ws:{ws}"),
        None => base_key.to_string(),
    }
}

fn get_json_cached_billing(
    host: &FabushiAppHost,
    req_id: &str,
    scope: &str,
    cache_key: &str,
    path: &str,
    query: &[(&str, String)],
    extra_headers: &[(&str, String)],
) -> HostResult<Value> {
    if extra_headers.is_empty() {
        return v271_get_json_cached(host, req_id, scope, cache_key, path, query);
    }

    match authed_http_json_with_headers(host, req_id, Method::GET, path, query, None, extra_headers)
    {
        Ok(val) => {
            let _ = cache_write_json(host, scope, cache_key, &val);
            Ok(val)
        }
        Err(err)
            if err.retryable
                && matches!(
                    err.code.as_str(),
                    "network_error" | "timeout" | "proxy_error"
                ) =>
        {
            if let Ok(Some((mut cached, updated_at_ms))) = cache_read_json(host, scope, cache_key) {
                if let Some(obj) = cached.as_object_mut() {
                    obj.insert("_cached".to_string(), json!(true));
                    obj.insert("_cached_at_ms".to_string(), json!(updated_at_ms));
                }
                return Ok(cached);
            }
            Err(err)
        }
        Err(err) => Err(err),
    }
}

fn clone_body_without_keys(params: &Value, omit_keys: &[&str]) -> Value {
    match params.as_object() {
        Some(obj) => {
            let mut out = Map::new();
            for (k, v) in obj {
                if !omit_keys.iter().any(|omit| *omit == k.as_str()) {
                    out.insert(k.clone(), v.clone());
                }
            }
            Value::Object(out)
        }
        None => json!({}),
    }
}

// ============================================================================
// `billing.*` Namespace
// ============================================================================

pub fn handle_billing(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    let ws_headers = workspace_headers(params);

    match action {
        "plans" | "listPlans" | "getPlans" => get_json_cached_billing(
            host,
            req_id,
            CACHE_SCOPE_BILLING,
            "plans",
            "/api/v1/billing/plans",
            &[],
            &ws_headers,
        ),

        "jwks" | "getJwks" => get_json_cached_billing(
            host,
            req_id,
            CACHE_SCOPE_BILLING,
            "inference_jwks",
            "/api/v1/inference/.well-known/jwks.json",
            &[],
            &[],
        ),

        "summary" | "getSummary" => {
            let _ = require_bearer_token(host)?;
            let cache_key = scoped_cache_key("summary", params);
            get_json_cached_billing(
                host,
                req_id,
                CACHE_SCOPE_BILLING,
                &cache_key,
                "/api/v1/billing/summary",
                &[],
                &ws_headers,
            )
        }

        "usageLimits" | "getUsageLimits" => {
            let _ = require_bearer_token(host)?;
            let cache_key = scoped_cache_key("usage_limits", params);
            get_json_cached_billing(
                host,
                req_id,
                CACHE_SCOPE_BILLING,
                &cache_key,
                "/api/v1/billing/usage/limits",
                &[],
                &ws_headers,
            )
        }

        "goUsage" | "getGoUsage" => {
            let _ = require_bearer_token(host)?;
            let cache_key = scoped_cache_key("go_usage", params);
            get_json_cached_billing(
                host,
                req_id,
                CACHE_SCOPE_BILLING,
                &cache_key,
                "/api/v1/inference/go/v1/usage",
                &[],
                &ws_headers,
            )
        }

        "usageExport" | "exportUsage" => {
            let _ = require_bearer_token(host)?;
            let days = opt_u64(params, &["days"]).unwrap_or(30).clamp(1, 365);
            let format = opt_non_empty_str(params, &["format"])
                .unwrap_or("json")
                .to_ascii_lowercase();
            if format != "json" && format != "csv" {
                return Err(HostError::invalid_arguments(format!(
                    "Unsupported usage export format '{format}'; expected 'json' or 'csv'"
                )));
            }
            let query = vec![("days", days.to_string()), ("format", format.clone())];
            if format == "csv" {
                let (bytes, content_type) = v271_get_bytes(
                    host,
                    req_id,
                    "/api/v1/billing/usage/export",
                    &query,
                    DEFAULT_MAX_DOWNLOAD_BYTES,
                )?;
                let csv = String::from_utf8(bytes).map_err(|e| {
                    HostError::invalid_utf8(format!("Usage export CSV was not valid UTF-8: {e}"))
                })?;
                Ok(json!({
                    "format": "csv",
                    "days": days,
                    "content_type": content_type.unwrap_or_else(|| "text/csv; charset=utf-8".to_string()),
                    "csv": csv,
                }))
            } else {
                authed_http_json_with_headers(
                    host,
                    req_id,
                    Method::GET,
                    "/api/v1/billing/usage/export",
                    &query,
                    None,
                    &ws_headers,
                )
            }
        }

        "checkoutSubscription" => {
            let _ = require_bearer_token(host)?;
            let plan_id = req_non_empty_str(params, &["plan_id", "planId"], "plan_id")?;
            let rail = req_non_empty_str(params, &["rail", "payment_rail"], "rail")?;
            let mut body = clone_body_without_keys(
                params,
                &["workspace_id", "workspaceId", "org_id", "orgId"],
            );
            if let Some(obj) = body.as_object_mut() {
                obj.insert("plan_id".to_string(), json!(plan_id));
                obj.insert("rail".to_string(), json!(rail));
                if let Some(seats) = opt_u64(params, &["seat_count", "seatCount"]) {
                    obj.insert("seat_count".to_string(), json!(seats));
                }
            }
            let mut headers = ws_headers;
            if let Some(idem) =
                opt_non_empty_str(params, &["idempotency_key", "idempotencyKey"])
            {
                headers.push(("Idempotency-Key", idem.to_string()));
            }
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/checkout/subscription",
                &[],
                Some(body),
                &headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "checkoutCredits" => {
            let _ = require_bearer_token(host)?;
            let amount_micros = opt_i64(params, &["amount_usd_micros", "amountUsdMicros"])
                .ok_or_else(|| {
                    HostError::invalid_arguments("Missing required 'amount_usd_micros'")
                })?;
            if amount_micros < MICROS_PER_USD {
                return Err(HostError::invalid_arguments(
                    "amount_usd_micros must be at least 1000000 ($1.00)",
                ));
            }
            let rail = req_non_empty_str(params, &["rail", "payment_rail"], "rail")?;
            let mut body = clone_body_without_keys(
                params,
                &["workspace_id", "workspaceId", "org_id", "orgId"],
            );
            if let Some(obj) = body.as_object_mut() {
                obj.insert("amount_usd_micros".to_string(), json!(amount_micros));
                obj.insert("rail".to_string(), json!(rail));
            }
            let mut headers = ws_headers;
            if let Some(idem) =
                opt_non_empty_str(params, &["idempotency_key", "idempotencyKey"])
            {
                headers.push(("Idempotency-Key", idem.to_string()));
            }
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/checkout/credits",
                &[],
                Some(body),
                &headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "portal" | "createPortal" => {
            let _ = require_bearer_token(host)?;
            let body = clone_body_without_keys(
                params,
                &["workspace_id", "workspaceId", "org_id", "orgId"],
            );
            authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/portal",
                &[],
                Some(body),
                &ws_headers,
            )
        }

        "verifyIap" | "iapVerify" => {
            let _ = require_bearer_token(host)?;
            let provider = opt_non_empty_str(params, &["provider"])
                .unwrap_or("apple")
                .to_ascii_lowercase();
            let mut payload = Map::new();
            payload.insert("provider".to_string(), json!(provider));

            match provider.as_str() {
                "apple" | "apple_iap" | "app_store" => {
                    let signed_tx = opt_non_empty_str(
                        params,
                        &[
                            "signed_transaction_info",
                            "signedTransactionInfo",
                            "jws",
                            "jws_representation",
                            "jwsRepresentation",
                        ],
                    )
                    .ok_or_else(|| {
                        HostError::invalid_arguments(
                            "Apple StoreKit 2 verification requires non-empty 'signed_transaction_info' or 'jws'",
                        )
                    })?;
                    payload.insert("signed_transaction_info".to_string(), json!(signed_tx));
                    payload.insert("jws".to_string(), json!(signed_tx));
                    if let Some(tx_id) =
                        opt_non_empty_str(params, &["transaction_id", "transactionId"])
                    {
                        payload.insert("transaction_id".to_string(), json!(tx_id));
                    }
                    if let Some(prod_id) = opt_non_empty_str(params, &["product_id", "productId"]) {
                        payload.insert("product_id".to_string(), json!(prod_id));
                    }
                }
                "google" | "google_play" => {
                    let purchase_data =
                        req_non_empty_str(params, &["purchase_data", "purchaseData"], "purchase_data")?;
                    let signature = req_non_empty_str(params, &["signature"], "signature")?;
                    payload.insert("purchase_data".to_string(), json!(purchase_data));
                    payload.insert("signature".to_string(), json!(signature));
                }
                other => {
                    return Err(HostError::invalid_arguments(format!(
                        "Unsupported IAP provider '{other}'; expected 'apple' or 'google'"
                    )));
                }
            }

            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/iap/verify",
                &[],
                Some(Value::Object(payload)),
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "payWithCredit" | "paySubscriptionWithCredit" => {
            let _ = require_bearer_token(host)?;
            let plan_id = req_non_empty_str(params, &["plan_id", "planId"], "plan_id")?;
            let mut body = Map::new();
            body.insert("plan_id".to_string(), json!(plan_id));
            if let Some(seats) = opt_u64(params, &["seat_count", "seatCount"]) {
                body.insert("seat_count".to_string(), json!(seats));
            }
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/subscription/pay-with-credit",
                &[],
                Some(Value::Object(body)),
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "cancelSubscription" => {
            let _ = require_bearer_token(host)?;
            let immediate = opt_bool(params, &["immediate"]).unwrap_or(false);
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/subscription/cancel",
                &[],
                Some(json!({ "immediate": immediate })),
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "extraUsage" | "setExtraUsage" => {
            let _ = require_bearer_token(host)?;
            let enabled = opt_bool(params, &["enabled"]).ok_or_else(|| {
                HostError::invalid_arguments("Missing required boolean 'enabled'")
            })?;
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/extra-usage",
                &[],
                Some(json!({ "enabled": enabled })),
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "autoRecharge" | "setAutoRecharge" => {
            let _ = require_bearer_token(host)?;
            let enabled = opt_bool(params, &["enabled"]).ok_or_else(|| {
                HostError::invalid_arguments("Missing required boolean 'enabled'")
            })?;
            let trigger_usd_micros =
                opt_i64(params, &["trigger_usd_micros", "triggerUsdMicros"]).ok_or_else(|| {
                    HostError::invalid_arguments("Missing required 'trigger_usd_micros'")
                })?;
            let topup_usd_micros =
                opt_i64(params, &["topup_usd_micros", "topupUsdMicros"]).ok_or_else(|| {
                    HostError::invalid_arguments("Missing required 'topup_usd_micros'")
                })?;
            if trigger_usd_micros < 0 {
                return Err(HostError::invalid_arguments(
                    "trigger_usd_micros must be non-negative",
                ));
            }
            if enabled && topup_usd_micros < MICROS_PER_USD {
                return Err(HostError::invalid_arguments(
                    "topup_usd_micros must be at least 1000000 ($1.00) when auto-recharge is enabled",
                ));
            }
            let body = json!({
                "enabled": enabled,
                "trigger_usd_micros": trigger_usd_micros,
                "topup_usd_micros": topup_usd_micros,
            });
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::PUT,
                "/api/v1/billing/auto-recharge",
                &[],
                Some(body),
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "redeem" | "redeemCode" => {
            let _ = require_bearer_token(host)?;
            let code = req_non_empty_str(params, &["code"], "code")?;
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/redeem",
                &[],
                Some(json!({ "code": code })),
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "listBudgets" | "budgets" => {
            let _ = require_bearer_token(host)?;
            let cache_key = scoped_cache_key("budgets", params);
            get_json_cached_billing(
                host,
                req_id,
                CACHE_SCOPE_BILLING,
                &cache_key,
                "/api/v1/billing/budgets",
                &[],
                &ws_headers,
            )
        }

        "createBudget" => {
            let _ = require_bearer_token(host)?;
            let audience_type =
                req_non_empty_str(params, &["audience_type", "audienceType"], "audience_type")?;
            let monthly_limit_micros =
                opt_i64(params, &["monthly_limit_micros", "monthlyLimitMicros"]).ok_or_else(
                    || HostError::invalid_arguments("Missing required 'monthly_limit_micros'"),
                )?;
            if monthly_limit_micros <= 0 {
                return Err(HostError::invalid_arguments(
                    "monthly_limit_micros must be positive",
                ));
            }
            let mut body = clone_body_without_keys(
                params,
                &["workspace_id", "workspaceId", "org_id", "orgId"],
            );
            if let Some(obj) = body.as_object_mut() {
                obj.insert("audience_type".to_string(), json!(audience_type));
                obj.insert("monthly_limit_micros".to_string(), json!(monthly_limit_micros));
            }
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/budgets",
                &[],
                Some(body),
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "updateBudget" | "patchBudget" => {
            let _ = require_bearer_token(host)?;
            let policy_id = req_non_empty_str(params, &["id", "policy_id", "policyId"], "id")?;
            let encoded = encode_path_segment(policy_id)?;
            let path = format!("/api/v1/billing/budgets/{encoded}");
            let body = clone_body_without_keys(
                params,
                &[
                    "id",
                    "policy_id",
                    "policyId",
                    "workspace_id",
                    "workspaceId",
                    "org_id",
                    "orgId",
                ],
            );
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::PATCH,
                &path,
                &[],
                Some(body),
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "deleteBudget" => {
            let _ = require_bearer_token(host)?;
            let policy_id = req_non_empty_str(params, &["id", "policy_id", "policyId"], "id")?;
            let encoded = encode_path_segment(policy_id)?;
            let path = format!("/api/v1/billing/budgets/{encoded}");
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::DELETE,
                &path,
                &[],
                None,
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "listApiKeys" | "apiKeys" => {
            let _ = require_bearer_token(host)?;
            let cache_key = scoped_cache_key("api_keys", params);
            get_json_cached_billing(
                host,
                req_id,
                CACHE_SCOPE_BILLING,
                &cache_key,
                "/api/v1/billing/api-keys",
                &[],
                &ws_headers,
            )
        }

        "createApiKey" => {
            let _ = require_bearer_token(host)?;
            let name = req_non_empty_str(params, &["name"], "name")?;
            let mut body = clone_body_without_keys(
                params,
                &["workspace_id", "workspaceId", "org_id", "orgId"],
            );
            if let Some(obj) = body.as_object_mut() {
                obj.insert("name".to_string(), json!(name));
            }
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/api-keys",
                &[],
                Some(body),
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "revokeApiKey" | "deleteApiKey" => {
            let _ = require_bearer_token(host)?;
            let key_id = req_non_empty_str(params, &["id", "key_id", "keyId"], "id")?;
            let encoded = encode_path_segment(key_id)?;
            let path = format!("/api/v1/billing/api-keys/{encoded}");
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::DELETE,
                &path,
                &[],
                None,
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "listByokProviders" | "byokProviders" => {
            let _ = require_bearer_token(host)?;
            let cache_key = scoped_cache_key("byok_providers", params);
            get_json_cached_billing(
                host,
                req_id,
                CACHE_SCOPE_BILLING,
                &cache_key,
                "/api/v1/billing/byok-providers",
                &[],
                &ws_headers,
            )
        }

        "upsertByokProvider" => {
            let _ = require_bearer_token(host)?;
            let slug = req_non_empty_str(params, &["slug"], "slug")?;
            let provider_kind =
                req_non_empty_str(params, &["provider_kind", "providerKind"], "provider_kind")?;
            let base_url = req_non_empty_str(params, &["base_url", "baseUrl"], "base_url")?;
            let mut body = clone_body_without_keys(
                params,
                &["workspace_id", "workspaceId", "org_id", "orgId"],
            );
            if let Some(obj) = body.as_object_mut() {
                obj.insert("slug".to_string(), json!(slug));
                obj.insert("provider_kind".to_string(), json!(provider_kind));
                obj.insert("base_url".to_string(), json!(base_url));
            }
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/billing/byok-providers",
                &[],
                Some(body),
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "deleteByokProvider" => {
            let _ = require_bearer_token(host)?;
            let slug = req_non_empty_str(params, &["slug", "id"], "slug")?;
            let encoded = encode_path_segment(slug)?;
            let path = format!("/api/v1/billing/byok-providers/{encoded}");
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::DELETE,
                &path,
                &[],
                None,
                &ws_headers,
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_BILLING);
            Ok(resp)
        }

        "inferenceModels" | "listInferenceModels" | "models" => {
            let _ = require_bearer_token(host)?;
            let cache_key = scoped_cache_key("inference_models", params);
            get_json_cached_billing(
                host,
                req_id,
                CACHE_SCOPE_BILLING,
                &cache_key,
                "/api/v1/inference/models",
                &[],
                &ws_headers,
            )
        }

        _ => Err(HostError::unknown_command(&format!("billing.{action}"))),
    }
}

// ============================================================================
// `integrations.*` Namespace
// ============================================================================

fn extract_integration_id(params: &Value) -> HostResult<String> {
    let raw = req_non_empty_str(
        params,
        &["integration_id", "integrationId", "provider_id", "providerId", "id"],
        "integration_id",
    )?;
    encode_path_segment(raw)
}

fn extract_attempt_id(params: &Value) -> HostResult<String> {
    let raw = req_non_empty_str(
        params,
        &["attempt_id", "attemptId", "attemptID"],
        "attempt_id",
    )?;
    encode_path_segment(raw)
}

pub fn handle_integrations(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    match action {
        "list" | "providers" | "listProviders" => {
            let _ = require_bearer_token(host)?;
            v271_get_json_cached(
                host,
                req_id,
                CACHE_SCOPE_INTEGRATIONS,
                "list",
                "/api/v1/integrations",
                &[],
            )
        }

        "get" | "getProvider" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let path = format!("/api/v1/integrations/{encoded_id}");
            let cache_key = format!("item:{encoded_id}");
            v271_get_json_cached(
                host,
                req_id,
                CACHE_SCOPE_INTEGRATIONS,
                &cache_key,
                &path,
                &[],
            )
        }

        "connectKey" | "keyConnect" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let api_key =
                req_non_empty_str(params, &["key", "api_key", "apiKey", "token"], "key")?;
            let mut body = clone_body_without_keys(
                params,
                &["integration_id", "integrationId", "provider_id", "providerId", "id"],
            );
            if let Some(obj) = body.as_object_mut() {
                obj.insert("key".to_string(), json!(api_key));
            }
            let path = format!("/api/v1/integrations/{encoded_id}/connect/key");
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(body),
                &[],
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_INTEGRATIONS);
            let _ = cache_clear_scope(host, CACHE_SCOPE_CREDENTIALS);
            Ok(resp)
        }

        "connectExternal" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let body = clone_body_without_keys(
                params,
                &["integration_id", "integrationId", "provider_id", "providerId", "id"],
            );
            let path = format!("/api/v1/integrations/{encoded_id}/connect/external");
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(body),
                &[],
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_INTEGRATIONS);
            let _ = cache_clear_scope(host, CACHE_SCOPE_CREDENTIALS);
            Ok(resp)
        }

        "oauthStart" | "startOAuth" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let mut body = clone_body_without_keys(
                params,
                &["integration_id", "integrationId", "provider_id", "providerId", "id"],
            );
            if let Some(obj) = body.as_object_mut() {
                if !obj.contains_key("start_loopback") {
                    obj.insert("start_loopback".to_string(), json!(false));
                }
            }
            let path = format!("/api/v1/integrations/{encoded_id}/connect/oauth");
            authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(body),
                &[],
            )
        }

        "oauthPoll" | "pollOAuth" | "devicePoll" | "pollDevice" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let encoded_attempt = extract_attempt_id(params)?;
            let path =
                format!("/api/v1/integrations/{encoded_id}/connect/oauth/{encoded_attempt}");
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::GET,
                &path,
                &[],
                None,
                &[],
            )?;
            if resp.get("status").and_then(Value::as_str) == Some("complete") {
                let _ = cache_clear_scope(host, CACHE_SCOPE_INTEGRATIONS);
                let _ = cache_clear_scope(host, CACHE_SCOPE_CREDENTIALS);
            }
            Ok(resp)
        }

        "oauthCancel" | "cancelOAuth" | "deviceCancel" | "cancelDevice" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let encoded_attempt = extract_attempt_id(params)?;
            let path =
                format!("/api/v1/integrations/{encoded_id}/connect/oauth/{encoded_attempt}");
            authed_http_json_with_headers(
                host,
                req_id,
                Method::DELETE,
                &path,
                &[],
                None,
                &[],
            )
        }

        "oauthComplete" | "completeOAuth" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let encoded_attempt = extract_attempt_id(params)?;
            let redirect_url = opt_non_empty_str(
                params,
                &["redirect_url", "redirectUrl", "url", "pasted_url", "pastedUrl"],
            );
            let code = opt_non_empty_str(params, &["code"]);
            let input = opt_non_empty_str(params, &["input"]);
            if redirect_url.is_none() && code.is_none() && input.is_none() {
                return Err(HostError::invalid_arguments(
                    "OAuth completion requires non-empty 'redirect_url', 'code', or 'input'",
                ));
            }
            let mut body = Map::new();
            if let Some(ru) = redirect_url {
                body.insert("redirect_url".to_string(), json!(ru));
            }
            if let Some(c) = code {
                body.insert("code".to_string(), json!(c));
            }
            if let Some(inp) = input {
                body.insert("input".to_string(), json!(inp));
            }
            if let Some(label) = opt_non_empty_str(params, &["label"]) {
                body.insert("label".to_string(), json!(label));
            }
            if let Some(activate) = opt_bool(params, &["activate"]) {
                body.insert("activate".to_string(), json!(activate));
            }
            let path = format!(
                "/api/v1/integrations/{encoded_id}/connect/oauth/{encoded_attempt}/complete"
            );
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(Value::Object(body)),
                &[],
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_INTEGRATIONS);
            let _ = cache_clear_scope(host, CACHE_SCOPE_CREDENTIALS);
            Ok(resp)
        }

        "deviceStart" | "startDevice" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let mut body = clone_body_without_keys(
                params,
                &["integration_id", "integrationId", "provider_id", "providerId", "id"],
            );
            if let Some(obj) = body.as_object_mut() {
                let has_method = opt_non_empty_str(params, &["method_id", "methodId", "methodID"])
                    .is_some();
                if !has_method {
                    obj.insert("method_id".to_string(), json!("device"));
                }
            }
            let path = format!("/api/v1/integrations/{encoded_id}/connect/oauth");
            authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(body),
                &[],
            )
        }

        "commandStart" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let body = clone_body_without_keys(
                params,
                &["integration_id", "integrationId", "provider_id", "providerId", "id"],
            );
            let path = format!("/api/v1/integrations/{encoded_id}/connect/command");
            authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                Some(body),
                &[],
            )
        }

        "commandPoll" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let encoded_attempt = extract_attempt_id(params)?;
            let path =
                format!("/api/v1/integrations/{encoded_id}/connect/command/{encoded_attempt}");
            authed_http_json_with_headers(host, req_id, Method::GET, &path, &[], None, &[])
        }

        "commandCancel" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_integration_id(params)?;
            let encoded_attempt = extract_attempt_id(params)?;
            let path =
                format!("/api/v1/integrations/{encoded_id}/connect/command/{encoded_attempt}");
            authed_http_json_with_headers(host, req_id, Method::DELETE, &path, &[], None, &[])
        }

        "registerWellKnown" | "wellKnown" => {
            let _ = require_bearer_token(host)?;
            let origin = req_non_empty_str(params, &["origin", "url"], "origin")?;
            let mut body = Map::new();
            body.insert("origin".to_string(), json!(origin));
            if let Some(offline_fallback) = opt_bool(params, &["offline_fallback", "offlineFallback"])
            {
                body.insert("offline_fallback".to_string(), json!(offline_fallback));
            }
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/integrations/wellknown",
                &[],
                Some(Value::Object(body)),
                &[],
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_INTEGRATIONS);
            Ok(resp)
        }

        // Multi-account convenience aliases delegating cleanly to `/api/v1/credentials/*`
        "accounts" | "listAccounts" => handle_credentials(host, req_id, "list", params),
        "activateAccount" => handle_credentials(host, req_id, "activate", params),
        "renameAccount" => handle_credentials(host, req_id, "update", params),
        "revokeAccount" => handle_credentials(host, req_id, "revoke", params),

        _ => Err(HostError::unknown_command(&format!(
            "integrations.{action}"
        ))),
    }
}

// ============================================================================
// `credentials.*` Namespace
// ============================================================================

fn extract_credential_id(params: &Value) -> HostResult<String> {
    let raw = req_non_empty_str(
        params,
        &["credential_id", "credentialId", "id"],
        "credential_id",
    )?;
    encode_path_segment(raw)
}

pub fn handle_credentials(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    match action {
        "list" => {
            let _ = require_bearer_token(host)?;
            let mut query = Vec::new();
            let cache_key = match opt_non_empty_str(
                params,
                &["integration_id", "integrationId", "integrationID", "provider_id"],
            ) {
                Some(int_id) => {
                    query.push(("integration_id", int_id.to_string()));
                    format!("list:{int_id}")
                }
                None => "list".to_string(),
            };
            v271_get_json_cached(
                host,
                req_id,
                CACHE_SCOPE_CREDENTIALS,
                &cache_key,
                "/api/v1/credentials",
                &query,
            )
        }

        "get" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_credential_id(params)?;
            let path = format!("/api/v1/credentials/{encoded_id}");
            let cache_key = format!("item:{encoded_id}");
            v271_get_json_cached(
                host,
                req_id,
                CACHE_SCOPE_CREDENTIALS,
                &cache_key,
                &path,
                &[],
            )
        }

        "create" => {
            let _ = require_bearer_token(host)?;
            let integration_id = req_non_empty_str(
                params,
                &["integration_id", "integrationId", "integrationID"],
                "integration_id",
            )?;
            if params.get("value").is_none() {
                return Err(HostError::invalid_arguments(
                    "Missing required 'value' credential payload",
                ));
            }
            let mut body = params.clone();
            if let Some(obj) = body.as_object_mut() {
                obj.insert("integration_id".to_string(), json!(integration_id));
            }
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/credentials",
                &[],
                Some(body),
                &[],
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_CREDENTIALS);
            let _ = cache_clear_scope(host, CACHE_SCOPE_INTEGRATIONS);
            Ok(resp)
        }

        "upsert" => {
            if opt_non_empty_str(params, &["credential_id", "credentialId", "id"]).is_some() {
                handle_credentials(host, req_id, "update", params)
            } else {
                handle_credentials(host, req_id, "create", params)
            }
        }

        "update" | "patch" | "rename" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_credential_id(params)?;
            let body = clone_body_without_keys(params, &["id", "credential_id", "credentialId"]);
            let path = format!("/api/v1/credentials/{encoded_id}");
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::PATCH,
                &path,
                &[],
                Some(body),
                &[],
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_CREDENTIALS);
            let _ = cache_clear_scope(host, CACHE_SCOPE_INTEGRATIONS);
            Ok(resp)
        }

        "revoke" | "delete" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_credential_id(params)?;
            let path = format!("/api/v1/credentials/{encoded_id}");
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::DELETE,
                &path,
                &[],
                None,
                &[],
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_CREDENTIALS);
            let _ = cache_clear_scope(host, CACHE_SCOPE_INTEGRATIONS);
            Ok(resp)
        }

        "activate" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_credential_id(params)?;
            let path = format!("/api/v1/credentials/{encoded_id}/activate");
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                &path,
                &[],
                None,
                &[],
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_CREDENTIALS);
            let _ = cache_clear_scope(host, CACHE_SCOPE_INTEGRATIONS);
            Ok(resp)
        }

        "export" => {
            let _ = require_bearer_token(host)?;
            authed_http_json_with_headers(
                host,
                req_id,
                Method::GET,
                "/api/v1/credentials/export",
                &[],
                None,
                &[],
            )
        }

        "import" => {
            let _ = require_bearer_token(host)?;
            let payload = match params.get("payload") {
                Some(inner) if inner.is_object() => inner.clone(),
                _ if params.is_object() => params.clone(),
                _ => {
                    return Err(HostError::invalid_arguments(
                        "Import payload must be a JSON object",
                    ));
                }
            };
            let resp = authed_http_json_with_headers(
                host,
                req_id,
                Method::POST,
                "/api/v1/credentials/import",
                &[],
                Some(payload),
                &[],
            )?;
            let _ = cache_clear_scope(host, CACHE_SCOPE_CREDENTIALS);
            let _ = cache_clear_scope(host, CACHE_SCOPE_INTEGRATIONS);
            Ok(resp)
        }

        "test" => {
            let _ = require_bearer_token(host)?;
            let encoded_id = extract_credential_id(params)?;
            let path = format!("/api/v1/credentials/{encoded_id}");
            // Live uncached server check confirming credential status & expiry.
            let cred = authed_http_json_with_headers(
                host,
                req_id,
                Method::GET,
                &path,
                &[],
                None,
                &[],
            )?;
            let now_ms = Utc::now().timestamp_millis();
            let expires_at_ms = cred.get("expires_at_ms").and_then(Value::as_i64);
            let has_refresh = cred
                .get("has_refresh_token")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            let expired = expires_at_ms.is_some_and(|exp| exp > 0 && exp <= now_ms);
            let needs_reauth = expired && !has_refresh;
            Ok(json!({
                "ok": !needs_reauth,
                "credential_id": cred.get("credential_id").or_else(|| cred.get("id")).cloned().unwrap_or(json!(encoded_id)),
                "active": cred.get("active").and_then(Value::as_bool).unwrap_or(false),
                "expired": expired,
                "needs_reauth": needs_reauth,
                "verified_at_ms": now_ms,
                "credential": cred,
            }))
        }

        _ => Err(HostError::unknown_command(&format!("credentials.{action}"))),
    }
}
