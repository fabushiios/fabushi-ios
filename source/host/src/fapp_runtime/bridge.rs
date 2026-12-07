//! Portable `fabushi.host.v1` JSON-RPC bridge dispatcher for iOS offline `.fapp` Mini-Apps.
//!
//! Enforces:
//! - Authoritative host-side `app_id` binding (prevents cross-app WebView spoofing).
//! - Deny-by-default capability attenuation (`granted_capabilities ∩ host_capabilities`).
//! - Value-bound single-use user approval for high-risk operations (`ui.openExternal`,
//!   `chat.sendData`, `workflow.trigger`, `payments`).
//! - SSRF & host-allowlist enforcement on `net.fetch` (plus strict offline mode denial).
//! - Untrusted trust-claim parameter stripping.

use std::collections::{BTreeMap, BTreeSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use parking_lot::Mutex;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue};
use reqwest::{Client, Method, Url};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use uuid::Uuid;

use super::installer::{FabushiAppInstaller, InstalledAppRecord, InstalledAppStatus};
use super::manifest::{
    default_host_capabilities, is_host_allowed_by_policy, is_public_http_url, AppPlatform,
    AppTrustTier, FABUSHI_HOST_API_VERSION, FABUSHI_HOST_PROTOCOL_V1, HIGH_RISK_CAPABILITIES,
};
use super::package::sha256_hex;
use super::sync_store::{AppStorageStore, StorageNamespace, SyncStoreError};
use super::wasm_exec::{WasmLogicRuntime, WasmVal};

/// Canonical `fabushi.host.v1` JSON-RPC error codes.
pub const RPC_ERR_INVALID_REQUEST: i32 = -32600;
pub const RPC_ERR_METHOD_NOT_FOUND: i32 = -32601;
pub const RPC_ERR_INVALID_PARAMS: i32 = -32602;
pub const RPC_ERR_INTERNAL_ERROR: i32 = -32603;
pub const RPC_ERR_PERMISSION_DENIED: i32 = -32001;
pub const RPC_ERR_APPROVAL_REQUIRED: i32 = -32002;
pub const RPC_ERR_CAPABILITY_UNSUPPORTED: i32 = -32003;
pub const RPC_ERR_NETWORK_BLOCKED: i32 = -32004;
pub const RPC_ERR_QUOTA_EXCEEDED: i32 = -32005;
pub const RPC_ERR_APP_QUARANTINED: i32 = -32006;
pub const RPC_ERR_INTEGRITY_FAILED: i32 = -32007;
pub const RPC_ERR_TIMEOUT: i32 = -32008;
pub const RPC_ERR_OFFLINE_UNAVAILABLE: i32 = -32009;

const MAX_NET_FETCH_RESPONSE_BYTES: usize = 1024 * 1024;
const NET_FETCH_TIMEOUT_SECS: u64 = 15;

const UNTRUSTED_TRUST_CLAIM_KEYS: &[&str] = &[
    "approveNode",
    "approve_node",
    "approved",
    "allowedRoots",
    "allowed_roots",
    "walletBalance",
    "wallet_balance",
    "callerIsAdmin",
    "caller_is_admin",
    "isAdmin",
    "is_admin",
    "bypassPolicy",
    "bypass_policy",
];

const FORBIDDEN_OUTBOUND_FETCH_HEADERS: &[&str] = &[
    "host",
    "cookie",
    "set-cookie",
    "origin",
    "referer",
    "proxy-authorization",
    "connection",
    "transfer-encoding",
    "content-length",
    "te",
    "upgrade",
    "keep-alive",
    "x-forwarded-for",
    "x-forwarded-host",
    "x-forwarded-proto",
];

fn default_host_protocol_v1() -> String {
    FABUSHI_HOST_PROTOCOL_V1.to_string()
}

/// App -> Host JSON-RPC request envelope (`fabushi.host.v1`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostBridgeRequest {
    #[serde(default = "default_host_protocol_v1")]
    pub protocol: String,
    pub id: String,
    #[serde(default)]
    pub app_id: String,
    pub method: String,
    #[serde(default)]
    pub params: Value,
}

/// Structured error payload inside [`HostBridgeResponse`].
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostBridgeError {
    pub code: i32,
    pub kind: String,
    pub message: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub details: Option<Value>,
}

/// Host -> App JSON-RPC response envelope (`fabushi.host.v1`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostBridgeResponse {
    #[serde(default = "default_host_protocol_v1")]
    pub protocol: String,
    pub id: String,
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub result: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<HostBridgeError>,
}

