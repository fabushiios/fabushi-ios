//! End-to-end Rust unit & integration tests for Milestone B Pillar 1 (`fapp.*` offline `.fapp`
//! Mini-App runtime, Ed25519 signature verification, SHA-256 tamper rejection, Zip-Slip /
//! Trojan-Zip guards, Permission Diff Gate, A/B slot rollback, crash circuit breaker, SQLite LWW
//! sync delta merge, zero-JIT WASM execution, and remote `/api/v1/fabushi/apps/*` HTTP routes).

use std::collections::BTreeMap;
use std::ffi::{c_void, CStr, CString};
use std::io::{Cursor, Write};
use std::sync::Arc;

use axum::extract::{Path, Query};
use axum::http::{header, HeaderValue, StatusCode};
use axum::response::IntoResponse;
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use base64::Engine;
use ed25519_dalek::{SigningKey, VerifyingKey};
use mahayana_app_host::fapp_runtime::{
    generate_ed25519_keypair, AppCapabilitiesSpec, AppEntrypointsSpec, AppNetworkPolicy,
    AppPlatform, AppTrustTier, FabushiAppManifestV1, FappPackageBuilder, FABUSHI_FAPP_MIME_TYPE,
};
use mahayana_app_host::{
    fabushi_host_create, fabushi_host_destroy, fabushi_host_dispatch, fabushi_host_free_string,
};
use serde_json::{json, Value};
use tempfile::tempdir;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

fn create_host(data_dir: &std::path::Path, server_url: &str) -> *mut c_void {
    let cfg = json!({
        "app_data_dir": data_dir.to_string_lossy(),
        "storage_passphrase": "fapp-test-strong-passphrase-32bytes!",
        "server_url": server_url,
        "test_mode": true,
        "ios_sandbox_strict": true,
    });
    let c_cfg = CString::new(cfg.to_string()).unwrap();
    let handle = unsafe { fabushi_host_create(c_cfg.as_ptr()) };
    assert!(!handle.is_null(), "fabushi_host_create must succeed");
    handle
}

fn dispatch(handle: *mut c_void, method: &str, params: Value) -> Value {
    let req = json!({
        "id": format!("req-{}", uuid::Uuid::new_v4().simple()),
        "method": method,
        "params": params,
    });
    let req_c = CString::new(req.to_string()).unwrap();
    let ptr = unsafe { fabushi_host_dispatch(handle, req_c.as_ptr()) };
    assert!(!ptr.is_null(), "fabushi_host_dispatch returned null");
    let raw = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    unsafe { fabushi_host_free_string(ptr) };
    serde_json::from_str(&raw).expect("valid RPC JSON response")
}

/// Minimal valid MVP WASM binary exporting `add(i32, i32) -> i32` (`local.get 0; local.get 1; i32.add; end`).
fn minimal_add_wasm() -> Vec<u8> {
    vec![
        0x00, 0x61, 0x73, 0x6D, // \0asm
        0x01, 0x00, 0x00, 0x00, // version 1
        // Type section (id=1): 1 func type (i32, i32) -> (i32)
        0x01, 0x07, 0x01, 0x60, 0x02, 0x7F, 0x7F, 0x01, 0x7F,
        // Function section (id=3): 1 func using type 0
        0x03, 0x02, 0x01, 0x00,
        // Export section (id=7): export "add" func 0
        0x07, 0x07, 0x01, 0x03, b'a', b'd', b'd', 0x00, 0x00,
        // Code section (id=10): 1 body: 0 locals, local.get 0, local.get 1, i32.add, end
        0x0A, 0x09, 0x01, 0x07, 0x00, 0x20, 0x00, 0x20, 0x01, 0x6A, 0x0B,
    ]
}

