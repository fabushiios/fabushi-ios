//! RPC handlers for the `fapp.*` offline `.fapp` Mini-App runtime and marketplace/sync namespace.
//!
//! Combines:
//! - Zero-JIT App Store Guideline 3.3.2-compliant local `IosFappCore` operations (Ed25519 trust
//!   store, archive inspection, transactional A/B slot install with Permission Diff Gate,
//!   atomic rollback, uninstall, constant-time SHA-256 asset serving, `fabushi.host.v1` bridge
//!   RPC dispatch, L1 declarative UI tree, SQLite LWW sync deltas, crash circuit breaker, and
//!   deterministic WASM logic execution).
//! - Generation-fenced remote marketplace & sync routes under `/api/v1/fabushi/apps/*` via
//!   `crate::v271_http`.

use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use base64::Engine;
use reqwest::header::{CONTENT_TYPE, RETRY_AFTER};
use reqwest::Method;
use serde::Serialize;
use serde_json::{json, Value};

use crate::error::{HostError, HostResult};
use crate::fapp_runtime::{
    is_valid_app_id, sha256_hex, verify_bytes_sha256_ct, AppSyncDeltaBatch, SemVer, WasmVal,
    FABUSHI_FAPP_MIME_TYPE, MAX_FAPP_COMPRESSED_BYTES,
};
use crate::host::FabushiAppHost;
use crate::v271_http::{
    build_endpoint_url, build_http_client, cache_delete, encode_path_segment, parse_server_error,
    require_bearer_token, v271_delete_json, v271_get_bytes, v271_get_json_cached, v271_post_json,
    v271_put_json,
};

fn to_val<T: Serialize>(value: T) -> HostResult<Value> {
    serde_json::to_value(value).map_err(|e| HostError::internal(format!("Serialization failed: {e}")))
}

fn opt_str<'a>(params: &'a Value, primary: &str, alias: &str) -> Option<&'a str> {
    params
        .get(primary)
        .or_else(|| params.get(alias))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
}

fn req_str<'a>(params: &'a Value, primary: &str, alias: &str) -> HostResult<&'a str> {
    opt_str(params, primary, alias).ok_or_else(|| {
        HostError::invalid_arguments(format!("Missing required string parameter '{primary}'"))
    })
}

fn opt_bool(params: &Value, primary: &str, alias: &str, default: bool) -> bool {
    params
        .get(primary)
        .or_else(|| params.get(alias))
        .and_then(Value::as_bool)
        .unwrap_or(default)
}

fn req_bool(params: &Value, primary: &str, alias: &str) -> HostResult<bool> {
    params
        .get(primary)
        .or_else(|| params.get(alias))
        .and_then(Value::as_bool)
        .ok_or_else(|| {
            HostError::invalid_arguments(format!("Missing required boolean parameter '{primary}'"))
        })
}

fn opt_u64(params: &Value, primary: &str, alias: &str, default: u64) -> u64 {
    params
        .get(primary)
        .or_else(|| params.get(alias))
        .and_then(Value::as_u64)
        .unwrap_or(default)
}

fn decode_fapp_b64(params: &Value) -> HostResult<Vec<u8>> {
    let raw_b64 = req_str(params, "fapp_bytes_b64", "fappBytesB64")?;
    let bytes = BASE64_STANDARD.decode(raw_b64).map_err(|e| {
        HostError::invalid_arguments(format!("Invalid base64 in 'fapp_bytes_b64': {e}"))
    })?;
    if bytes.is_empty() {
        return Err(HostError::invalid_arguments(
            "'fapp_bytes_b64' decoded to empty payload",
        ));
    }
    if bytes.len() > MAX_FAPP_COMPRESSED_BYTES {
        return Err(HostError::invalid_arguments(format!(
            ".fapp archive ({} bytes) exceeds maximum limit ({MAX_FAPP_COMPRESSED_BYTES} bytes)",
            bytes.len()
        )));
    }
    Ok(bytes)
}