impl HostBridgeResponse {
    pub fn ok(id: impl Into<String>, result: Value) -> Self {
        Self {
            protocol: FABUSHI_HOST_PROTOCOL_V1.to_string(),
            id: id.into(),
            ok: true,
            result: Some(result),
            error: None,
        }
    }

    pub fn err(
        id: impl Into<String>,
        code: i32,
        kind: impl Into<String>,
        message: impl Into<String>,
        details: Option<Value>,
    ) -> Self {
        Self {
            protocol: FABUSHI_HOST_PROTOCOL_V1.to_string(),
            id: id.into(),
            ok: false,
            result: None,
            error: Some(HostBridgeError {
                code,
                kind: kind.into(),
                message: message.into(),
                details,
            }),
        }
    }
}

/// Snapshot returned by `host.getCapabilities`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostCapabilitiesSnapshot {
    pub protocol: String,
    pub host_api_version: String,
    pub platform: AppPlatform,
    pub offline_mode: bool,
    pub granted_capabilities: Vec<String>,
    pub unsupported_capabilities: Vec<String>,
    pub allowed_hosts: Vec<String>,
    pub ai_tools_enabled: bool,
    pub takeover_active: bool,
}

/// Outbound UI/chat/workflow action recorded by the bridge for host-shell consumption.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostShellAction {
    pub app_id: String,
    pub method: String,
    pub payload: Value,
}

/// Value-bound single-use approval ledger for high-risk bridge RPCs.
#[derive(Default)]
struct RpcApprovalLedger {
    /// Keyed by `(scope, method, canonical_params_sha256)` -> remaining single-use approval IDs.
    grants: Mutex<BTreeMap<(String, String, String), Vec<String>>>,
}

impl RpcApprovalLedger {
    fn grant_once(&self, scope: &str, method: &str, sanitized_params: &Value) -> String {
        let digest = canonical_value_sha256(sanitized_params);
        let approval_id = format!("appr_{}", Uuid::new_v4().simple());
        let mut guard = self.grants.lock();
        guard
            .entry((scope.to_string(), method.to_string(), digest))
            .or_default()
            .push(approval_id.clone());
        approval_id
    }

    fn consume(&self, scope: &str, method: &str, sanitized_params: &Value) -> bool {
        let digest = canonical_value_sha256(sanitized_params);
        let mut guard = self.grants.lock();
        let key = (scope.to_string(), method.to_string(), digest);
        if let Some(ids) = guard.get_mut(&key) {
            if !ids.is_empty() {
                ids.remove(0);
                if ids.is_empty() {
                    guard.remove(&key);
                }
                return true;
            }
        }
        false
    }
}

/// Unified `fabushi.host.v1` security-enforcing bridge dispatcher for iOS `.fapp` apps.
pub struct FappBridgeDispatcher {
    installer: Arc<FabushiAppInstaller>,
    storage: Arc<AppStorageStore>,
    platform: AppPlatform,
    host_api_version: String,
    offline_mode: Arc<AtomicBool>,
    takeover_active: Arc<AtomicBool>,
    approvals: RpcApprovalLedger,
    wasm_runtime: WasmLogicRuntime,
    registered_tools: Mutex<BTreeMap<String, BTreeMap<String, Value>>>,
    app_states: Mutex<BTreeMap<String, Value>>,
    shell_actions: Mutex<Vec<HostShellAction>>,
}

impl FappBridgeDispatcher {
    pub fn new(
        installer: Arc<FabushiAppInstaller>,
        storage: Arc<AppStorageStore>,
        platform: AppPlatform,
        offline_mode: Arc<AtomicBool>,
    ) -> Self {
        Self {
            installer,
            storage,
            platform,
            host_api_version: FABUSHI_HOST_API_VERSION.to_string(),
            offline_mode,
            takeover_active: Arc::new(AtomicBool::new(false)),
            approvals: RpcApprovalLedger::default(),
            wasm_runtime: WasmLogicRuntime::default(),
            registered_tools: Mutex::new(BTreeMap::new()),
            app_states: Mutex::new(BTreeMap::new()),
            shell_actions: Mutex::new(Vec::new()),
        }
    }

    pub fn wasm_runtime(&self) -> &WasmLogicRuntime {
        &self.wasm_runtime
    }

    pub fn set_takeover_active(&self, active: bool) {
        self.takeover_active.store(active, Ordering::Release);
    }

    pub fn approve_once_rpc(&self, app_id: &str, method: &str, params: &Value) -> String {
        let sanitized = sanitize_untrusted_params(params);
        self.approvals
            .grant_once(&format!("fapp:{app_id}"), method, &sanitized)
    }

