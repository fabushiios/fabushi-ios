//! Offline `.fapp` Mini-App Runtime (`IosFappCore`).
//!
//! Strictly App Store Guideline 3.3.2 compliant (zero JIT, pure Rust archive verification,
//! Ed25519 trust store, fail-closed `allow_local_dev = false`, A/B slot SQLite + filesystem
//! lifecycle under `<storage_dir>/apps/` and `<storage_dir>/app_storage.db`).

pub mod bridge;
pub mod installer;
pub mod manifest;
pub mod package;
pub mod sync_store;
pub mod wasm_exec;

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use chrono::Utc;
use parking_lot::RwLock;
use serde_json::{json, Value};
use thiserror::Error;

use crate::error::{HostError, HostResult};

pub use bridge::{
    FappBridgeDispatcher, HostBridgeError, HostBridgeRequest, HostBridgeResponse,
    HostCapabilitiesSnapshot, HostShellAction,
};
pub use installer::{
    build_strict_csp, infer_mime_type, ActiveSlotPointer, AppSlot, CrashDecision,
    FabushiAppInstaller, InstallOptions, InstallOutcome, InstalledAppRecord, InstalledAppStatus,
    InstallerError, PackageInspectionReport, VerifiedAsset, CIRCUIT_BREAKER_THRESHOLD,
    CIRCUIT_BREAKER_WINDOW_MS,
};
pub use manifest::{
    compute_permission_diff, default_host_capabilities, is_valid_app_id, is_valid_app_slug,
    validate_manifest, validate_safe_archive_rel_path, AppCapabilitiesSpec, AppEntrypointsSpec,
    AppNetworkPolicy, AppPlatform, AppTrustTier, FabushiAppManifestV1, FappSignatureEnvelope,
    PermissionDiffReport, SemVer, TrustTierChange, FABUSHI_APP_SCHEMA_V1,
    FABUSHI_APP_URI_SCHEME, FABUSHI_FAPP_MIME_TYPE, FABUSHI_HOST_API_VERSION,
    FABUSHI_HOST_PROTOCOL_V1,
};
pub use package::{
    generate_ed25519_keypair, inspect_and_verify_fapp, sha256_hex, sign_integrity_bytes,
    signing_key_from_hex, verify_bytes_sha256_ct, verifying_key_from_hex, FappPackageBuilder,
    FappVerificationPolicy, PackageError, PackageSecurityFinding, PackageSecurityReport,
    VerifiedFappPackage, MAX_FAPP_COMPRESSED_BYTES,
};
pub use sync_store::{
    AppStorageStore, AppSyncDeltaBatch, AppSyncEntry, InstalledAppDesiredState, StorageNamespace,
    SyncMergeReport, SyncStoreError,
};
pub use wasm_exec::{
    DeterministicWasmInterpreter, ValidatedWasmModule, WasmError, WasmExecutionResult,
    WasmLogicRuntime, WasmSandboxLimits, WasmVal,
};

/// Errors exposed cleanly by [`IosFappCore`] matching `MobileCoreError` semantics.
#[derive(Debug, Error)]
pub enum FappCoreError {
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
    #[error("permission diff approval required")]
    PermissionDiffRequired { diff: PermissionDiffReport },
    #[error("app not found: {0}")]
    AppNotFound(String),
    #[error("asset not found: {0}")]
    AssetNotFound(String),
    #[error("app quarantined: {0}")]
    AppQuarantined(String),
    #[error("integrity verification failed: {0}")]
    IntegrityFailed(String),
    #[error("storage error: {0}")]
    StorageError(String),
    #[error("runtime error: {0}")]
    RuntimeError(String),
}

impl From<InstallerError> for FappCoreError {
    fn from(err: InstallerError) -> Self {
        match err {
            InstallerError::PermissionDiffApprovalRequired { diff } => {
                Self::PermissionDiffRequired { diff }
            }
            InstallerError::AppNotFound { app_id } => Self::AppNotFound(app_id),
            InstallerError::AssetNotFound { app_id, rel_path } => {
                Self::AssetNotFound(format!("{app_id}/{rel_path}"))
            }
            InstallerError::AppQuarantined { app_id, reason, .. } => {
                Self::AppQuarantined(format!("{app_id}: {reason}"))
            }
            InstallerError::AssetIntegrityFailed {
                app_id,
                rel_path,
                reason,
            } => Self::IntegrityFailed(format!("{app_id}/{rel_path}: {reason}")),
            InstallerError::InvalidAssetPath { rel_path, reason } => {
                Self::InvalidArgument(format!("{rel_path}: {reason}"))
            }
            InstallerError::Package(p) => Self::IntegrityFailed(p.to_string()),
            InstallerError::Manifest(m) => Self::InvalidArgument(m.to_string()),
            other => Self::RuntimeError(other.to_string()),
        }
    }
}