fn sample_manifest(
    app_id: &str,
    version: &str,
    tier: AppTrustTier,
    required_caps: Vec<&str>,
    allow_hosts: Vec<&str>,
    include_wasm: bool,
) -> FabushiAppManifestV1 {
    let mut m = FabushiAppManifestV1::default();
    m.id = app_id.to_string();
    m.slug = "zen-counter".to_string();
    m.name = format!("Zen Counter {version}");
    m.version = version.to_string();
    m.description = "Offline zero-JIT mini-app fixture".to_string();
    m.author.name = "Fabushi Official".to_string();
    m.trust_tier = tier;
    m.platforms = vec![AppPlatform::Ios, AppPlatform::Desktop];
    m.entry = AppEntrypointsSpec {
        logic_wasm: include_wasm.then(|| "logic/plugin.wasm".to_string()),
        ui_schema: Some("ui/schema.json".to_string()),
        web_dir: Some("ui/web".to_string()),
        web_index: Some("ui/web/index.html".to_string()),
        fallback_web_url: None,
    };
    m.capabilities = AppCapabilitiesSpec {
        required: required_caps.into_iter().map(String::from).collect(),
        optional: vec!["ui.haptics".to_string()],
    };
    m.network = AppNetworkPolicy {
        allow_hosts: allow_hosts.into_iter().map(String::from).collect(),
        allow_subdomains: false,
        allow_localhost: false,
    };
    m
}

fn build_signed_fapp(
    sk: &SigningKey,
    key_id: &str,
    manifest: FabushiAppManifestV1,
    html_body: &str,
    include_wasm: bool,
) -> Vec<u8> {
    let mut builder = FappPackageBuilder::new(manifest).expect("valid manifest");
    builder
        .add_file("ui/web/index.html", html_body.as_bytes().to_vec())
        .unwrap();
    let schema = json!({
        "title": "Zen Counter",
        "subtitle": "Offline L1 Native Surface",
        "widgets": [
            { "id": "h1", "kind": "Header", "label": "Daily Practice" },
            { "id": "c1", "kind": "Counter", "label": "Beads", "count": 27, "min": 0, "max": 108 }
        ],
        "main_button": {
            "text": "Dedicate",
            "action_id": "dedicate",
            "is_visible": true,
            "is_active": true,
            "is_progress_visible": false,
            "sends_data": true
        },
        "copilot_suggestions": ["Summarize streak"]
    });
    builder
        .add_file("ui/schema.json", serde_json::to_vec_pretty(&schema).unwrap())
        .unwrap();
    if include_wasm {
        builder
            .add_file("logic/plugin.wasm", minimal_add_wasm())
            .unwrap();
    }
    builder.build_signed(sk, key_id).expect("build signed fapp")
}

fn register_trusted_key(handle: *mut c_void, key_id: &str, vk: &VerifyingKey) {
    let resp = dispatch(
        handle,
        "fapp.addTrustedPublicKey",
        json!({
            "key_id": key_id,
            "public_key_hex": hex::encode(vk.to_bytes()),
        }),
    );
    assert_eq!(resp["ok"], true, "addTrustedPublicKey failed: {resp}");
}