    pub fn drain_shell_actions(&self) -> Vec<HostShellAction> {
        std::mem::take(&mut *self.shell_actions.lock())
    }

    pub fn latest_app_state(&self, app_id: &str) -> Option<Value> {
        self.app_states.lock().get(app_id).cloned()
    }

    /// Dispatches a `fabushi.host.v1` JSON-RPC request with deny-by-default security enforcement.
    pub fn dispatch(&self, req: &HostBridgeRequest) -> HostBridgeResponse {
        if req.protocol != FABUSHI_HOST_PROTOCOL_V1 || req.id.trim().is_empty() {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INVALID_REQUEST,
                "INVALID_REQUEST",
                "protocol must be `fabushi.host.v1` with a non-empty request id",
                None,
            );
        }

        let Some(rec) = self.installer.get_installed(&req.app_id) else {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INVALID_REQUEST,
                "INVALID_REQUEST",
                format!("app `{}` is not installed", req.app_id),
                None,
            );
        };

        if rec.status != InstalledAppStatus::Active {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_APP_QUARANTINED,
                "APP_QUARANTINED",
                rec.quarantine_reason.unwrap_or_else(|| {
                    format!("app `{}` is not active ({:?})", rec.app_id, rec.status)
                }),
                Some(json!({
                    "status": rec.status,
                    "canRollback": rec.previous_slot.is_some()
                })),
            );
        }

        let host_caps = default_host_capabilities(self.platform);
        let effective_caps: BTreeSet<String> = rec
            .granted_capabilities
            .iter()
            .filter(|c| host_caps.contains(c.as_str()))
            .cloned()
            .collect();

        let sanitized_params = sanitize_untrusted_params(&req.params);

        match req.method.as_str() {
            "host.getCapabilities" => self.handle_get_capabilities(req, &rec, &effective_caps),
            "host.getContext" => self.handle_get_context(req, &rec, &effective_caps),
            "identity.read" => {
                if let Some(err) = require_cap(req, &effective_caps, "identity.read") {
                    return err;
                }
                HostBridgeResponse::ok(
                    &req.id,
                    json!({
                        "appId": rec.app_id,
                        "platform": self.platform,
                        "trustTier": rec.trust_tier,
                        "authenticated": true,
                    }),
                )
            }
            "theme.read" => {
                if let Some(err) = require_cap(req, &effective_caps, "theme.read") {
                    return err;
                }
                HostBridgeResponse::ok(
                    &req.id,
                    json!({
                        "colorScheme": "system",
                        "platform": self.platform,
                    }),
                )
            }
            "storage.local.get"
            | "storage.local.set"
            | "storage.local.remove"
            | "storage.local.keys" => {
                if let Some(err) = require_cap(req, &effective_caps, "storage.local") {
                    return err;
                }
                self.handle_storage(req, StorageNamespace::Local, &sanitized_params)
            }
            "storage.sync.get"
            | "storage.sync.set"
            | "storage.sync.remove"
            | "storage.sync.keys" => {
                if let Some(err) = require_cap(req, &effective_caps, "storage.sync") {
                    return err;
                }
                self.handle_storage(req, StorageNamespace::Sync, &sanitized_params)
            }
            "vault.get" | "vault.set" | "vault.delete" => {
                if let Some(err) = require_cap(req, &effective_caps, "vault.secrets") {
                    return err;
                }
                HostBridgeResponse::err(
                    &req.id,
                    RPC_ERR_CAPABILITY_UNSUPPORTED,
                    "CAPABILITY_UNSUPPORTED",
                    "OS keychain vault backend requires native iOS Keychain authorization (fail-closed)",
                    None,
                )
            }
            "net.fetch" => {
                if let Some(err) = require_cap(req, &effective_caps, "net.fetch") {
                    return err;
                }
                self.handle_net_fetch(req, &rec, &sanitized_params)
            }
            "ui.toast" => self.handle_ui_action(req, &effective_caps, "ui.toast", &sanitized_params),
            "ui.modal" => self.handle_ui_action(req, &effective_caps, "ui.modal", &sanitized_params),
            "ui.setChrome" => {
                self.handle_ui_action(req, &effective_caps, "ui.chrome", &sanitized_params)
            }
            "ui.haptics" => {
                self.handle_ui_action(req, &effective_caps, "ui.haptics", &sanitized_params)
            }
            "ui.close" => {
                self.record_shell_action(&req.app_id, "ui.close", sanitized_params);
                HostBridgeResponse::ok(&req.id, json!({ "closed": true }))
            }
            "ui.openExternal" => {
                if let Some(err) = require_cap(req, &effective_caps, "ui.openExternal") {
                    return err;
                }
                self.handle_open_external(req, &sanitized_params)
            }
            "chat.sendCard" => {
                if let Some(err) = require_cap(req, &effective_caps, "chat.sendCard") {
                    return err;
                }
                self.record_shell_action(&req.app_id, "chat.sendCard", sanitized_params);
                HostBridgeResponse::ok(&req.id, json!({ "dispatched": true }))
            }
            "chat.sendData" => {
                if let Some(err) = require_cap(req, &effective_caps, "chat.sendMessage") {
                    return err;
                }
                if let Some(err) =
                    self.require_high_risk_approval(req, "chat.sendMessage", &sanitized_params)
                {
                    return err;
                }
                self.record_shell_action(&req.app_id, "chat.sendData", sanitized_params);
                HostBridgeResponse::ok(&req.id, json!({ "sent": true }))
            }
            "ai.registerTools" => {
                if let Some(err) = require_cap(req, &effective_caps, "ai.tools") {
                    return err;
                }
                self.handle_ai_register_tools(req, &rec, &sanitized_params)
            }
            "ai.unregisterTools" => {
                if let Some(err) = require_cap(req, &effective_caps, "ai.tools") {
                    return err;
                }
                self.handle_ai_unregister_tools(req, &rec, &sanitized_params)
            }
            "ai.emitState" => {
                if let Some(err) = require_cap(req, &effective_caps, "ai.tools") {
                    return err;
                }
                let state = sanitized_params.get("state").cloned().unwrap_or(Value::Null);
                self.app_states.lock().insert(req.app_id.clone(), state);
                HostBridgeResponse::ok(&req.id, json!({ "accepted": true }))
            }
            "workflow.trigger" => {
                if let Some(err) = require_cap(req, &effective_caps, "workflow.trigger") {
                    return err;
                }
                self.handle_workflow_trigger(req, &rec, &sanitized_params)
            }
            "logic.exec" => self.handle_logic_exec(req, &rec, &sanitized_params),
            _ => HostBridgeResponse::err(
                &req.id,
                RPC_ERR_METHOD_NOT_FOUND,
                "METHOD_NOT_FOUND",
                format!("unknown bridge method `{}`", req.method),
                None,
            ),
        }
    }

    fn handle_get_capabilities(
        &self,
        req: &HostBridgeRequest,
        rec: &InstalledAppRecord,
        effective_caps: &BTreeSet<String>,
    ) -> HostBridgeResponse {
        let host_caps = default_host_capabilities(self.platform);
        let granted: Vec<String> = effective_caps.iter().cloned().collect();
        let unsupported: Vec<String> = rec
            .manifest
            .capabilities
            .optional
            .iter()
            .filter(|c| !host_caps.contains(c.as_str()))
            .cloned()
            .collect();
        let snapshot = HostCapabilitiesSnapshot {
            protocol: FABUSHI_HOST_PROTOCOL_V1.to_string(),
            host_api_version: self.host_api_version.clone(),
            platform: self.platform,
            offline_mode: self.offline_mode.load(Ordering::Acquire),
            granted_capabilities: granted,
            unsupported_capabilities: unsupported,
            allowed_hosts: rec.manifest.network.allow_hosts.clone(),
            ai_tools_enabled: effective_caps.contains("ai.tools"),
            takeover_active: self.takeover_active.load(Ordering::Acquire),
        };
        HostBridgeResponse::ok(
            &req.id,
            serde_json::to_value(snapshot).unwrap_or(Value::Null),
        )
    }

    fn handle_get_context(
        &self,
        req: &HostBridgeRequest,
        rec: &InstalledAppRecord,
        effective_caps: &BTreeSet<String>,
    ) -> HostBridgeResponse {
        HostBridgeResponse::ok(
            &req.id,
            json!({
                "appId": rec.app_id,
                "version": rec.version,
                "platform": self.platform,
                "offlineMode": self.offline_mode.load(Ordering::Acquire),
                "trustTier": rec.trust_tier,
                "identityAuthorized": effective_caps.contains("identity.read"),
                "themeAuthorized": effective_caps.contains("theme.read"),
            }),
        )
    }

    fn handle_storage(
        &self,
        req: &HostBridgeRequest,
        ns: StorageNamespace,
        params: &Value,
    ) -> HostBridgeResponse {
        let op = req.method.rsplit('.').next().unwrap_or("");
        let res = match op {
            "get" => {
                let keys: Vec<String> = match params.get("keys").and_then(|v| v.as_array()) {
                    Some(arr) => arr
                        .iter()
                        .filter_map(|x| x.as_str().map(String::from))
                        .collect(),
                    None => {
                        return HostBridgeResponse::err(
                            &req.id,
                            RPC_ERR_INVALID_PARAMS,
                            "INVALID_PARAMS",
                            "`keys` must be an array of strings",
                            None,
                        );
                    }
                };
                self.storage
                    .get_items(&req.app_id, ns, &keys)
                    .map(|items| json!({ "items": items }))
            }
            "set" => {
                let Some(obj) = params.get("items").and_then(|v| v.as_object()) else {
                    return HostBridgeResponse::err(
                        &req.id,
                        RPC_ERR_INVALID_PARAMS,
                        "INVALID_PARAMS",
                        "`items` must be a JSON object of string values",
                        None,
                    );
                };
                let mut map = BTreeMap::new();
                for (k, v) in obj {
                    let Some(s) = v.as_str() else {
                        return HostBridgeResponse::err(
                            &req.id,
                            RPC_ERR_INVALID_PARAMS,
                            "INVALID_PARAMS",
                            format!("value for key `{k}` must be a string"),
                            None,
                        );
                    };
                    map.insert(k.clone(), s.to_string());
                }
                self.storage
                    .set_items(&req.app_id, ns, &map)
                    .map(|rev| json!({ "ok": true, "revision": rev }))
            }
            "remove" => {
                let keys: Vec<String> = match params.get("keys").and_then(|v| v.as_array()) {
                    Some(arr) => arr
                        .iter()
                        .filter_map(|x| x.as_str().map(String::from))
                        .collect(),
                    None => {
                        return HostBridgeResponse::err(
                            &req.id,
                            RPC_ERR_INVALID_PARAMS,
                            "INVALID_PARAMS",
                            "`keys` must be an array of strings",
                            None,
                        );
                    }
                };
                self.storage
                    .remove_items(&req.app_id, ns, &keys)
                    .map(|rev| json!({ "ok": true, "revision": rev }))
            }
            "keys" => self
                .storage
                .list_keys(&req.app_id, ns)
                .map(|keys| json!({ "keys": keys })),
            _ => unreachable!(),
        };
        match res {
            Ok(v) => HostBridgeResponse::ok(&req.id, v),
            Err(SyncStoreError::QuotaExceeded { reason, .. }) => HostBridgeResponse::err(
                &req.id,
                RPC_ERR_QUOTA_EXCEEDED,
                "QUOTA_EXCEEDED",
                reason,
                None,
            ),
            Err(SyncStoreError::InvalidKey { reason, .. }) => HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INVALID_PARAMS,
                "INVALID_PARAMS",
                reason,
                None,
            ),
            Err(e) => HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INTERNAL_ERROR,
                "INTERNAL_ERROR",
                e.to_string(),
                None,
            ),
        }
    }

    fn handle_net_fetch(
        &self,
        req: &HostBridgeRequest,
        rec: &InstalledAppRecord,
        params: &Value,
    ) -> HostBridgeResponse {
        let Some(raw_url) = params.get("url").and_then(|v| v.as_str()) else {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INVALID_PARAMS,
                "INVALID_PARAMS",
                "`url` string is required",
                None,
            );
        };
        let parsed = match Url::parse(raw_url.trim()) {
            Ok(u) if is_public_http_url(u.as_str()) => u,
            _ => {
                return HostBridgeResponse::err(
                    &req.id,
                    RPC_ERR_NETWORK_BLOCKED,
                    "NETWORK_BLOCKED",
                    "URL blocked by SSRF/public-network policy",
                    None,
                );
            }
        };
        let host = parsed.host_str().unwrap_or("");
        if !is_host_allowed_by_policy(host, &rec.manifest.network) {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_NETWORK_BLOCKED,
                "NETWORK_BLOCKED",
                format!(
                    "host `{host}` is not declared in manifest.network.allowHosts for `{}`",
                    rec.app_id
                ),
                None,
            );
        }
        if self.offline_mode.load(Ordering::Acquire) {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_OFFLINE_UNAVAILABLE,
                "OFFLINE_UNAVAILABLE",
                "host is currently offline; net.fetch unavailable",
                None,
            );
        }
        let method_str = params
            .get("method")
            .and_then(|v| v.as_str())
            .unwrap_or("GET")
            .to_ascii_uppercase();
        let Ok(method) = Method::from_bytes(method_str.as_bytes()) else {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INVALID_PARAMS,
                "INVALID_PARAMS",
                format!("unsupported HTTP method `{method_str}`"),
                None,
            );
        };
        let hdrs = params
            .get("headers")
            .and_then(|v| v.as_object())
            .map(filter_outbound_fetch_headers)
            .unwrap_or_default();
        let body = params
            .get("body")
            .and_then(|v| v.as_str())
            .map(|s| s.as_bytes().to_vec());

        let url_str = parsed.to_string();
        match run_bounded_net_fetch(method, url_str, hdrs, body) {
            Ok((status, final_url, bytes)) => HostBridgeResponse::ok(
                &req.id,
                json!({
                    "status": status,
                    "finalUrl": final_url,
                    "body": String::from_utf8_lossy(&bytes),
                }),
            ),
            Err(err_msg) => HostBridgeResponse::err(
                &req.id,
                RPC_ERR_NETWORK_BLOCKED,
                "NETWORK_BLOCKED",
                err_msg,
                None,
            ),
        }
    }

    fn handle_ui_action(
        &self,
        req: &HostBridgeRequest,
        effective_caps: &BTreeSet<String>,
        cap: &str,
        params: &Value,
    ) -> HostBridgeResponse {
        if let Some(err) = require_cap(req, effective_caps, cap) {
            return err;
        }
        self.record_shell_action(&req.app_id, &req.method, params.clone());
        HostBridgeResponse::ok(&req.id, json!({ "ok": true }))
    }

    fn handle_open_external(
        &self,
        req: &HostBridgeRequest,
        params: &Value,
    ) -> HostBridgeResponse {
        let Some(url) = params.get("url").and_then(|v| v.as_str()) else {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INVALID_PARAMS,
                "INVALID_PARAMS",
                "`url` string is required",
                None,
            );
        };
        if !is_public_http_url(url) {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_NETWORK_BLOCKED,
                "NETWORK_BLOCKED",
                "external URL rejected by public network policy",
                None,
            );
        }
        if let Some(err) = self.require_high_risk_approval(req, "ui.openExternal", params) {
            return err;
        }
        self.record_shell_action(&req.app_id, "ui.openExternal", params.clone());
        HostBridgeResponse::ok(&req.id, json!({ "opened": true }))
    }

    fn handle_ai_register_tools(
        &self,
        req: &HostBridgeRequest,
        rec: &InstalledAppRecord,
        params: &Value,
    ) -> HostBridgeResponse {
        let Some(tools) = params.get("tools").and_then(|v| v.as_array()) else {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INVALID_PARAMS,
                "INVALID_PARAMS",
                "`tools` array is required",
                None,
            );
        };
        let mut reg_map = self.registered_tools.lock();
        let app_tools = reg_map.entry(rec.app_id.clone()).or_default();
        let mut registered = Vec::new();
        for item in tools {
            let Some(raw_name) = item.get("name").and_then(|v| v.as_str()) else {
                continue;
            };
            let trimmed = raw_name.trim();
            if trimmed.is_empty() {
                continue;
            }
            let namespaced = format!("app.{}.{}", rec.slug, trimmed);
            app_tools.insert(namespaced.clone(), item.clone());
            registered.push(namespaced);
        }
        HostBridgeResponse::ok(&req.id, json!({ "registered": registered }))
    }

    fn handle_ai_unregister_tools(
        &self,
        req: &HostBridgeRequest,
        rec: &InstalledAppRecord,
        params: &Value,
    ) -> HostBridgeResponse {
        let names = params
            .get("names")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let mut reg_map = self.registered_tools.lock();
        let mut removed = Vec::new();
        if let Some(app_tools) = reg_map.get_mut(&rec.app_id) {
            for n in names {
                if let Some(raw) = n.as_str() {
                    let namespaced = if raw.starts_with(&format!("app.{}.", rec.slug)) {
                        raw.to_string()
                    } else {
                        format!("app.{}.{}", rec.slug, raw)
                    };
                    if app_tools.remove(&namespaced).is_some() {
                        removed.push(namespaced);
                    }
                }
            }
        }
        HostBridgeResponse::ok(&req.id, json!({ "removed": removed }))
    }

    fn handle_workflow_trigger(
        &self,
        req: &HostBridgeRequest,
        rec: &InstalledAppRecord,
        params: &Value,
    ) -> HostBridgeResponse {
        let Some(workflow_id) = params.get("workflowId").and_then(|v| v.as_str()) else {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INVALID_PARAMS,
                "INVALID_PARAMS",
                "`workflowId` string is required",
                None,
            );
        };
        if !rec
            .manifest
            .contributions
            .workflows
            .iter()
            .any(|w| w.id == workflow_id)
        {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_PERMISSION_DENIED,
                "PERMISSION_DENIED",
                format!("workflow `{workflow_id}` is not declared in manifest"),
                None,
            );
        }
        if rec.trust_tier != AppTrustTier::Official {
            if let Some(err) = self.require_high_risk_approval(req, "workflow.trigger", params) {
                return err;
            }
        }
        self.record_shell_action(&req.app_id, "workflow.trigger", params.clone());
        HostBridgeResponse::ok(
            &req.id,
            json!({ "workflowId": workflow_id, "queued": true }),
        )
    }

    fn handle_logic_exec(
        &self,
        req: &HostBridgeRequest,
        rec: &InstalledAppRecord,
        params: &Value,
    ) -> HostBridgeResponse {
        let Some(wasm_path) = rec.manifest.entry.logic_wasm.as_deref() else {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_CAPABILITY_UNSUPPORTED,
                "CAPABILITY_UNSUPPORTED",
                "app does not declare entry.logicWasm",
                None,
            );
        };
        let Some(export_name) = params
            .get("exportName")
            .or_else(|| params.get("export_name"))
            .and_then(Value::as_str)
        else {
            return HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INVALID_PARAMS,
                "INVALID_PARAMS",
                "`exportName` string is required",
                None,
            );
        };
        let args: Vec<WasmVal> = match params.get("args") {
            None | Some(Value::Null) => Vec::new(),
            Some(Value::Array(arr)) => {
                let mut parsed = Vec::with_capacity(arr.len());
                for item in arr {
                    if let Some(n) = item.as_i64() {
                        if let Ok(v32) = i32::try_from(n) {
                            parsed.push(WasmVal::I32(v32));
                        } else {
                            parsed.push(WasmVal::I64(n));
                        }
                    } else if let Ok(v) = serde_json::from_value::<WasmVal>(item.clone()) {
                        parsed.push(v);
                    } else {
                        return HostBridgeResponse::err(
                            &req.id,
                            RPC_ERR_INVALID_PARAMS,
                            "INVALID_PARAMS",
                            "invalid WASM argument value",
                            None,
                        );
                    }
                }
                parsed
            }
            _ => {
                return HostBridgeResponse::err(
                    &req.id,
                    RPC_ERR_INVALID_PARAMS,
                    "INVALID_PARAMS",
                    "`args` must be an array",
                    None,
                );
            }
        };
        let asset = match self
            .installer
            .resolve_verified_asset(&rec.app_id, wasm_path)
        {
            Ok(a) => a,
            Err(e) => {
                return HostBridgeResponse::err(
                    &req.id,
                    RPC_ERR_INTEGRITY_FAILED,
                    "INTEGRITY_FAILED",
                    e.to_string(),
                    None,
                );
            }
        };
        let module = match self.wasm_runtime.validate(&asset.bytes) {
            Ok(m) => m,
            Err(e) => {
                return HostBridgeResponse::err(
                    &req.id,
                    RPC_ERR_INTEGRITY_FAILED,
                    "INTEGRITY_FAILED",
                    e.to_string(),
                    None,
                );
            }
        };
        match self
            .wasm_runtime
            .execute_export(&module, export_name, &args)
        {
            Ok(res) => HostBridgeResponse::ok(
                &req.id,
                serde_json::to_value(res).unwrap_or(Value::Null),
            ),
            Err(e) => HostBridgeResponse::err(
                &req.id,
                RPC_ERR_INTERNAL_ERROR,
                "WASM_ERROR",
                e.to_string(),
                None,
            ),
        }
    }

    fn require_high_risk_approval(
        &self,
        req: &HostBridgeRequest,
        capability: &str,
        sanitized_params: &Value,
    ) -> Option<HostBridgeResponse> {
        if !HIGH_RISK_CAPABILITIES.contains(&capability) {
            return None;
        }
        if self
            .approvals
            .consume(&format!("fapp:{}", req.app_id), &req.method, sanitized_params)
        {
            None
        } else {
            Some(HostBridgeResponse::err(
                &req.id,
                RPC_ERR_APPROVAL_REQUIRED,
                "APPROVAL_REQUIRED",
                format!(
                    "explicit single-use user approval required for high-risk operation `{}`",
                    req.method
                ),
                Some(json!({ "capability": capability, "method": req.method })),
            ))
        }
    }

    fn record_shell_action(&self, app_id: &str, method: &str, payload: Value) {
        self.shell_actions.lock().push(HostShellAction {
            app_id: app_id.to_string(),
            method: method.to_string(),
            payload,
        });
    }
}