fn parse_wasm_args(params: &Value) -> HostResult<Vec<WasmVal>> {
    match params.get("args") {
        None | Some(Value::Null) => Ok(Vec::new()),
        Some(Value::Array(arr)) => {
            let mut out = Vec::with_capacity(arr.len());
            for item in arr {
                if let Some(n) = item.as_i64() {
                    if let Ok(v32) = i32::try_from(n) {
                        out.push(WasmVal::I32(v32));
                    } else {
                        out.push(WasmVal::I64(n));
                    }
                } else if let Ok(v) = serde_json::from_value::<WasmVal>(item.clone()) {
                    out.push(v);
                } else {
                    return Err(HostError::invalid_arguments(
                        "Invalid WASM argument value in 'args'",
                    ));
                }
            }
            Ok(out)
        }
        _ => Err(HostError::invalid_arguments(
            "Parameter 'args' must be a JSON array",
        )),
    }
}

pub fn handle_fapp(
    host: &FabushiAppHost,
    req_id: &str,
    action: &str,
    params: &Value,
) -> HostResult<Value> {
    match action {
        // ====================================================================
        // 1. Local Offline `IosFappCore` Policy & Lifecycle Operations
        // ====================================================================
        "status" => Ok(json!({
            "platform": host.fapp_core.platform(),
            "allowLocalDev": host.fapp_core.allow_local_dev(),
            "offlineMode": host.fapp_core.offline_mode(),
            "trustedKeyCount": host.fapp_core.trusted_public_keys_snapshot().len(),
            "installedCount": host.fapp_core.list_installed_apps().len(),
        })),

        "addTrustedPublicKey" => {
            let key_id = req_str(params, "key_id", "keyId")?.to_string();
            let public_key_hex = req_str(params, "public_key_hex", "publicKeyHex")?.to_string();
            host.fapp_core
                .add_trusted_public_key(key_id.clone(), public_key_hex)?;
            Ok(json!({
                "added": true,
                "keyId": key_id,
                "trustedKeyCount": host.fapp_core.trusted_public_keys_snapshot().len(),
            }))
        }

        "setAllowLocalDev" => {
            let allow = req_bool(params, "allow", "allowLocalDev")?;
            host.fapp_core.set_allow_local_dev(allow);
            Ok(json!({ "allowLocalDev": allow }))
        }

        "setAllowSelfSignedCommunity" => {
            let allow = req_bool(params, "allow", "allowSelfSignedCommunity")?;
            host.fapp_core.set_allow_self_signed_community(allow);
            Ok(json!({ "allowSelfSignedCommunity": allow }))
        }

        "setOfflineMode" => {
            let offline = req_bool(params, "offline", "offlineMode")?;
            host.fapp_core.set_offline_mode(offline);
            Ok(json!({ "offlineMode": offline }))
        }

        "inspectPackage" => {
            let bytes = decode_fapp_b64(params)?;
            let report = host
                .fapp_core
                .inspect_package(&bytes)
                .map_err(HostError::from)?;
            to_val(report)
        }

        "installPackage" => {
            let bytes = decode_fapp_b64(params)?;
            let approved_diff = opt_bool(params, "approved_diff", "approvedDiff", false);
            let outcome = host
                .fapp_core
                .install_package(&bytes, approved_diff)
                .map_err(HostError::from)?;
            to_val(outcome)
        }

        "rollbackApp" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let record = host
                .fapp_core
                .rollback_app(app_id)
                .map_err(HostError::from)?;
            to_val(record)
        }

        "uninstallApp" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let purge_data = opt_bool(params, "purge_data", "purgeData", false);
            let removed = host
                .fapp_core
                .uninstall_app(app_id, purge_data)
                .map_err(HostError::from)?;
            Ok(json!({
                "uninstalled": removed,
                "appId": app_id,
                "purgedData": purge_data,
            }))
        }

        "listInstalledApps" => {
            let apps = host.fapp_core.list_installed_apps();
            to_val(apps)
        }

        "getInstalledApp" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let rec = host
                .fapp_core
                .get_installed_app(app_id)
                .ok_or_else(|| HostError::new("app_not_found", app_id, false))?;
            to_val(rec)
        }

        "resolveAsset" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let rel_path = params
                .get("rel_path")
                .or_else(|| params.get("relPath"))
                .and_then(Value::as_str)
                .unwrap_or("");
            let asset = host
                .fapp_core
                .resolve_asset(app_id, rel_path)
                .map_err(HostError::from)?;
            let bytes_b64 = BASE64_STANDARD.encode(&asset.bytes);
            Ok(json!({
                "appId": asset.app_id,
                "relPath": asset.rel_path,
                "bytes_b64": bytes_b64,
                "mime_type": asset.mime_type,
                "csp_header": asset.csp_header,
                "sha256": asset.sha256,
            }))
        }

        "dispatchBridgeRpc" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let request_json = if let Some(raw) = opt_str(params, "request_json", "requestJson") {
                raw.to_string()
            } else if let Some(obj) = params.get("request") {
                serde_json::to_string(obj).map_err(|e| {
                    HostError::invalid_arguments(format!("Failed to serialize 'request': {e}"))
                })?
            } else {
                return Err(HostError::invalid_arguments(
                    "Missing 'request_json' (or 'request') parameter",
                ));
            };
            let resp = host
                .fapp_core
                .dispatch_bridge_rpc(app_id, &request_json)
                .map_err(HostError::from)?;
            to_val(resp)
        }

        "getDeclarativeUi" => {
            let app_id = req_str(params, "app_id", "appId")?;
            host.fapp_core
                .get_declarative_ui(app_id)
                .map_err(HostError::from)
        }

        "exportSyncDeltas" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let since_rev = opt_u64(params, "since_rev", "sinceRev", 0);
            let batch = host
                .fapp_core
                .export_sync_deltas(app_id, since_rev)
                .map_err(HostError::from)?;
            to_val(batch)
        }

        "mergeSyncDeltas" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let batch: AppSyncDeltaBatch = if let Some(raw) =
                opt_str(params, "batch_json", "batchJson")
            {
                serde_json::from_str(raw).map_err(|e| {
                    HostError::invalid_arguments(format!("Invalid 'batch_json': {e}"))
                })?
            } else if let Some(val) = params.get("batch") {
                serde_json::from_value(val.clone()).map_err(|e| {
                    HostError::invalid_arguments(format!("Invalid 'batch' object: {e}"))
                })?
            } else {
                return Err(HostError::invalid_arguments(
                    "Missing 'batch_json' (or 'batch') parameter",
                ));
            };
            let report = host
                .fapp_core
                .merge_sync_deltas(app_id, &batch)
                .map_err(HostError::from)?;
            to_val(report)
        }

        "recordAppCrash" | "recordCrash" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let reason = opt_str(params, "reason", "message").unwrap_or("runtime crash");
            let decision = if let Some(now_ms) = params
                .get("now_ms")
                .or_else(|| params.get("nowMs"))
                .and_then(Value::as_i64)
            {
                host.fapp_core.record_crash_at(app_id, reason, now_ms)
            } else {
                host.fapp_core.record_crash(app_id, reason)
            }
            .map_err(HostError::from)?;
            to_val(decision)
        }

        "clearCrashState" | "reenableApp" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let record = host
                .fapp_core
                .clear_crash_state(app_id)
                .map_err(HostError::from)?;
            to_val(record)
        }

        "approveOnceRpc" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let method = req_str(params, "method", "rpcMethod")?;
            let rpc_params = params.get("params").cloned().unwrap_or_else(|| json!({}));
            let approval_id = host.fapp_core.approve_once_rpc(app_id, method, &rpc_params);
            Ok(json!({ "approvalId": approval_id }))
        }

        "executeWasmExport" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let export_name = req_str(params, "export_name", "exportName")?;
            let args = parse_wasm_args(params)?;
            let outcome = host
                .fapp_core
                .execute_wasm_export(app_id, export_name, &args)
                .map_err(HostError::from)?;
            to_val(outcome)
        }

        // ====================================================================
        // 2. Remote Server Marketplace & Sync Routes (`/api/v1/fabushi/apps/*`)
        // ====================================================================
        "catalogList" => {
            let mut query: Vec<(&str, String)> = Vec::new();
            if let Some(q) = opt_str(params, "q", "query") {
                query.push(("q", q.to_string()));
            }
            if let Some(cat) = opt_str(params, "category", "category") {
                query.push(("category", cat.to_string()));
            }
            if let Some(plat) = opt_str(params, "platform", "platform") {
                query.push(("platform", plat.to_string()));
            }
            if let Some(tier) = opt_str(params, "trust_tier", "trustTier") {
                query.push(("trustTier", tier.to_string()));
            }
            let cache_key = if query.is_empty() {
                "list:all".to_string()
            } else {
                let joined = query
                    .iter()
                    .map(|(k, v)| format!("{k}={v}"))
                    .collect::<Vec<_>>()
                    .join("&");
                format!("list:{joined}")
            };
            v271_get_json_cached(
                host,
                req_id,
                "fapp_catalog",
                &cache_key,
                "/api/v1/fabushi/apps/catalog",
                &query,
            )
        }

        "catalogDetail" => {
            let app_id = req_str(params, "app_id", "appId")?;
            if !is_valid_app_id(app_id) {
                return Err(HostError::invalid_arguments(format!(
                    "Invalid reverse-DNS app_id '{app_id}'"
                )));
            }
            let seg = encode_path_segment(app_id)?;
            let path = format!("/api/v1/fabushi/apps/catalog/{seg}");
            v271_get_json_cached(
                host,
                req_id,
                "fapp_catalog",
                &format!("detail:{app_id}"),
                &path,
                &[],
            )
        }

        "publishPackage" => {
            let bytes = decode_fapp_b64(params)?;
            let token = require_bearer_token(host)?;
            let client = host.client();
            let (base_url, device_id) = host.with_fenced_session_read(&client, || {
                Ok((host.current_server_url(), client.http_client.device_id()))
            })?;
            let url = build_endpoint_url(&base_url, "/api/v1/fabushi/apps/packages", &[])?;
            let http = build_http_client(host, &client)?;

            host.run_cancellable(req_id, async move {
                let resp = http
                    .request(Method::POST, url)
                    .header("X-Device-Id", device_id)
                    .header(CONTENT_TYPE, FABUSHI_FAPP_MIME_TYPE)
                    .bearer_auth(token)
                    .body(bytes)
                    .send()
                    .await
                    .map_err(|e| {
                        if e.is_timeout() {
                            HostError::new("timeout", e.to_string(), true)
                        } else {
                            HostError::network(e.to_string())
                        }
                    })?;
                let status = resp.status();
                let retry_after = resp
                    .headers()
                    .get(RETRY_AFTER)
                    .and_then(|v| v.to_str().ok())
                    .map(str::to_string);
                let text = resp.text().await.map_err(|e| HostError::network(e.to_string()))?;
                if !status.is_success() {
                    return Err(parse_server_error(
                        status.as_u16(),
                        &text,
                        retry_after.as_deref(),
                    ));
                }
                serde_json::from_str::<Value>(text.trim()).map_err(|e| {
                    HostError::invalid_json(format!(
                        "Failed to decode publishPackage JSON response: {e}"
                    ))
                })
            })
        }

        "downloadPackage" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let version = req_str(params, "version", "version")?;
            let (bytes, sha256) = download_verified_package_bytes(host, req_id, app_id, version, params)?;
            Ok(json!({
                "appId": app_id,
                "version": version,
                "sha256": sha256,
                "sizeBytes": bytes.len(),
                "fapp_bytes_b64": BASE64_STANDARD.encode(&bytes),
            }))
        }

        "downloadAndInstall" => {
            let app_id = req_str(params, "app_id", "appId")?;
            let version = req_str(params, "version", "version")?;
            let approved_diff = opt_bool(params, "approved_diff", "approvedDiff", false);
            let (bytes, _) = download_verified_package_bytes(host, req_id, app_id, version, params)?;
            let outcome = host
                .fapp_core
                .install_package(&bytes, approved_diff)
                .map_err(HostError::from)?;
            to_val(outcome)
        }

        "installedStateGet" => v271_get_json_cached(
            host,
            req_id,
            "fapp_installed",
            "state",
            "/api/v1/fabushi/apps/installed",
            &[],
        ),

        "installedStatePut" => {
            let body = if let Some(payload) = params.get("state").or_else(|| params.get("body")) {
                payload.clone()
            } else {
                params.clone()
            };
            let resp = v271_put_json(
                host,
                req_id,
                "/api/v1/fabushi/apps/installed",
                &[],
                Some(body),
            )?;
            let _ = cache_delete(host, "fapp_installed", "state");
            Ok(resp)
        }

        "installedStateDelete" => {
            let app_id = req_str(params, "app_id", "appId")?;
            if !is_valid_app_id(app_id) {
                return Err(HostError::invalid_arguments(format!(
                    "Invalid reverse-DNS app_id '{app_id}'"
                )));
            }
            let seg = encode_path_segment(app_id)?;
            let path = format!("/api/v1/fabushi/apps/installed/{seg}");
            let resp = v271_delete_json(host, req_id, &path, &[], None)?;
            let _ = cache_delete(host, "fapp_installed", "state");
            Ok(resp)
        }

        "syncPull" => {
            let app_id = req_str(params, "app_id", "appId")?;
            if !is_valid_app_id(app_id) {
                return Err(HostError::invalid_arguments(format!(
                    "Invalid reverse-DNS app_id '{app_id}'"
                )));
            }
            let since_rev = opt_u64(params, "since_rev", "sinceRev", 0);
            let merge_local = opt_bool(params, "merge_local", "mergeLocal", true);
            let seg = encode_path_segment(app_id)?;
            let path = format!("/api/v1/fabushi/apps/{seg}/sync");
            let query = [("sinceRev", since_rev.to_string())];
            let remote_val = v271_get_json_cached(
                host,
                req_id,
                "fapp_sync",
                &format!("pull:{app_id}:{since_rev}"),
                &path,
                &query,
            )?;
            if merge_local {
                if let Ok(batch) = serde_json::from_value::<AppSyncDeltaBatch>(remote_val.clone()) {
                    let merge_report = host
                        .fapp_core
                        .merge_sync_deltas(app_id, &batch)
                        .map_err(HostError::from)?;
                    return Ok(json!({
                        "batch": remote_val,
                        "mergeReport": merge_report,
                    }));
                }
            }
            Ok(remote_val)
        }

        "syncPush" => {
            let app_id = req_str(params, "app_id", "appId")?;
            if !is_valid_app_id(app_id) {
                return Err(HostError::invalid_arguments(format!(
                    "Invalid reverse-DNS app_id '{app_id}'"
                )));
            }
            let batch: AppSyncDeltaBatch = if let Some(val) = params.get("batch") {
                serde_json::from_value(val.clone()).map_err(|e| {
                    HostError::invalid_arguments(format!("Invalid 'batch' payload: {e}"))
                })?
            } else if let Some(raw) = opt_str(params, "batch_json", "batchJson") {
                serde_json::from_str(raw).map_err(|e| {
                    HostError::invalid_arguments(format!("Invalid 'batch_json' payload: {e}"))
                })?
            } else {
                let since_rev = opt_u64(params, "since_rev", "sinceRev", 0);
                host.fapp_core
                    .export_sync_deltas(app_id, since_rev)
                    .map_err(HostError::from)?
            };
            let seg = encode_path_segment(app_id)?;
            let path = format!("/api/v1/fabushi/apps/{seg}/sync");
            let body = to_val(&batch)?;
            let remote_val = v271_post_json(host, req_id, &path, &[], Some(body))?;
            let merge_local = opt_bool(params, "merge_local", "mergeLocal", true);
            if merge_local {
                if let Ok(merged_batch) =
                    serde_json::from_value::<AppSyncDeltaBatch>(remote_val.clone())
                {
                    if merged_batch.app_id == app_id {
                        let merge_report = host
                            .fapp_core
                            .merge_sync_deltas(app_id, &merged_batch)
                            .map_err(HostError::from)?;
                        return Ok(json!({
                            "batch": remote_val,
                            "mergeReport": merge_report,
                        }));
                    }
                }
            }
            Ok(remote_val)
        }

        _ => Err(HostError::unknown_command(&format!("fapp.{action}"))),
    }
}