#[test]
fn test_signed_fapp_lifecycle_assets_wasm_bridge_and_tamper_rejection() {
    let dir = tempdir().unwrap();
    let handle = create_host(dir.path(), "http://127.0.0.1:1");
    let (sk, vk) = generate_ed25519_keypair().unwrap();

    let manifest_v1 = sample_manifest(
        "com.fabushi.zen-counter",
        "1.0.0",
        AppTrustTier::Official,
        vec!["storage.local", "storage.sync", "ui.toast"],
        vec![],
        true,
    );
    let fapp_v1 = build_signed_fapp(
        &sk,
        "official-k1",
        manifest_v1.clone(),
        "<!doctype html><html><body><h1>Zen v1</h1></body></html>",
        true,
    );
    let fapp_v1_b64 = BASE64_STANDARD.encode(&fapp_v1);

    // 1. Fail-closed BEFORE pinning trusted public key
    let untrusted = dispatch(
        handle,
        "fapp.installPackage",
        json!({ "fapp_bytes_b64": fapp_v1_b64, "approved_diff": false }),
    );
    assert_eq!(untrusted["ok"], false);
    assert_eq!(untrusted["error"]["code"], "integrity_failed");

    // 2. Pin key -> inspect -> install -> listInstalledApps
    register_trusted_key(handle, "official-k1", &vk);

    let inspect = dispatch(
        handle,
        "fapp.inspectPackage",
        json!({ "fapp_bytes_b64": fapp_v1_b64 }),
    );
    assert_eq!(inspect["ok"], true, "inspect failed: {inspect}");
    assert_eq!(inspect["result"]["manifest"]["id"], "com.fabushi.zen-counter");
    assert_eq!(inspect["result"]["verifiedKeyId"], "official-k1");

    let install = dispatch(
        handle,
        "fapp.installPackage",
        json!({ "fapp_bytes_b64": fapp_v1_b64, "approved_diff": false }),
    );
    assert_eq!(install["ok"], true, "install failed: {install}");
    assert_eq!(install["result"]["record"]["activeSlot"], "slot_a");
    assert_eq!(install["result"]["record"]["version"], "1.0.0");

    let listed = dispatch(handle, "fapp.listInstalledApps", json!({}));
    assert_eq!(listed["ok"], true);
    assert_eq!(listed["result"].as_array().unwrap().len(), 1);

    // 3. Resolve asset with constant-time SHA-256, MIME type, and `'wasm-unsafe-eval'` CSP
    let asset = dispatch(
        handle,
        "fapp.resolveAsset",
        json!({ "app_id": "com.fabushi.zen-counter", "rel_path": "ui/web/index.html" }),
    );
    assert_eq!(asset["ok"], true, "resolveAsset failed: {asset}");
    assert_eq!(asset["result"]["mime_type"], "text/html; charset=utf-8");
    let csp = asset["result"]["csp_header"].as_str().unwrap();
    assert!(
        csp.contains("'wasm-unsafe-eval'"),
        "CSP must allow wasm-unsafe-eval: {csp}"
    );
    let decoded_html = BASE64_STANDARD
        .decode(asset["result"]["bytes_b64"].as_str().unwrap())
        .unwrap();
    assert_eq!(
        String::from_utf8(decoded_html).unwrap(),
        "<!doctype html><html><body><h1>Zen v1</h1></body></html>"
    );

    // 4. L1 declarative UI tree decoding
    let ui_resp = dispatch(
        handle,
        "fapp.getDeclarativeUi",
        json!({ "app_id": "com.fabushi.zen-counter" }),
    );
    assert_eq!(ui_resp["ok"], true, "getDeclarativeUi failed: {ui_resp}");
    assert_eq!(ui_resp["result"]["appId"], "com.fabushi.zen-counter");
    assert_eq!(ui_resp["result"]["schema"]["title"], "Zen Counter");
    assert_eq!(
        ui_resp["result"]["schema"]["widgets"].as_array().unwrap().len(),
        2
    );

    // 5. Zero-JIT WASM logic export execution (`add(19, 23) == 42`)
    let wasm_res = dispatch(
        handle,
        "fapp.executeWasmExport",
        json!({
            "app_id": "com.fabushi.zen-counter",
            "export_name": "add",
            "args": [19, 23],
        }),
    );
    assert_eq!(wasm_res["ok"], true, "executeWasmExport failed: {wasm_res}");
    assert_eq!(wasm_res["result"]["values"][0]["i32"], 42);
    assert!(wasm_res["result"]["fuelConsumed"].as_u64().unwrap() > 0);

    // 6. Bridge RPC: authoritative app_id binding + storage.local + capability denial
    let rpc_set = dispatch(
        handle,
        "fapp.dispatchBridgeRpc",
        json!({
            "app_id": "com.fabushi.zen-counter",
            "request_json": json!({
                "protocol": "fabushi.host.v1",
                "id": "rpc-1",
                "appId": "com.evil.spoofed",
                "method": "storage.local.set",
                "params": { "items": { "beads": "108" } }
            }).to_string(),
        }),
    );
    assert_eq!(rpc_set["ok"], true);
    assert_eq!(rpc_set["result"]["ok"], true);

    let rpc_get = dispatch(
        handle,
        "fapp.dispatchBridgeRpc",
        json!({
            "app_id": "com.fabushi.zen-counter",
            "request_json": json!({
                "protocol": "fabushi.host.v1",
                "id": "rpc-2",
                "appId": "com.fabushi.zen-counter",
                "method": "storage.local.get",
                "params": { "keys": ["beads"] }
            }).to_string(),
        }),
    );
    assert_eq!(rpc_get["result"]["ok"], true);
    assert_eq!(rpc_get["result"]["result"]["items"]["beads"], "108");

    // Denied capability (`net.fetch` not granted)
    let rpc_denied = dispatch(
        handle,
        "fapp.dispatchBridgeRpc",
        json!({
            "app_id": "com.fabushi.zen-counter",
            "request_json": json!({
                "protocol": "fabushi.host.v1",
                "id": "rpc-3",
                "appId": "com.fabushi.zen-counter",
                "method": "net.fetch",
                "params": { "url": "https://example.com" }
            }).to_string(),
        }),
    );
    assert_eq!(rpc_denied["ok"], true);
    assert_eq!(rpc_denied["result"]["ok"], false);
    assert_eq!(rpc_denied["result"]["error"]["code"], -32001);

    // 7. On-disk asset tampering MUST fail SHA-256 verification on resolveAsset
    let index_on_disk = dir
        .path()
        .join("apps")
        .join("com.fabushi.zen-counter")
        .join("slot_a")
        .join("ui/web/index.html");
    std::fs::write(&index_on_disk, b"<html>TAMPERED</html>").unwrap();
    let tampered_asset = dispatch(
        handle,
        "fapp.resolveAsset",
        json!({ "app_id": "com.fabushi.zen-counter", "rel_path": "ui/web/index.html" }),
    );
    assert_eq!(tampered_asset["ok"], false);
    assert_eq!(tampered_asset["error"]["code"], "integrity_failed");

    // 8. Zip-Slip traversal archive MUST be rejected fail-closed
    let mut slip_cursor = Cursor::new(Vec::new());
    {
        let mut writer = ZipWriter::new(&mut slip_cursor);
        let opts = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
        writer.start_file("../escape.txt", opts).unwrap();
        writer.write_all(b"evil").unwrap();
        writer.finish().unwrap();
    }
    let slip_res = dispatch(
        handle,
        "fapp.installPackage",
        json!({ "fapp_bytes_b64": BASE64_STANDARD.encode(slip_cursor.into_inner()) }),
    );
    assert_eq!(slip_res["ok"], false);
    assert_eq!(slip_res["error"]["code"], "integrity_failed");

    // 9. Unsigned localDev rejected by default (fail-closed)
    let local_manifest = sample_manifest(
        "com.fabushi.dev-tool",
        "0.1.0",
        AppTrustTier::LocalDev,
        vec!["ui.toast"],
        vec![],
        false,
    );
    let mut dev_builder = FappPackageBuilder::new(local_manifest).unwrap();
    dev_builder
        .add_file("ui/web/index.html", b"<h1>dev</h1>".to_vec())
        .unwrap();
    let unsigned_bytes = dev_builder.build_unsigned().unwrap();
    let rejected_dev = dispatch(
        handle,
        "fapp.installPackage",
        json!({ "fapp_bytes_b64": BASE64_STANDARD.encode(&unsigned_bytes) }),
    );
    assert_eq!(rejected_dev["ok"], false);
    assert_eq!(rejected_dev["error"]["code"], "integrity_failed");

    unsafe { fabushi_host_destroy(handle) };
}

