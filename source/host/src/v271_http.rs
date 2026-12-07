//! Shared generation-fenced HTTP + SQLite offline cache helper for Fabushi v2.7.1 namespaces.
//!
//! All outbound requests:
//! - Enforce fail-closed relative path validation against `host.current_server_url()`
//!   (default `https://connect.ombhrum.com`).
//! - Read the Bearer session token atomically via `host.fenced_client_token(&client)`.
//! - Honor the active `TelegramClient` proxy policy (HTTP/SOCKS5 or direct fail-closed).
//! - Execute cooperatively inside `host.run_cancellable(req_id, ...)` with per-poll generation
//!   fencing (`PerPollFencedFuture`).
//! - Preserve structured HTTP 402/429/4xx/5xx error payloads (`retry_after`, `limitName`, `code`).

use std::time::Duration;

use gpui_telegram_client::client::TelegramClient;
use reqwest::header::{CONTENT_TYPE, RETRY_AFTER};
use reqwest::{Client, Method, Url};
use serde_json::{json, Value};

use crate::error::{HostError, HostResult};
use crate::host::FabushiAppHost;

/// Default maximum binary download size (64 MiB — matches canonical `.fapp` archive limit).
pub const DEFAULT_MAX_DOWNLOAD_BYTES: usize = 64 * 1024 * 1024;

const ALLOWED_PATH_PREFIXES: &[&str] = &[
    "/api/v1/",
    "/api/experimental/",
    "/api/integration",
    "/api/credential",
    "/xrpc/",
    "/mcp",
    "/oauth/",
    "/.well-known/",
    "/health",
    "/ready",
];

/// Validates and percent-encodes a single URL path segment, rejecting traversal or control bytes.
pub fn encode_path_segment(segment: &str) -> HostResult<String> {
    let trimmed = segment.trim();
    if trimmed.is_empty()
        || trimmed == "."
        || trimmed == ".."
        || trimmed.contains('/')
        || trimmed.contains('\\')
        || trimmed.contains('\0')
        || trimmed.chars().any(|c| c.is_control())
    {
        return Err(HostError::invalid_arguments(format!(
            "Invalid URL path segment '{segment}'"
        )));
    }
    let mut encoded = String::with_capacity(trimmed.len());
    for byte in trimmed.bytes() {
        if byte.is_ascii_alphanumeric()
            || matches!(byte, b'-' | b'_' | b'.' | b'~' | b':' | b'@')
        {
            encoded.push(byte as char);
        } else {
            encoded.push_str(&format!("%{byte:02X}"));
        }
    }
    Ok(encoded)
}

/// Validates a relative backend endpoint path and builds a normalized request URL.
pub fn build_endpoint_url(
    base_url: &str,
    path: &str,
    query: &[(&str, String)],
) -> HostResult<Url> {
    let trimmed_path = path.trim();
    if !trimmed_path.starts_with('/')
        || trimmed_path.starts_with("//")
        || trimmed_path.contains("://")
        || trimmed_path.contains('\\')
        || trimmed_path
            .chars()
            .any(|c| c.is_whitespace() || c.is_control())
    {
        return Err(HostError::invalid_arguments(format!(
            "Endpoint path must be a clean relative path starting with '/': '{path}'"
        )));
    }

    let path_without_query = trimmed_path.split('?').next().unwrap_or(trimmed_path);
    if path_without_query
        .split('/')
        .any(|seg| seg == ".." || seg == ".")
    {
        return Err(HostError::invalid_arguments(format!(
            "Endpoint path must not contain dot traversal segments: '{path}'"
        )));
    }

    let prefix_allowed = ALLOWED_PATH_PREFIXES
        .iter()
        .any(|prefix| path_without_query == *prefix || path_without_query.starts_with(prefix));
    if !prefix_allowed {
        return Err(HostError::invalid_arguments(format!(
            "Endpoint path '{path}' is outside allowed backend API prefixes"
        )));
    }

    let normalized_base = base_url.trim().trim_end_matches('/');
    let full = format!("{normalized_base}{trimmed_path}");
    let mut url = Url::parse(&full).map_err(|e| {
        HostError::invalid_arguments(format!("Failed to build endpoint URL '{full}': {e}"))
    })?;
    if !matches!(url.scheme(), "http" | "https") {
        return Err(HostError::invalid_arguments(format!(
            "Unsupported endpoint URL scheme '{}'",
            url.scheme()
        )));
    }
    if !query.is_empty() {
        let mut pairs = url.query_pairs_mut();
        for (k, v) in query {
            if !k.trim().is_empty() {
                pairs.append_pair(k, v);
            }
        }
    }
    Ok(url)
}