impl From<SyncStoreError> for FappCoreError {
    fn from(err: SyncStoreError) -> Self {
        match err {
            SyncStoreError::InvalidKey { key, reason } => {
                Self::InvalidArgument(format!("{key}: {reason}"))
            }
            SyncStoreError::AppIdMismatch { expected, got } => Self::InvalidArgument(format!(
                "sync batch appId `{got}` does not match target `{expected}`"
            )),
            other => Self::StorageError(other.to_string()),
        }
    }
}

impl From<FappCoreError> for HostError {
    fn from(err: FappCoreError) -> Self {
        match err {
            FappCoreError::InvalidArgument(msg) => HostError::invalid_arguments(msg),
            FappCoreError::PermissionDiffRequired { diff } => {
                let diff_json = serde_json::to_string(&diff).unwrap_or_else(|_| "{}".to_string());
                HostError::new("permission_diff_required", diff_json, false)
            }
            FappCoreError::AppNotFound(msg) => HostError::new("app_not_found", msg, false),
            FappCoreError::AssetNotFound(msg) => HostError::new("asset_not_found", msg, false),
            FappCoreError::AppQuarantined(msg) => HostError::new("app_quarantined", msg, false),
            FappCoreError::IntegrityFailed(msg) => HostError::new("integrity_failed", msg, false),
            FappCoreError::StorageError(msg) => HostError::storage(msg),
            FappCoreError::RuntimeError(msg) => HostError::internal(msg),
        }
    }
}

/// Thread-safe, zero-JIT offline `.fapp` Mini-App kernel mounted on [`crate::host::FabushiAppHost`].
pub struct IosFappCore {
    data_dir: PathBuf,
    apps_dir: PathBuf,
    storage_db_path: PathBuf,
    platform: AppPlatform,
    platform_str: String,
    allow_local_dev: AtomicBool,
    offline_mode: Arc<AtomicBool>,
    trusted_public_key_hexes: RwLock<BTreeMap<String, String>>,
    policy: RwLock<FappVerificationPolicy>,
    installer: Arc<FabushiAppInstaller>,
    storage: Arc<AppStorageStore>,
    bridge: Arc<FappBridgeDispatcher>,
}

impl IosFappCore {
    pub fn open(data_dir: PathBuf, platform: impl Into<String>) -> HostResult<Self> {
        let platform_str = platform.into();
        let parsed_platform = AppPlatform::parse(&platform_str).ok_or_else(|| {
            HostError::invalid_arguments(format!("unsupported platform `{platform_str}`"))
        })?;
        let apps_dir = data_dir.join("apps");
        std::fs::create_dir_all(&apps_dir).map_err(|e| {
            HostError::storage(format!(
                "Failed to create .fapp apps directory {:?}: {e}",
                apps_dir
            ))
        })?;
        let storage_db_path = data_dir.join("app_storage.db");
        let installer = Arc::new(
            FabushiAppInstaller::open(&apps_dir)
                .map_err(|e| HostError::storage(format!("Failed to open FabushiAppInstaller: {e}")))?,
        );
        let storage = Arc::new(
            AppStorageStore::open(
                &storage_db_path,
                format!("mobile-{}", parsed_platform.as_str()),
            )
            .map_err(|e| HostError::storage(format!("Failed to open app_storage.db: {e}")))?,
        );
        let offline_mode = Arc::new(AtomicBool::new(false));
        let bridge = Arc::new(FappBridgeDispatcher::new(
            Arc::clone(&installer),
            Arc::clone(&storage),
            parsed_platform,
            Arc::clone(&offline_mode),
        ));
        Ok(Self {
            data_dir,
            apps_dir,
            storage_db_path,
            platform: parsed_platform,
            platform_str: parsed_platform.as_str().to_string(),
            allow_local_dev: AtomicBool::new(false),
            offline_mode,
            trusted_public_key_hexes: RwLock::new(BTreeMap::new()),
            policy: RwLock::new(FappVerificationPolicy::default()),
            installer,
            storage,
            bridge,
        })
    }

    pub fn data_dir(&self) -> &Path {
        &self.data_dir
    }

    pub fn apps_dir(&self) -> &Path {
        &self.apps_dir
    }

    pub fn storage_db_path(&self) -> &Path {
        &self.storage_db_path
    }

    pub fn platform(&self) -> &str {
        &self.platform_str
    }

    pub fn allow_local_dev(&self) -> bool {
        self.allow_local_dev.load(Ordering::Acquire)
    }