fn download_verified_package_bytes(
    host: &FabushiAppHost,
    req_id: &str,
    app_id: &str,
    version: &str,
    params: &Value,
) -> HostResult<(Vec<u8>, String)> {
    if !is_valid_app_id(app_id) {
        return Err(HostError::invalid_arguments(format!(
            "Invalid reverse-DNS app_id '{app_id}'"
        )));
    }
    if SemVer::parse(version).is_none() {
        return Err(HostError::invalid_arguments(format!(
            "Invalid SemVer '{version}'"
        )));
    }
    let app_seg = encode_path_segment(app_id)?;
    let ver_seg = encode_path_segment(&format!("{version}.fapp"))?;
    let path = format!("/api/v1/fabushi/apps/packages/{app_seg}/{ver_seg}");
    let (bytes, _content_type) =
        v271_get_bytes(host, req_id, &path, &[], MAX_FAPP_COMPRESSED_BYTES)?;
    if let Some(expected_sha) = opt_str(params, "expected_sha256", "expectedSha256") {
        if !verify_bytes_sha256_ct(&bytes, expected_sha) {
            return Err(HostError::new(
                "integrity_failed",
                format!(
                    "Downloaded package '{app_id}@{version}' failed expected SHA-256 verification"
                ),
                false,
            ));
        }
    }
    let actual_sha = sha256_hex(&bytes);
    Ok((bytes, actual_sha))
}