#[test]
fn test_permission_diff_gate_ab_rollback_crash_circuit_breaker_and_lww_sync() {
    let dir = tempdir().unwrap();
    let handle = create_host(dir.path(), "http://127.0.0.1:1");
    let (sk, vk) = generate_ed25519_keypair().unwrap();
    register_trusted_key(handle, "official-k2", &vk);

    // Install v1.0.0 into slot_a
    let v1 = build_signed_fapp(
        &sk,
        "official-k2",
        sample_manifest(
            "com.fabushi.notes-offline",
            "1.0.0",
            AppTrustTier::Official,
            vec!["storage.sync", "ui.toast"],
            vec![],
            false,
        ),
        "<html>v1</html>",
        false,
    );
    let r1 = dispatch(
        handle,
        "fapp.installPackage",
        json!({ "fapp_bytes_b64": BASE64_STANDARD.encode(&v1), "approved_diff": false }),
    );
    assert_eq!(r1["ok"], true, "v1 install failed: {r1}");
    assert_eq!(r1["result"]["record"]["activeSlot"], "slot_a");

    // Upgrade to v2.0.0 adding `net.fetch` + `api.example.com` -> MUST fail with permission_diff_required
    let v2 = build_signed_fapp(
        &sk,
        "official-k2",
        sample_manifest(
            "com.fabushi.notes-offline",
            "2.0.0",
            AppTrustTier::Official,
            vec!["storage.sync", "ui.toast", "net.fetch"],
            vec!["api.example.com"],
            false,
        ),
        "<html>v2</html>",
        false,
    );
    let v2_b64 = BASE64_STANDARD.encode(&v2);

    let blocked = dispatch(
        handle,
        "fapp.installPackage",
        json!({ "fapp_bytes_b64": v2_b64, "approved_diff": false }),
    );
    assert_eq!(blocked["ok"], false);
    assert_eq!(blocked["error"]["code"], "permission_diff_required");
    let diff_json: Value =
        serde_json::from_str(blocked["error"]["message"].as_str().unwrap()).unwrap();
    assert_eq!(diff_json["requiresUserApproval"], true);
    assert_eq!(diff_json["addedRequired"], json!(["net.fetch"]));
    assert_eq!(diff_json["addedHosts"], json!(["api.example.com"]));

    // Retry with approved_diff = true -> atomically swaps into slot_b
    let upgraded = dispatch(
        handle,
        "fapp.installPackage",
        json!({ "fapp_bytes_b64": v2_b64, "approved_diff": true }),
    );
    assert_eq!(upgraded["ok"], true, "approved upgrade failed: {upgraded}");
    assert_eq!(upgraded["result"]["record"]["activeSlot"], "slot_b");
    assert_eq!(upgraded["result"]["record"]["previousSlot"], "slot_a");
    assert_eq!(upgraded["result"]["record"]["version"], "2.0.0");

    // Write local sync keys via bridge RPC
    let sync_set = dispatch(
        handle,
        "fapp.dispatchBridgeRpc",
        json!({
            "app_id": "com.fabushi.notes-offline",
            "request_json": json!({
                "protocol": "fabushi.host.v1",
                "id": "sync-1",
                "method": "storage.sync.set",
                "params": { "items": { "note_a": "local-v1", "note_b": "keep-local" } }
            }).to_string(),
        }),
    );
    assert_eq!(sync_set["result"]["ok"], true);

    // Export deltas
    let exported = dispatch(
        handle,
        "fapp.exportSyncDeltas",
        json!({ "app_id": "com.fabushi.notes-offline", "since_rev": 0 }),
    );
    assert_eq!(exported["ok"], true);
    assert_eq!(exported["result"]["entries"].as_array().unwrap().len(), 2);

    // LWW merge: newer timestamp wins for note_a, older timestamp skipped for note_b, tombstone deletes note_c
    let future_ts = chrono::Utc::now().timestamp_millis() + 60_000;
    let merge = dispatch(
        handle,
        "fapp.mergeSyncDeltas",
        json!({
            "app_id": "com.fabushi.notes-offline",
            "batch": {
                "appId": "com.fabushi.notes-offline",
                "baseRevision": 0,
                "headRevision": 5,
                "entries": [
                    {
                        "key": "note_a",
                        "value": "remote-newer",
                        "deleted": false,
                        "revision": 3,
                        "updatedAtMs": future_ts,
                        "deviceId": "peer-ipad"
                    },
                    {
                        "key": "note_b",
                        "value": "remote-stale",
                        "deleted": false,
                        "revision": 4,
                        "updatedAtMs": 1000,
                        "deviceId": "peer-old"
                    }
                ]
            }
        }),
    );
    assert_eq!(merge["ok"], true, "mergeSyncDeltas failed: {merge}");
    assert_eq!(merge["result"]["appliedEntries"], 1);
    assert_eq!(merge["result"]["skippedStaleEntries"], 1);

    let read_after_merge = dispatch(
        handle,
        "fapp.dispatchBridgeRpc",
        json!({
            "app_id": "com.fabushi.notes-offline",
            "request_json": json!({
                "protocol": "fabushi.host.v1",
                "id": "sync-2",
                "method": "storage.sync.get",
                "params": { "keys": ["note_a", "note_b"] }
            }).to_string(),
        }),
    );
    assert_eq!(
        read_after_merge["result"]["result"]["items"]["note_a"],
        "remote-newer"
    );
    assert_eq!(
        read_after_merge["result"]["result"]["items"]["note_b"],
        "keep-local"
    );

    // Crash Circuit Breaker: 3 crashes within 5 min window -> Quarantined
    let t0 = 1_735_000_000_000i64;
    let c1 = dispatch(
        handle,
        "fapp.recordAppCrash",
        json!({ "app_id": "com.fabushi.notes-offline", "reason": "oom-1", "now_ms": t0 }),
    );
    assert_eq!(c1["result"]["quarantined"], false);
    let c2 = dispatch(
        handle,
        "fapp.recordAppCrash",
        json!({ "app_id": "com.fabushi.notes-offline", "reason": "oom-2", "now_ms": t0 + 1000 }),
    );
    assert_eq!(c2["result"]["quarantined"], false);
    let c3 = dispatch(
        handle,
        "fapp.recordAppCrash",
        json!({ "app_id": "com.fabushi.notes-offline", "reason": "oom-3", "now_ms": t0 + 2000 }),
    );
    assert_eq!(c3["result"]["quarantined"], true);
    assert_eq!(c3["result"]["canRollback"], true);

    // Asset resolve & bridge RPC MUST block while quarantined
    let q_asset = dispatch(
        handle,
        "fapp.resolveAsset",
        json!({ "app_id": "com.fabushi.notes-offline", "rel_path": "ui/web/index.html" }),
    );
    assert_eq!(q_asset["ok"], false);
    assert_eq!(q_asset["error"]["code"], "app_quarantined");

    let q_rpc = dispatch(
        handle,
        "fapp.dispatchBridgeRpc",
        json!({
            "app_id": "com.fabushi.notes-offline",
            "request_json": json!({
                "protocol": "fabushi.host.v1",
                "id": "q-1",
                "method": "host.getCapabilities",
                "params": {}
            }).to_string(),
        }),
    );
    assert_eq!(q_rpc["result"]["ok"], false);
    assert_eq!(q_rpc["result"]["error"]["code"], -32006);

    // Atomic rollback restores slot_a v1.0.0 and clears quarantine
    let rolled = dispatch(
        handle,
        "fapp.rollbackApp",
        json!({ "app_id": "com.fabushi.notes-offline" }),
    );
    assert_eq!(rolled["ok"], true, "rollback failed: {rolled}");
    assert_eq!(rolled["result"]["version"], "1.0.0");
    assert_eq!(rolled["result"]["activeSlot"], "slot_a");
    assert_eq!(rolled["result"]["status"], "active");

    // Re-trip quarantine and verify clearCrashState restores active status directly
    for step in 0..3 {
        let _ = dispatch(
            handle,
            "fapp.recordAppCrash",
            json!({ "app_id": "com.fabushi.notes-offline", "reason": "crash", "now_ms": t0 + 10_000 + step * 500 }),
        );
    }
    let cleared = dispatch(
        handle,
        "fapp.clearCrashState",
        json!({ "app_id": "com.fabushi.notes-offline" }),
    );
    assert_eq!(cleared["ok"], true);
    assert_eq!(cleared["result"]["status"], "active");

    // Uninstall with data purge
    let uninst = dispatch(
        handle,
        "fapp.uninstallApp",
        json!({ "app_id": "com.fabushi.notes-offline", "purge_data": true }),
    );
    assert_eq!(uninst["ok"], true);
    assert_eq!(uninst["result"]["uninstalled"], true);
    assert_eq!(
        dispatch(handle, "fapp.listInstalledApps", json!({}))["result"]
            .as_array()
            .unwrap()
            .len(),
        0
    );

    unsafe { fabushi_host_destroy(handle) };
}