/// Builds a pure-rustls `reqwest::Client` honoring the active proxy configuration on `TelegramClient`.
pub fn build_http_client(host: &FabushiAppHost, client: &TelegramClient) -> HostResult<Client> {
    let _rt_guard = client.runtime().enter();
    let timeout = Duration::from_secs(host.http_timeout_secs.max(1));
    let proxy_cfg = client.http_client.proxy();
    let mut builder = Client::builder().timeout(timeout);
    match proxy_cfg {
        Some(ref cfg) if !cfg.is_direct() => match cfg.to_reqwest_proxy() {
            Ok(Some(proxy)) => {
                builder = builder.proxy(proxy);
            }
            Ok(None) => {
                builder = builder.no_proxy();
            }
            Err(_) if cfg.fallback_to_direct => {
                builder = builder.no_proxy();
            }
            Err(err) => return Err(HostError::from(err)),
        },
        _ => {
            builder = builder.no_proxy();
        }
    }
    builder.build().map_err(|e| {
        HostError::new(
            "proxy_error",
            format!("Failed to build HTTP client: {e}"),
            true,
        )
    })
}

/// Parses an HTTP non-2xx server response into a structured `HostError`, preserving JSON fields
/// such as `code`, `error`, `limitName`, `retry_after`, `retry_after_seconds`, and `Retry-After`.
pub fn parse_server_error(
    status: u16,
    body: &str,
    retry_after_header: Option<&str>,
) -> HostError {
    let trimmed = body.trim();
    let retryable = status == 408 || status == 429 || status >= 500;
    let code = match status {
        400 | 422 => "invalid_arguments",
        401 => "unauthorized",
        402 => "payment_required",
        403 => "permission_denied",
        404 => "not_found",
        408 => "timeout",
        409 => "conflict",
        429 => "rate_limited",
        501 => "upstream_not_implemented",
        _ => "api_error",
    };

    let detail = if trimmed.is_empty() {
        if let Some(ra) = retry_after_header.map(str::trim).filter(|s| !s.is_empty()) {
            json!({ "retry_after": ra }).to_string()
        } else {
            String::new()
        }
    } else if let Ok(mut parsed) = serde_json::from_str::<Value>(trimmed) {
        if let Some(obj) = parsed.as_object_mut() {
            if let Some(ra_raw) = retry_after_header.map(str::trim).filter(|s| !s.is_empty()) {
                if !obj.contains_key("retry_after") && !obj.contains_key("retry_after_seconds") {
                    if let Ok(secs) = ra_raw.parse::<u64>() {
                        obj.insert("retry_after".to_string(), json!(secs));
                    } else {
                        obj.insert("retry_after".to_string(), json!(ra_raw));
                    }
                }
            }
        }
        parsed.to_string()
    } else if let Some(ra) = retry_after_header.map(str::trim).filter(|s| !s.is_empty()) {
        format!("{trimmed} (retry_after={ra})")
    } else {
        trimmed.to_string()
    };

    let message = if detail.is_empty() {
        format!("HTTP {status}")
    } else {
        format!("HTTP {status}: {detail}")
    };
    HostError::new(code, message, retryable)
}

/// Returns the generation-fenced Bearer token or fails closed with `unauthorized`.
pub fn require_bearer_token(host: &FabushiAppHost) -> HostResult<String> {
    let client = host.client();
    let token = host.fenced_client_token(&client)?;
    match token.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()) {
        Some(t) => Ok(t),
        None => Err(HostError::unauthorized(
            "Authentication required: no active session bearer token",
        )),
    }
}

fn map_reqwest_error(err: reqwest::Error) -> HostError {
    if err.is_timeout() {
        HostError::new("timeout", err.to_string(), true)
    } else {
        HostError::network(err.to_string())
    }
}