fn require_cap(
    req: &HostBridgeRequest,
    effective_caps: &BTreeSet<String>,
    cap: &str,
) -> Option<HostBridgeResponse> {
    if effective_caps.contains(cap) {
        None
    } else {
        Some(HostBridgeResponse::err(
            &req.id,
            RPC_ERR_PERMISSION_DENIED,
            "PERMISSION_DENIED",
            format!("app `{}` lacks required capability `{cap}`", req.app_id),
            Some(json!({ "requiredCapability": cap })),
        ))
    }
}

fn sanitize_untrusted_params(value: &Value) -> Value {
    match value {
        Value::Object(map) => {
            let mut clean = serde_json::Map::new();
            for (k, v) in map {
                if UNTRUSTED_TRUST_CLAIM_KEYS.contains(&k.as_str()) {
                    continue;
                }
                clean.insert(k.clone(), sanitize_untrusted_params(v));
            }
            Value::Object(clean)
        }
        Value::Array(arr) => Value::Array(arr.iter().map(sanitize_untrusted_params).collect()),
        other => other.clone(),
    }
}

fn canonical_value_sha256(value: &Value) -> String {
    fn canonicalize(v: &Value) -> Value {
        match v {
            Value::Object(map) => {
                let mut sorted: BTreeMap<&str, Value> = BTreeMap::new();
                for (k, val) in map {
                    sorted.insert(k.as_str(), canonicalize(val));
                }
                let mut out = serde_json::Map::new();
                for (k, val) in sorted {
                    out.insert(k.to_string(), val);
                }
                Value::Object(out)
            }
            Value::Array(arr) => Value::Array(arr.iter().map(canonicalize).collect()),
            other => other.clone(),
        }
    }
    let bytes = serde_json::to_vec(&canonicalize(value)).unwrap_or_default();
    sha256_hex(&bytes)
}