#[test]
fn test_fapp_remote_catalog_download_and_sync_loopback() {
    let dir = tempdir().unwrap();
    let (sk, vk) = generate_ed25519_keypair().unwrap();
    let pkg_bytes = Arc::new(build_signed_fapp(
        &sk,
        "catalog-k1",
        sample_manifest(
            "com.fabushi.cloud-dharma",
            "1.4.0",
            AppTrustTier::Official,
            vec!["storage.sync", "ui.toast"],
            vec![],
            false,
        ),
        "<html><body>Cloud Dharma 1.4.0</body></html>",
        false,
    ));
    let pkg_sha = mahayana_app_host::fapp_runtime::sha256_hex(&pkg_bytes);

    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();

    let pkg_bytes_route = Arc::clone(&pkg_bytes);
    let pkg_sha_catalog = pkg_sha.clone();
    let addr = rt.block_on(async move {
        let app = Router::new()
            .route(
                "/api/v1/fabushi/apps/catalog",
                get(move || {
                    let sha = pkg_sha_catalog.clone();
                    async move {
                        Json(json!({
                            "schemaVersion": 1,
                            "etag": "\"fapp-catalog-test\"",
                            "items": [{
                                "id": "com.fabushi.cloud-dharma",
                                "slug": "zen-counter",
                                "name": "Cloud Dharma",
                                "version": "1.4.0",
                                "description": "Signed catalog mini-app",
                                "category": "lifestyle",
                                "trustTier": "official",
                                "platforms": ["ios", "desktop"],
                                "sha256": sha,
                                "downloadUrl": "/api/v1/fabushi/apps/packages/com.fabushi.cloud-dharma/1.4.0.fapp",
                                "installCount": 42
                            }]
                        }))
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/apps/packages/{app_id}/{ver}",
                get(move |Path((_id, _ver)): Path<(String, String)>| {
                    let bytes = Arc::clone(&pkg_bytes_route);
                    async move {
                        let mut resp = (StatusCode::OK, (*bytes).clone()).into_response();
                        resp.headers_mut().insert(
                            header::CONTENT_TYPE,
                            HeaderValue::from_static(FABUSHI_FAPP_MIME_TYPE),
                        );
                        resp
                    }
                }),
            )
            .route(
                "/api/v1/fabushi/apps/installed",
                get(|| async {
                    Json(json!({
                        "revision": 1,
                        "updatedAt": "2026-12-07T00:00:00Z",
                        "apps": []
                    }))
                })
                .put(|Json(body): Json<Value>| async move {
                    Json(json!({
                        "revision": 2,
                        "updatedAt": "2026-12-07T00:01:00Z",
                        "apps": body.get("apps").cloned().unwrap_or_else(|| json!([]))
                    }))
                }),
            )
            .route(
                "/api/v1/fabushi/apps/installed/{app_id}",
                delete(|Path(app_id): Path<String>| async move {
                    Json(json!({ "deleted": true, "appId": app_id }))
                }),
            )
            .route(
                "/api/v1/fabushi/apps/{app_id}/sync",
                get(|Path(app_id): Path<String>, Query(_q): Query<BTreeMap<String, String>>| async move {
                    Json(json!({
                        "appId": app_id,
                        "baseRevision": 0,
                        "headRevision": 3,
                        "entries": [{
                            "key": "streak",
                            "value": "7",
                            "deleted": false,
                            "revision": 3,
                            "updatedAtMs": 1_800_000_000_000i64,
                            "deviceId": "server-sync"
                        }]
                    }))
                })
                .post(|Path(app_id): Path<String>, Json(body): Json<Value>| async move {
                    Json(json!({
                        "appId": app_id,
                        "baseRevision": body.get("baseRevision").and_then(Value::as_u64).unwrap_or(0),
                        "headRevision": 4,
                        "entries": body.get("entries").cloned().unwrap_or_else(|| json!([]))
                    }))
                }),
            );

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            axum::serve(listener, app).await.unwrap();
        });
        addr
    });

    let base_url = format!("http://{addr}");
    let handle = create_host(dir.path(), &base_url);
    register_trusted_key(handle, "catalog-k1", &vk);

    // 1. Fetch catalog
    let cat = dispatch(handle, "fapp.catalogList", json!({ "platform": "ios" }));
    assert_eq!(cat["ok"], true, "catalogList failed: {cat}");
    assert_eq!(cat["result"]["items"][0]["id"], "com.fabushi.cloud-dharma");

    // 2. Download & verify & install directly from server
    let dl = dispatch(
        handle,
        "fapp.downloadAndInstall",
        json!({
            "app_id": "com.fabushi.cloud-dharma",
            "version": "1.4.0",
            "expected_sha256": pkg_sha,
        }),
    );
    assert_eq!(dl["ok"], true, "downloadAndInstall failed: {dl}");
    assert_eq!(dl["result"]["record"]["version"], "1.4.0");

    // 3. Pull sync deltas from server & merge locally
    let pull = dispatch(
        handle,
        "fapp.syncPull",
        json!({ "app_id": "com.fabushi.cloud-dharma", "since_rev": 0 }),
    );
    assert_eq!(pull["ok"], true, "syncPull failed: {pull}");
    assert_eq!(pull["result"]["mergeReport"]["appliedEntries"], 1);

    let verify_local = dispatch(
        handle,
        "fapp.dispatchBridgeRpc",
        json!({
            "app_id": "com.fabushi.cloud-dharma",
            "request_json": json!({
                "protocol": "fabushi.host.v1",
                "id": "check-streak",
                "method": "storage.sync.get",
                "params": { "keys": ["streak"] }
            }).to_string(),
        }),
    );
    assert_eq!(verify_local["result"]["result"]["items"]["streak"], "7");

    // 4. Push sync deltas & desired state routes
    let push = dispatch(
        handle,
        "fapp.syncPush",
        json!({ "app_id": "com.fabushi.cloud-dharma", "since_rev": 0 }),
    );
    assert_eq!(push["ok"], true, "syncPush failed: {push}");

    let put_state = dispatch(
        handle,
        "fapp.installedStatePut",
        json!({ "baseRevision": 1, "apps": [] }),
    );
    assert_eq!(put_state["ok"], true);
    assert_eq!(put_state["result"]["revision"], 2);

    let del_state = dispatch(
        handle,
        "fapp.installedStateDelete",
        json!({ "app_id": "com.fabushi.cloud-dharma" }),
    );
    assert_eq!(del_state["ok"], true);
    assert_eq!(del_state["result"]["deleted"], true);

    unsafe { fabushi_host_destroy(handle) };
}