/// Generation-fenced JSON HTTP call with optional extra headers (e.g. `Mcp-Session-Id`, `Idempotency-Key`).
pub fn authed_http_json_with_headers(
    host: &FabushiAppHost,
    req_id: &str,
    method: Method,
    path: &str,
    query: &[(&str, String)],
    body: Option<Value>,
    extra_headers: &[(&str, String)],
) -> HostResult<Value> {
    let client = host.client();
    let token = host.fenced_client_token(&client)?;
    let (base_url, device_id) = host.with_fenced_session_read(&client, || {
        Ok((host.current_server_url(), client.http_client.device_id()))
    })?;
    let url = build_endpoint_url(&base_url, path, query)?;
    let http = build_http_client(host, &client)?;
    let owned_headers: Vec<(String, String)> = extra_headers
        .iter()
        .map(|(k, v)| ((*k).to_string(), v.clone()))
        .collect();

    host.run_cancellable(req_id, async move {
        let mut req = http
            .request(method, url)
            .header("X-Device-Id", device_id);
        if let Some(ref bearer) = token {
            let trimmed = bearer.trim();
            if !trimmed.is_empty() {
                req = req.bearer_auth(trimmed);
            }
        }
        for (k, v) in owned_headers {
            req = req.header(k, v);
        }
        if let Some(payload) = body {
            req = req.json(&payload);
        }
        let resp = req.send().await.map_err(map_reqwest_error)?;
        let status = resp.status();
        let retry_after = resp
            .headers()
            .get(RETRY_AFTER)
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);
        let text = resp.text().await.map_err(map_reqwest_error)?;
        if !status.is_success() {
            return Err(parse_server_error(
                status.as_u16(),
                &text,
                retry_after.as_deref(),
            ));
        }
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return Ok(json!({ "ok": true }));
        }
        serde_json::from_str::<Value>(trimmed).map_err(|e| {
            HostError::invalid_json(format!(
                "Failed to decode JSON response from server: {e}"
            ))
        })
    })
}

/// Core generation-fenced JSON HTTP helper shared across all v2.7.1 handler modules.
pub fn authed_http_json(
    host: &FabushiAppHost,
    req_id: &str,
    method: Method,
    path: &str,
    query: &[(&str, String)],
    body: Option<Value>,
) -> HostResult<Value> {
    authed_http_json_with_headers(host, req_id, method, path, query, body, &[])
}

/// Core generation-fenced binary HTTP helper enforcing a strict maximum byte ceiling (iOS Jetsam safe).
pub fn authed_http_bytes(
    host: &FabushiAppHost,
    req_id: &str,
    method: Method,
    path: &str,
    query: &[(&str, String)],
    body: Option<Value>,
    max_bytes: usize,
) -> HostResult<(Vec<u8>, Option<String>)> {
    let ceiling = max_bytes.max(1);
    let client = host.client();
    let token = host.fenced_client_token(&client)?;
    let (base_url, device_id) = host.with_fenced_session_read(&client, || {
        Ok((host.current_server_url(), client.http_client.device_id()))
    })?;
    let url = build_endpoint_url(&base_url, path, query)?;
    let http = build_http_client(host, &client)?;

    host.run_cancellable(req_id, async move {
        let mut req = http
            .request(method, url)
            .header("X-Device-Id", device_id);
        if let Some(ref bearer) = token {
            let trimmed = bearer.trim();
            if !trimmed.is_empty() {
                req = req.bearer_auth(trimmed);
            }
        }
        if let Some(payload) = body {
            req = req.json(&payload);
        }
        let mut resp = req.send().await.map_err(map_reqwest_error)?;
        let status = resp.status();
        let retry_after = resp
            .headers()
            .get(RETRY_AFTER)
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);
        let content_type = resp
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);
        if !status.is_success() {
            let err_text = resp.text().await.unwrap_or_default();
            return Err(parse_server_error(
                status.as_u16(),
                &err_text,
                retry_after.as_deref(),
            ));
        }
        if let Some(declared_len) = resp.content_length() {
            if declared_len > ceiling as u64 {
                return Err(HostError::invalid_arguments(format!(
                    "Response payload ({declared_len} bytes) exceeds maximum allowed limit ({ceiling} bytes)"
                )));
            }
        }
        let mut buf = Vec::new();
        while let Some(chunk) = resp.chunk().await.map_err(map_reqwest_error)? {
            if buf.len().saturating_add(chunk.len()) > ceiling {
                return Err(HostError::invalid_arguments(format!(
                    "Response stream exceeded maximum allowed limit ({ceiling} bytes)"
                )));
            }
            buf.extend_from_slice(&chunk);
        }
        Ok((buf, content_type))
    })
}

pub fn v271_get_json(
    host: &FabushiAppHost,
    req_id: &str,
    path: &str,
    query: &[(&str, String)],
) -> HostResult<Value> {
    authed_http_json(host, req_id, Method::GET, path, query, None)
}