    pub fn set_allow_local_dev(&self, allow: bool) {
        self.allow_local_dev.store(allow, Ordering::Release);
        self.policy.write().allow_unsigned_local_dev = allow;
    }

    pub fn set_allow_self_signed_community(&self, allow: bool) {
        self.policy.write().allow_self_signed_community = allow;
    }

    pub fn offline_mode(&self) -> bool {
        self.offline_mode.load(Ordering::Acquire)
    }

    pub fn set_offline_mode(&self, offline: bool) {
        self.offline_mode.store(offline, Ordering::Release);
    }

    pub fn add_trusted_public_key(
        &self,
        key_id: String,
        public_key_hex: String,
    ) -> HostResult<()> {
        let trimmed_id = key_id.trim();
        let trimmed_hex = public_key_hex.trim();
        if trimmed_id.is_empty() {
            return Err(HostError::invalid_arguments("key_id cannot be empty"));
        }
        let vk = verifying_key_from_hex(trimmed_hex)
            .map_err(|e| HostError::invalid_arguments(e.to_string()))?;
        self.policy
            .write()
            .trusted_public_keys
            .insert(trimmed_id.to_string(), vk);
        self.trusted_public_key_hexes
            .write()
            .insert(trimmed_id.to_string(), trimmed_hex.to_ascii_lowercase());
        Ok(())
    }

    pub fn trusted_public_keys_snapshot(&self) -> BTreeMap<String, String> {
        self.trusted_public_key_hexes.read().clone()
    }

    /// Verifies a `.fapp` archive in memory without mutating disk.
    pub fn inspect_package(&self, fapp_bytes: &[u8]) -> Result<PackageInspectionReport, FappCoreError> {
        let policy = self.policy.read().clone();
        Ok(self.installer.inspect_package(fapp_bytes, &policy)?)
    }

    /// Transactionally installs or upgrades a `.fapp` archive into the inactive A/B slot.
    pub fn install_package(
        &self,
        fapp_bytes: &[u8],
        approved_diff: bool,
    ) -> Result<InstallOutcome, FappCoreError> {
        let policy = self.policy.read().clone();
        let options = InstallOptions {
            approved_permission_diff: approved_diff,
            granted_capabilities: None,
            platform: self.platform,
            host_api_version: FABUSHI_HOST_API_VERSION.to_string(),
            pin_nav_rail: false,
        };
        Ok(self
            .installer
            .install_from_bytes(fapp_bytes, &policy, &options)?)
    }

    /// Atomically rolls back `app_id` to its previous verified A/B slot.
    pub fn rollback_app(&self, app_id: &str) -> Result<InstalledAppRecord, FappCoreError> {
        Ok(self.installer.rollback(app_id)?)
    }

    /// Uninstalls `app_id`, removing A/B slots and optionally purging SQLite storage & `data/`.
    pub fn uninstall_app(&self, app_id: &str, purge_data: bool) -> Result<bool, FappCoreError> {
        if purge_data {
            self.storage.purge_app_data(app_id)?;
        }
        Ok(self.installer.uninstall(app_id, purge_data)?)
    }

    /// Lists all installed `.fapp` records sorted by `app_id`.
    pub fn list_installed_apps(&self) -> Vec<InstalledAppRecord> {
        self.installer.list_installed()
    }

    /// Looks up a single installed `.fapp` record.
    pub fn get_installed_app(&self, app_id: &str) -> Option<InstalledAppRecord> {
        self.installer.get_installed(app_id)
    }

    /// Resolves and constant-time SHA-256 verifies an offline asset for `WKURLSchemeHandler`.
    pub fn resolve_asset(
        &self,
        app_id: &str,
        rel_path: &str,
    ) -> Result<VerifiedAsset, FappCoreError> {
        Ok(self.installer.resolve_verified_asset(app_id, rel_path)?)
    }

    /// Dispatches a `fabushi.host.v1` JSON-RPC bridge request, authoritatively pinning `req.app_id`.
    pub fn dispatch_bridge_rpc(
        &self,
        app_id: &str,
        request_json: &str,
    ) -> Result<HostBridgeResponse, FappCoreError> {
        let mut req: HostBridgeRequest = serde_json::from_str(request_json)
            .map_err(|e| FappCoreError::InvalidArgument(format!("invalid RPC JSON: {e}")))?;
        req.app_id = app_id.to_string();
        Ok(self.bridge.dispatch(&req))
    }