fn filter_outbound_fetch_headers(map: &serde_json::Map<String, Value>) -> HeaderMap {
    let mut hdrs = HeaderMap::new();
    for (k, v) in map {
        let lower = k.trim().to_ascii_lowercase();
        if FORBIDDEN_OUTBOUND_FETCH_HEADERS.contains(&lower.as_str()) {
            continue;
        }
        if let (Ok(name), Some(val_str)) = (HeaderName::from_bytes(lower.as_bytes()), v.as_str()) {
            if let Ok(val) = HeaderValue::from_str(val_str) {
                hdrs.insert(name, val);
            }
        }
    }
    hdrs
}

fn run_bounded_net_fetch(
    method: Method,
    url: String,
    headers: HeaderMap,
    body: Option<Vec<u8>>,
) -> Result<(u16, String, Vec<u8>), String> {
    let fut = async move {
        let client = Client::builder()
            .timeout(Duration::from_secs(NET_FETCH_TIMEOUT_SECS))
            .redirect(reqwest::redirect::Policy::none())
            .no_proxy()
            .build()
            .map_err(|e| format!("failed to build HTTP client: {e}"))?;
        let mut req = client.request(method, &url).headers(headers);
        if let Some(bytes) = body {
            req = req.body(bytes);
        }
        let mut resp = req
            .send()
            .await
            .map_err(|e| format!("net.fetch request failed: {e}"))?;
        let status = resp.status().as_u16();
        let final_url = resp.url().to_string();
        let mut out = Vec::new();
        while let Some(chunk) = resp
            .chunk()
            .await
            .map_err(|e| format!("net.fetch stream failed: {e}"))?
        {
            if out.len().saturating_add(chunk.len()) > MAX_NET_FETCH_RESPONSE_BYTES {
                return Err(format!(
                    "net.fetch response exceeded {MAX_NET_FETCH_RESPONSE_BYTES} byte limit"
                ));
            }
            out.extend_from_slice(&chunk);
        }
        Ok((status, final_url, out))
    };

    if tokio::runtime::Handle::try_current().is_ok() {
        std::thread::spawn(move || {
            let rt = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .map_err(|e| e.to_string())?;
            rt.block_on(fut)
        })
        .join()
        .map_err(|_| "net.fetch worker thread panicked".to_string())?
    } else {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|e| e.to_string())?;
        rt.block_on(fut)
    }
}