pub fn v271_post_json(
    host: &FabushiAppHost,
    req_id: &str,
    path: &str,
    query: &[(&str, String)],
    body: Option<Value>,
) -> HostResult<Value> {
    authed_http_json(host, req_id, Method::POST, path, query, body)
}

pub fn v271_put_json(
    host: &FabushiAppHost,
    req_id: &str,
    path: &str,
    query: &[(&str, String)],
    body: Option<Value>,
) -> HostResult<Value> {
    authed_http_json(host, req_id, Method::PUT, path, query, body)
}

pub fn v271_patch_json(
    host: &FabushiAppHost,
    req_id: &str,
    path: &str,
    query: &[(&str, String)],
    body: Option<Value>,
) -> HostResult<Value> {
    authed_http_json(host, req_id, Method::PATCH, path, query, body)
}

pub fn v271_delete_json(
    host: &FabushiAppHost,
    req_id: &str,
    path: &str,
    query: &[(&str, String)],
    body: Option<Value>,
) -> HostResult<Value> {
    authed_http_json(host, req_id, Method::DELETE, path, query, body)
}

pub fn v271_get_bytes(
    host: &FabushiAppHost,
    req_id: &str,
    path: &str,
    query: &[(&str, String)],
    max_bytes: usize,
) -> HostResult<(Vec<u8>, Option<String>)> {
    authed_http_bytes(host, req_id, Method::GET, path, query, None, max_bytes)
}

// ============================================================================
// Generation-Fenced SQLite Offline Cache Helpers (`v271_kv_cache`)
// ============================================================================

fn scoped_cache_namespace(base_url: &str, scope: &str) -> String {
    format!("{}|{}", base_url.trim_end_matches('/'), scope.trim())
}

pub fn cache_read_json(
    host: &FabushiAppHost,
    scope: &str,
    cache_key: &str,
) -> HostResult<Option<(Value, i64)>> {
    let client = host.client();
    host.with_fenced_session_read(&client, || {
        let ns = scoped_cache_namespace(&host.current_server_url(), scope);
        match host.host_db.v271_cache_get(&ns, cache_key)? {
            Some((raw, updated_at_ms)) => {
                let parsed = serde_json::from_str::<Value>(&raw).map_err(|e| {
                    HostError::storage(format!("Corrupt v271 cache JSON for {scope}/{cache_key}: {e}"))
                })?;
                Ok(Some((parsed, updated_at_ms)))
            }
            None => Ok(None),
        }
    })
}

pub fn cache_write_json(
    host: &FabushiAppHost,
    scope: &str,
    cache_key: &str,
    value: &Value,
) -> HostResult<i64> {
    let serialized = serde_json::to_string(value)
        .map_err(|e| HostError::internal(format!("Failed to serialize v271 cache JSON: {e}")))?;
    let client = host.client();
    host.with_fenced_session_read(&client, || {
        let ns = scoped_cache_namespace(&host.current_server_url(), scope);
        host.host_db.v271_cache_set(&ns, cache_key, &serialized)
    })
}

pub fn cache_delete(host: &FabushiAppHost, scope: &str, cache_key: &str) -> HostResult<bool> {
    let client = host.client();
    host.with_fenced_session_read(&client, || {
        let ns = scoped_cache_namespace(&host.current_server_url(), scope);
        host.host_db.v271_cache_delete(&ns, cache_key)
    })
}

pub fn cache_clear_scope(host: &FabushiAppHost, scope: &str) -> HostResult<usize> {
    let client = host.client();
    host.with_fenced_session_read(&client, || {
        let ns = scoped_cache_namespace(&host.current_server_url(), scope);
        host.host_db.v271_cache_delete_scope(&ns)
    })
}

pub fn cache_clear_all(host: &FabushiAppHost) -> HostResult<()> {
    let client = host.client();
    host.with_fenced_session_read(&client, || host.host_db.v271_cache_clear_all())
}

/// Performs a live `GET` and writes through to `v271_kv_cache` on success; falls back to cached
/// JSON ONLY on retryable transport/timeout failures (never masking `401`, `stale_generation`,
/// or cooperative cancellation).
pub fn v271_get_json_cached(
    host: &FabushiAppHost,
    req_id: &str,
    scope: &str,
    cache_key: &str,
    path: &str,
    query: &[(&str, String)],
) -> HostResult<Value> {
    match v271_get_json(host, req_id, path, query) {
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