    /// Loads and returns the verified L1 `MiniAppUiSchema` envelope (`{ appId, version, sha256, schema }`).
    pub fn get_declarative_ui(&self, app_id: &str) -> Result<Value, FappCoreError> {
        let rec = self
            .installer
            .get_installed(app_id)
            .ok_or_else(|| FappCoreError::AppNotFound(app_id.to_string()))?;
        let schema_path = rec
            .manifest
            .entry
            .ui_schema
            .as_deref()
            .unwrap_or("ui/schema.json");
        let asset = self.installer.resolve_verified_asset(app_id, schema_path)?;
        let val: Value = serde_json::from_slice(&asset.bytes).map_err(|e| {
            FappCoreError::IntegrityFailed(format!("invalid ui/schema.json: {e}"))
        })?;
        Ok(json!({
            "appId": rec.app_id,
            "version": rec.version,
            "sha256": asset.sha256,
            "schema": val,
        }))
    }

    /// Exports incremental `storage.sync` LWW deltas for `app_id` since `since_rev`.
    pub fn export_sync_deltas(
        &self,
        app_id: &str,
        since_rev: u64,
    ) -> Result<AppSyncDeltaBatch, FappCoreError> {
        Ok(self.storage.export_sync_deltas(app_id, since_rev)?)
    }

    /// Deterministically LWW-merges an incoming `AppSyncDeltaBatch` into `app_id`'s `storage.sync`.
    pub fn merge_sync_deltas(
        &self,
        app_id: &str,
        batch: &AppSyncDeltaBatch,
    ) -> Result<SyncMergeReport, FappCoreError> {
        Ok(self.storage.merge_sync_deltas(app_id, batch)?)
    }

    /// Records a runtime crash against the Circuit Breaker.
    pub fn record_crash(&self, app_id: &str, reason: &str) -> Result<CrashDecision, FappCoreError> {
        self.record_crash_at(app_id, reason, Utc::now().timestamp_millis())
    }

    /// Deterministic-timestamp crash recording for reproducible circuit breaker testing.
    pub fn record_crash_at(
        &self,
        app_id: &str,
        reason: &str,
        now_ms: i64,
    ) -> Result<CrashDecision, FappCoreError> {
        Ok(self.installer.record_crash(app_id, reason, now_ms)?)
    }

    /// Clears crash state and re-enables a quarantined app.
    pub fn clear_crash_state(&self, app_id: &str) -> Result<InstalledAppRecord, FappCoreError> {
        Ok(self.installer.clear_crash_state(app_id)?)
    }

    /// Grants a single-use value-bound approval for a high-risk bridge RPC call.
    pub fn approve_once_rpc(&self, app_id: &str, method: &str, params: &Value) -> String {
        self.bridge.approve_once_rpc(app_id, method, params)
    }

    /// Executes an exported function in the app's verified zero-JIT WASM module (`entry.logicWasm`).
    pub fn execute_wasm_export(
        &self,
        app_id: &str,
        export_name: &str,
        args: &[WasmVal],
    ) -> Result<WasmExecutionResult, FappCoreError> {
        let rec = self
            .installer
            .get_installed(app_id)
            .ok_or_else(|| FappCoreError::AppNotFound(app_id.to_string()))?;
        let wasm_path = rec
            .manifest
            .entry
            .logic_wasm
            .as_deref()
            .ok_or_else(|| {
                FappCoreError::InvalidArgument(format!(
                    "app `{app_id}` does not declare entry.logicWasm"
                ))
            })?;
        let asset = self.installer.resolve_verified_asset(app_id, wasm_path)?;
        let module = self
            .bridge
            .wasm_runtime()
            .validate(&asset.bytes)
            .map_err(|e| FappCoreError::IntegrityFailed(e.to_string()))?;
        self.bridge
            .wasm_runtime()
            .execute_export(&module, export_name, args)
            .map_err(|e| FappCoreError::RuntimeError(e.to_string()))
    }

    /// Drains queued shell actions emitted by `fabushi.host.v1` bridge calls.
    pub fn drain_shell_actions(&self) -> Vec<HostShellAction> {
        self.bridge.drain_shell_actions()
    }

    /// Invoked during account logout / switch / server-URL switch to clear account-scoped sync
    /// state while preserving device-installed offline packages until explicitly uninstalled.
    pub fn reset_account_sync_state(&self) {
        let _ = self.storage.clear_account_sync_state();
    }

    /// Checkpoints `app_storage.db` WAL cleanly for iOS `0xdead10cc` background & shutdown safety.
    pub fn wal_checkpoint_truncate(&self) -> HostResult<()> {
        self.storage
            .wal_checkpoint_truncate()
            .map_err(|e| HostError::storage(format!("app_storage.db WAL checkpoint failed: {e}")))
    }
}
