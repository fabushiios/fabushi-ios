//! Deterministic `.fapp` ZIP archive builder, hardened verifier, constant-time SHA-256
//! integrity checker, Ed25519 signing/verification, and static security scanner.

use std::collections::{BTreeMap, BTreeSet};
use std::io::{Cursor, Read, Write};

use chrono::Utc;
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use reqwest::Url;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use thiserror::Error;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

use super::manifest::{
    check_host_api_compatibility, is_host_allowed_by_policy, is_public_http_url,
    validate_manifest, validate_safe_archive_rel_path, AppTrustTier, FabushiAppManifestV1,
    FappSignatureEnvelope, ManifestError, FABUSHI_HOST_API_VERSION,
};
use super::wasm_exec::{validate_wasm_module, WasmError, WasmSandboxLimits};

/// Hard `.fapp` archive limits matching the canonical ecosystem specification.
pub const MAX_FAPP_FILES: usize = 1024;
pub const MAX_FAPP_COMPRESSED_BYTES: usize = 64 * 1024 * 1024;
pub const MAX_FAPP_UNCOMPRESSED_BYTES: usize = 128 * 1024 * 1024;
pub const MAX_FAPP_SINGLE_FILE_BYTES: usize = 32 * 1024 * 1024;
pub const MAX_FAPP_RATIO_THRESHOLD_BYTES: u64 = 1024 * 1024;
pub const MAX_FAPP_COMPRESSION_RATIO: u64 = 100;

pub const MANIFEST_PATH: &str = "manifest.json";
pub const INTEGRITY_PATH: &str = "integrity.sha256";
pub const SIGNATURE_PATH: &str = "signature.ed25519";

/// Errors produced when building, unpacking, verifying, or scanning `.fapp` packages.
#[derive(Debug, Error)]
pub enum PackageError {
    #[error("archive exceeds maximum compressed size ({size} > {max} bytes)")]
    ArchiveTooLarge { size: usize, max: usize },
    #[error("archive exceeds maximum file count ({count} > {max})")]
    TooManyFiles { count: usize, max: usize },
    #[error("file `{path}` exceeds single-file uncompressed limit ({max} bytes)")]
    SingleFileTooLarge { path: String, max: usize },
    #[error("archive exceeds total uncompressed limit ({max} bytes)")]
    TotalUncompressedTooLarge { max: usize },
    #[error("suspicious compression ratio ({ratio}:1) for `{path}` (zip bomb rejected)")]
    ZipBombSuspected { path: String, ratio: u64 },
    #[error("unsafe zip entry `{path}`: {reason}")]
    UnsafeArchiveEntry { path: String, reason: String },
    #[error("duplicate archive entry `{path}`")]
    DuplicateArchiveEntry { path: String },
    #[error("required package file `{path}` is missing")]
    MissingRequiredFile { path: String },
    #[error("invalid manifest JSON: {0}")]
    InvalidManifestJson(String),
    #[error("manifest validation failed: {0}")]
    Manifest(#[from] ManifestError),
    #[error("integrity verification failed for `{path}`: {reason}")]
    IntegrityMismatch { path: String, reason: String },
    #[error("package signature missing for trust tier `{tier}`")]
    MissingSignature { tier: String },
    #[error("package signature verification failed: {0}")]
    InvalidSignature(String),
    #[error("untrusted publisher key `{key_id}` for trust tier `{tier}`")]
    UntrustedPublisherKey { key_id: String, tier: String },
    #[error("static security scan blocked package: {reasons:?}")]
    SecurityScanBlocked { reasons: Vec<String> },
    #[error("bundled WASM module `{path}` failed validation: {source}")]
    InvalidWasmModule {
        path: String,
        #[source]
        source: WasmError,
    },
    #[error("bundled workflow `{path}` is invalid: {reason}")]
    InvalidWorkflow { path: String, reason: String },
    #[error("bundled UI schema `{path}` is invalid: {reason}")]
    InvalidUiSchema { path: String, reason: String },
    #[error("key encoding error: {0}")]
    KeyEncoding(String),
    #[error("ZIP codec error: {0}")]
    Zip(String),
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
}

/// Static security scan finding for a `.fapp` archive.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PackageSecurityFinding {
    pub file: String,
    pub rule_id: String,
    pub blocked: bool,
    pub message: String,
}

/// Aggregate static security report produced during `.fapp` verification.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PackageSecurityReport {
    pub passed: bool,
    pub findings: Vec<PackageSecurityFinding>,
    pub scanned_skills: BTreeMap<String, Value>,
}

/// Policy controlling signature trust and compatibility checks during `.fapp` verification.
#[derive(Debug, Clone)]
pub struct FappVerificationPolicy {
    pub trusted_public_keys: BTreeMap<String, VerifyingKey>,
    pub allow_unsigned_local_dev: bool,
    pub allow_self_signed_community: bool,
    pub host_api_version: String,
    pub wasm_limits: WasmSandboxLimits,
}

impl Default for FappVerificationPolicy {
    fn default() -> Self {
        Self {
            trusted_public_keys: BTreeMap::new(),
            allow_unsigned_local_dev: false,
            allow_self_signed_community: false,
            host_api_version: FABUSHI_HOST_API_VERSION.to_string(),
            wasm_limits: WasmSandboxLimits::default(),
        }
    }
}

impl FappVerificationPolicy {
    pub fn with_trusted_key(mut self, key_id: impl Into<String>, key: VerifyingKey) -> Self {
        self.trusted_public_keys.insert(key_id.into(), key);
        self
    }

    pub fn allow_local_dev(mut self, allow: bool) -> Self {
        self.allow_unsigned_local_dev = allow;
        self
    }

    pub fn allow_self_signed_community(mut self, allow: bool) -> Self {
        self.allow_self_signed_community = allow;
        self
    }
}

/// Fully verified, integrity-checked, and security-scanned `.fapp` package in memory.
#[derive(Debug, Clone)]
pub struct VerifiedFappPackage {
    pub manifest: FabushiAppManifestV1,
    pub package_sha256: String,
    pub integrity_sha256_raw: String,
    pub file_hashes: BTreeMap<String, String>,
    pub files: BTreeMap<String, Vec<u8>>,
    pub signature: Option<FappSignatureEnvelope>,
    pub verified_key_id: Option<String>,
    pub security_scan: PackageSecurityReport,
}

/// Deterministic `.fapp` package builder (used for package authoring and real signed test fixtures).
#[derive(Debug, Clone)]
pub struct FappPackageBuilder {
    manifest: FabushiAppManifestV1,
    files: BTreeMap<String, Vec<u8>>,
}

impl FappPackageBuilder {
    pub fn new(manifest: FabushiAppManifestV1) -> Result<Self, PackageError> {
        validate_manifest(&manifest)?;
        Ok(Self {
            manifest,
            files: BTreeMap::new(),
        })
    }

    pub fn manifest(&self) -> &FabushiAppManifestV1 {
        &self.manifest
    }

    /// Adds a single regular file at `rel_path` (excluding auto-generated integrity/signature files).
    pub fn add_file(
        &mut self,
        rel_path: &str,
        bytes: impl Into<Vec<u8>>,
    ) -> Result<&mut Self, PackageError> {
        let clean = validate_safe_archive_rel_path(rel_path).map_err(|reason| {
            PackageError::UnsafeArchiveEntry {
                path: rel_path.to_string(),
                reason,
            }
        })?;
        if clean == INTEGRITY_PATH || clean == SIGNATURE_PATH || clean == MANIFEST_PATH {
            return Err(PackageError::UnsafeArchiveEntry {
                path: clean,
                reason: "reserved metadata file is managed automatically by FappPackageBuilder"
                    .to_string(),
            });
        }
        let data = bytes.into();
        if data.len() > MAX_FAPP_SINGLE_FILE_BYTES {
            return Err(PackageError::SingleFileTooLarge {
                path: clean,
                max: MAX_FAPP_SINGLE_FILE_BYTES,
            });
        }
        self.files.insert(clean, data);
        Ok(self)
    }

    /// Builds a deterministic unsigned `.fapp` ZIP archive (suitable for `localDev`).
    pub fn build_unsigned(&self) -> Result<Vec<u8>, PackageError> {
        self.build_internal(None)
    }

    /// Builds a deterministic Ed25519-signed `.fapp` ZIP archive.
    pub fn build_signed(
        &self,
        signing_key: &SigningKey,
        key_id: impl Into<String>,
    ) -> Result<Vec<u8>, PackageError> {
        self.build_internal(Some((signing_key, key_id.into())))
    }

    fn build_internal(
        &self,
        signer: Option<(&SigningKey, String)>,
    ) -> Result<Vec<u8>, PackageError> {
        validate_manifest(&self.manifest)?;
        let mut all_files: BTreeMap<String, Vec<u8>> = self.files.clone();
        let manifest_bytes = serde_json::to_vec_pretty(&self.manifest)
            .map_err(|e| PackageError::InvalidManifestJson(e.to_string()))?;
        all_files.insert(MANIFEST_PATH.to_string(), manifest_bytes);

        let total_files = all_files.len() + 1 + usize::from(signer.is_some());
        if total_files > MAX_FAPP_FILES {
            return Err(PackageError::TooManyFiles {
                count: total_files,
                max: MAX_FAPP_FILES,
            });
        }

        let mut total_uncompressed = 0usize;
        for (path, data) in &all_files {
            if data.len() > MAX_FAPP_SINGLE_FILE_BYTES {
                return Err(PackageError::SingleFileTooLarge {
                    path: path.clone(),
                    max: MAX_FAPP_SINGLE_FILE_BYTES,
                });
            }
            total_uncompressed = total_uncompressed.saturating_add(data.len());
            if total_uncompressed > MAX_FAPP_UNCOMPRESSED_BYTES {
                return Err(PackageError::TotalUncompressedTooLarge {
                    max: MAX_FAPP_UNCOMPRESSED_BYTES,
                });
            }
        }

        let integrity_raw = build_integrity_manifest(&all_files);
        let integrity_bytes = integrity_raw.as_bytes().to_vec();

        let signature_bytes = if let Some((signing_key, key_id)) = signer {
            let envelope = sign_integrity_bytes(signing_key, &key_id, &integrity_bytes)?;
            Some(
                serde_json::to_vec_pretty(&envelope)
                    .map_err(|e| PackageError::InvalidSignature(e.to_string()))?,
            )
        } else {
            None
        };

        let mut archive_entries = all_files;
        archive_entries.insert(INTEGRITY_PATH.to_string(), integrity_bytes);
        if let Some(sig) = signature_bytes {
            archive_entries.insert(SIGNATURE_PATH.to_string(), sig);
        }

        let mut cursor = Cursor::new(Vec::new());
        {
            let mut writer = ZipWriter::new(&mut cursor);
            let options = SimpleFileOptions::default()
                .compression_method(CompressionMethod::Deflated)
                .unix_permissions(0o644);
            for (rel_path, data) in &archive_entries {
                writer
                    .start_file(rel_path, options)
                    .map_err(|e| PackageError::Zip(e.to_string()))?;
                writer.write_all(data)?;
            }
            writer
                .finish()
                .map_err(|e| PackageError::Zip(e.to_string()))?;
        }
        let zip_bytes = cursor.into_inner();
        if zip_bytes.len() > MAX_FAPP_COMPRESSED_BYTES {
            return Err(PackageError::ArchiveTooLarge {
                size: zip_bytes.len(),
                max: MAX_FAPP_COMPRESSED_BYTES,
            });
        }
        Ok(zip_bytes)
    }
}

/// Generates a fresh Ed25519 publisher keypair using OS CSPRNG (`getrandom`).
pub fn generate_ed25519_keypair() -> Result<(SigningKey, VerifyingKey), PackageError> {
    let mut seed = [0u8; 32];
    getrandom::getrandom(&mut seed)
        .map_err(|e| PackageError::KeyEncoding(format!("CSPRNG failed: {e}")))?;
    let sk = SigningKey::from_bytes(&seed);
    let vk = sk.verifying_key();
    Ok((sk, vk))
}

/// Decodes a 64-char hex Ed25519 signing key seed.
pub fn signing_key_from_hex(raw_hex: &str) -> Result<SigningKey, PackageError> {
    let bytes = hex::decode(raw_hex.trim())
        .map_err(|e| PackageError::KeyEncoding(format!("invalid signing key hex: {e}")))?;
    let arr: [u8; 32] = bytes.try_into().map_err(|_| {
        PackageError::KeyEncoding("Ed25519 signing key seed must be 32 bytes".to_string())
    })?;
    Ok(SigningKey::from_bytes(&arr))
}

/// Decodes a 64-char hex Ed25519 verifying (public) key.
pub fn verifying_key_from_hex(raw_hex: &str) -> Result<VerifyingKey, PackageError> {
    let bytes = hex::decode(raw_hex.trim())
        .map_err(|e| PackageError::KeyEncoding(format!("invalid verifying key hex: {e}")))?;
    let arr: [u8; 32] = bytes.try_into().map_err(|_| {
        PackageError::KeyEncoding("Ed25519 public key must be 32 bytes".to_string())
    })?;
    VerifyingKey::from_bytes(&arr)
        .map_err(|e| PackageError::KeyEncoding(format!("invalid Ed25519 public key: {e}")))
}

/// Computes lowercase hex SHA-256 of `bytes`.
pub fn sha256_hex(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex::encode(hasher.finalize())
}

/// Constant-time verification that `bytes` matches `expected_sha256_hex`.
pub fn verify_bytes_sha256_ct(bytes: &[u8], expected_sha256_hex: &str) -> bool {
    let actual = sha256_hex(bytes);
    let expected = expected_sha256_hex.trim().to_ascii_lowercase();
    if actual.len() != expected.len() {
        return false;
    }
    bool::from(actual.as_bytes().ct_eq(expected.as_bytes()))
}

/// Builds the canonical sorted `integrity.sha256` payload (`<64-hex>  <rel_path>\n`).
pub fn build_integrity_manifest(files: &BTreeMap<String, Vec<u8>>) -> String {
    let mut out = String::new();
    for (path, bytes) in files {
        if path == INTEGRITY_PATH || path == SIGNATURE_PATH {
            continue;
        }
        out.push_str(&sha256_hex(bytes));
        out.push_str("  ");
        out.push_str(path);
        out.push('\n');
    }
    out
}

/// Signs the exact raw bytes of `integrity.sha256` into a [`FappSignatureEnvelope`].
pub fn sign_integrity_bytes(
    signing_key: &SigningKey,
    key_id: &str,
    integrity_bytes: &[u8],
) -> Result<FappSignatureEnvelope, PackageError> {
    if key_id.trim().is_empty() {
        return Err(PackageError::KeyEncoding(
            "key_id cannot be empty".to_string(),
        ));
    }
    let sig = signing_key.sign(integrity_bytes);
    Ok(FappSignatureEnvelope {
        algorithm: "ed25519".to_string(),
        key_id: key_id.trim().to_string(),
        public_key: hex::encode(signing_key.verifying_key().to_bytes()),
        signature: hex::encode(sig.to_bytes()),
        signed_target: INTEGRITY_PATH.to_string(),
        signed_at: Utc::now().to_rfc3339(),
    })
}

/// Inspects, unpacks safely in memory, verifies integrity & Ed25519 signature, and statically
/// scans a `.fapp` archive before installation.
pub fn inspect_and_verify_fapp(
    bytes: &[u8],
    policy: &FappVerificationPolicy,
) -> Result<VerifiedFappPackage, PackageError> {
    if bytes.len() > MAX_FAPP_COMPRESSED_BYTES {
        return Err(PackageError::ArchiveTooLarge {
            size: bytes.len(),
            max: MAX_FAPP_COMPRESSED_BYTES,
        });
    }

    verify_raw_zip_central_directory(bytes)?;
    let package_sha256 = sha256_hex(bytes);
    let mut archive =
        ZipArchive::new(Cursor::new(bytes)).map_err(|e| PackageError::Zip(e.to_string()))?;
    if archive.len() > MAX_FAPP_FILES {
        return Err(PackageError::TooManyFiles {
            count: archive.len(),
            max: MAX_FAPP_FILES,
        });
    }

    let mut files: BTreeMap<String, Vec<u8>> = BTreeMap::new();
    let mut total_uncompressed = 0usize;

    for i in 0..archive.len() {
        let mut entry = archive
            .by_index(i)
            .map_err(|e| PackageError::Zip(format!("entry #{i}: {e}")))?;
        let raw_name = entry
            .name()
            .map_err(|e| PackageError::UnsafeArchiveEntry {
                path: format!("entry#{i}"),
                reason: format!("invalid UTF-8 archive entry name: {e}"),
            })?
            .into_owned();
        if let Some(mode) = entry.unix_mode() {
            if (mode & 0o170000) == 0o120000 {
                return Err(PackageError::UnsafeArchiveEntry {
                    path: raw_name,
                    reason: "symlink entry rejected".to_string(),
                });
            }
        }
        if entry.enclosed_name().is_none() {
            return Err(PackageError::UnsafeArchiveEntry {
                path: raw_name,
                reason: "zip-slip path traversal rejected".to_string(),
            });
        }
        if entry.is_dir() {
            let trimmed = raw_name.trim_end_matches('/');
            if !trimmed.is_empty() {
                validate_safe_archive_rel_path(trimmed).map_err(|reason| {
                    PackageError::UnsafeArchiveEntry {
                        path: raw_name,
                        reason,
                    }
                })?;
            }
            continue;
        }
        let clean_path = validate_safe_archive_rel_path(&raw_name).map_err(|reason| {
            PackageError::UnsafeArchiveEntry {
                path: raw_name,
                reason,
            }
        })?;
        if files.contains_key(&clean_path) {
            return Err(PackageError::DuplicateArchiveEntry { path: clean_path });
        }

        let compressed_size = entry.compressed_size();
        let remaining_total = MAX_FAPP_UNCOMPRESSED_BYTES.saturating_sub(total_uncompressed);
        let ratio_cap = MAX_FAPP_RATIO_THRESHOLD_BYTES
            .max(compressed_size.max(1).saturating_mul(MAX_FAPP_COMPRESSION_RATIO));
        let hard_cap = (MAX_FAPP_SINGLE_FILE_BYTES as u64)
            .min(remaining_total as u64)
            .min(ratio_cap);
        let mut buf = Vec::new();
        entry
            .by_ref()
            .take(hard_cap.saturating_add(1))
            .read_to_end(&mut buf)?;
        let uncompressed_len = buf.len() as u64;
        if buf.len() > MAX_FAPP_SINGLE_FILE_BYTES {
            return Err(PackageError::SingleFileTooLarge {
                path: clean_path,
                max: MAX_FAPP_SINGLE_FILE_BYTES,
            });
        }
        if total_uncompressed.saturating_add(buf.len()) > MAX_FAPP_UNCOMPRESSED_BYTES {
            return Err(PackageError::TotalUncompressedTooLarge {
                max: MAX_FAPP_UNCOMPRESSED_BYTES,
            });
        }
        let denom = compressed_size.max(1);
        if uncompressed_len > hard_cap
            || (uncompressed_len > MAX_FAPP_RATIO_THRESHOLD_BYTES
                && uncompressed_len > denom.saturating_mul(MAX_FAPP_COMPRESSION_RATIO))
        {
            return Err(PackageError::ZipBombSuspected {
                path: clean_path,
                ratio: uncompressed_len.div_ceil(denom),
            });
        }
        total_uncompressed = total_uncompressed.saturating_add(buf.len());
        files.insert(clean_path, buf);
    }

    let manifest_bytes = files
        .get(MANIFEST_PATH)
        .ok_or_else(|| PackageError::MissingRequiredFile {
            path: MANIFEST_PATH.to_string(),
        })?;
    let manifest: FabushiAppManifestV1 = serde_json::from_slice(manifest_bytes)
        .map_err(|e| PackageError::InvalidManifestJson(e.to_string()))?;
    validate_manifest(&manifest)?;
    check_host_api_compatibility(&manifest, &policy.host_api_version)?;

    let integrity_bytes = files
        .get(INTEGRITY_PATH)
        .ok_or_else(|| PackageError::MissingRequiredFile {
            path: INTEGRITY_PATH.to_string(),
        })?
        .clone();
    let integrity_raw =
        String::from_utf8(integrity_bytes.clone()).map_err(|_| PackageError::IntegrityMismatch {
            path: INTEGRITY_PATH.to_string(),
            reason: "integrity.sha256 is not valid UTF-8".to_string(),
        })?;
    let file_hashes = verify_integrity_manifest(&integrity_raw, &files)?;

    let (signature, verified_key_id) =
        verify_package_signature(&manifest, &integrity_bytes, files.get(SIGNATURE_PATH), policy)?;

    let security_scan = scan_verified_package_files(&manifest, &files, &policy.wasm_limits)?;
    if !security_scan.passed {
        let reasons = security_scan
            .findings
            .iter()
            .filter(|f| f.blocked)
            .map(|f| format!("{}: [{}] {}", f.file, f.rule_id, f.message))
            .collect();
        return Err(PackageError::SecurityScanBlocked { reasons });
    }

    Ok(VerifiedFappPackage {
        manifest,
        package_sha256,
        integrity_sha256_raw: integrity_raw,
        file_hashes,
        files,
        signature,
        verified_key_id,
        security_scan,
    })
}

fn verify_integrity_manifest(
    integrity_raw: &str,
    files: &BTreeMap<String, Vec<u8>>,
) -> Result<BTreeMap<String, String>, PackageError> {
    let mut declared: BTreeMap<String, String> = BTreeMap::new();
    for (idx, line) in integrity_raw.lines().enumerate() {
        if line.trim().is_empty() {
            continue;
        }
        let Some((hash_hex, rel_path)) = line.split_once("  ") else {
            return Err(PackageError::IntegrityMismatch {
                path: INTEGRITY_PATH.to_string(),
                reason: format!("malformed line {} in integrity.sha256", idx + 1),
            });
        };
        if hash_hex.len() != 64 || !hash_hex.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(PackageError::IntegrityMismatch {
                path: rel_path.to_string(),
                reason: "invalid SHA-256 hex digest".to_string(),
            });
        }
        let clean = validate_safe_archive_rel_path(rel_path).map_err(|reason| {
            PackageError::IntegrityMismatch {
                path: rel_path.to_string(),
                reason,
            }
        })?;
        if clean == INTEGRITY_PATH || clean == SIGNATURE_PATH {
            return Err(PackageError::IntegrityMismatch {
                path: clean,
                reason: "integrity.sha256 must not list integrity/signature metadata files"
                    .to_string(),
            });
        }
        if declared
            .insert(clean.clone(), hash_hex.to_ascii_lowercase())
            .is_some()
        {
            return Err(PackageError::IntegrityMismatch {
                path: clean,
                reason: "duplicate entry in integrity.sha256".to_string(),
            });
        }
    }

    let expected_paths: BTreeSet<&String> = files
        .keys()
        .filter(|p| p.as_str() != INTEGRITY_PATH && p.as_str() != SIGNATURE_PATH)
        .collect();
    for path in &expected_paths {
        let Some(expected_hash) = declared.get(*path) else {
            return Err(PackageError::IntegrityMismatch {
                path: (*path).clone(),
                reason: "archive file missing from integrity.sha256".to_string(),
            });
        };
        let bytes = &files[*path];
        if !verify_bytes_sha256_ct(bytes, expected_hash) {
            return Err(PackageError::IntegrityMismatch {
                path: (*path).clone(),
                reason: "SHA-256 digest mismatch (tampered payload)".to_string(),
            });
        }
    }
    for path in declared.keys() {
        if !files.contains_key(path) {
            return Err(PackageError::IntegrityMismatch {
                path: path.clone(),
                reason: "file listed in integrity.sha256 is absent from archive".to_string(),
            });
        }
    }
    Ok(declared)
}

fn verify_package_signature(
    manifest: &FabushiAppManifestV1,
    integrity_bytes: &[u8],
    sig_file_bytes: Option<&Vec<u8>>,
    policy: &FappVerificationPolicy,
) -> Result<(Option<FappSignatureEnvelope>, Option<String>), PackageError> {
    let Some(raw_sig) = sig_file_bytes else {
        if manifest.trust_tier == AppTrustTier::LocalDev && policy.allow_unsigned_local_dev {
            return Ok((None, None));
        }
        return Err(PackageError::MissingSignature {
            tier: manifest.trust_tier.as_str().to_string(),
        });
    };

    let envelope: FappSignatureEnvelope = serde_json::from_slice(raw_sig)
        .map_err(|e| PackageError::InvalidSignature(format!("invalid signature JSON: {e}")))?;
    if !envelope.algorithm.eq_ignore_ascii_case("ed25519") {
        return Err(PackageError::InvalidSignature(format!(
            "unsupported signature algorithm `{}`",
            envelope.algorithm
        )));
    }
    if envelope.signed_target != INTEGRITY_PATH {
        return Err(PackageError::InvalidSignature(format!(
            "unexpected signedTarget `{}`",
            envelope.signed_target
        )));
    }

    let embedded_vk = verifying_key_from_hex(&envelope.public_key)?;
    let sig_raw = hex::decode(envelope.signature.trim())
        .map_err(|e| PackageError::InvalidSignature(format!("invalid signature hex: {e}")))?;
    let sig_arr: [u8; 64] = sig_raw
        .try_into()
        .map_err(|_| PackageError::InvalidSignature("Ed25519 signature must be 64 bytes".into()))?;
    let sig = Signature::from_bytes(&sig_arr);

    let trusted_key = policy.trusted_public_keys.get(&envelope.key_id);
    let verify_key = match trusted_key {
        Some(pinned) => {
            if pinned.to_bytes() != embedded_vk.to_bytes() {
                return Err(PackageError::InvalidSignature(format!(
                    "publicKey mismatch for pinned keyId `{}`",
                    envelope.key_id
                )));
            }
            pinned
        }
        None => {
            let self_signed_ok = match manifest.trust_tier {
                AppTrustTier::LocalDev => policy.allow_unsigned_local_dev,
                AppTrustTier::Community => policy.allow_self_signed_community,
                AppTrustTier::Official | AppTrustTier::Verified => false,
            };
            if !self_signed_ok {
                return Err(PackageError::UntrustedPublisherKey {
                    key_id: envelope.key_id.clone(),
                    tier: manifest.trust_tier.as_str().to_string(),
                });
            }
            &embedded_vk
        }
    };

    verify_key
        .verify(integrity_bytes, &sig)
        .map_err(|_| PackageError::InvalidSignature("Ed25519 signature check failed".into()))?;

    let verified_key_id = Some(envelope.key_id.clone());
    Ok((Some(envelope), verified_key_id))
}

fn scan_verified_package_files(
    manifest: &FabushiAppManifestV1,
    files: &BTreeMap<String, Vec<u8>>,
    wasm_limits: &WasmSandboxLimits,
) -> Result<PackageSecurityReport, PackageError> {
    let mut findings = Vec::new();
    let mut scanned_skills = BTreeMap::new();

    if let Some(wasm_path) = &manifest.entry.logic_wasm {
        let wasm_bytes = files
            .get(wasm_path)
            .ok_or_else(|| PackageError::MissingRequiredFile {
                path: wasm_path.clone(),
            })?;
        validate_wasm_module(wasm_bytes, wasm_limits).map_err(|source| {
            PackageError::InvalidWasmModule {
                path: wasm_path.clone(),
                source,
            }
        })?;
    }
    if let Some(ui_path) = &manifest.entry.ui_schema {
        let ui_bytes = files
            .get(ui_path)
            .ok_or_else(|| PackageError::MissingRequiredFile {
                path: ui_path.clone(),
            })?;
        let val: Value = serde_json::from_slice(ui_bytes).map_err(|e| {
            PackageError::InvalidUiSchema {
                path: ui_path.clone(),
                reason: e.to_string(),
            }
        })?;
        if !val.is_object() {
            return Err(PackageError::InvalidUiSchema {
                path: ui_path.clone(),
                reason: "ui/schema.json root must be a JSON object".to_string(),
            });
        }
    }
    if let Some(web_index) = &manifest.entry.web_index {
        if !files.contains_key(web_index) {
            return Err(PackageError::MissingRequiredFile {
                path: web_index.clone(),
            });
        }
    }
    for skill in &manifest.contributions.skills {
        if !files.contains_key(&skill.path) {
            return Err(PackageError::MissingRequiredFile {
                path: skill.path.clone(),
            });
        }
    }
    for wf in &manifest.contributions.workflows {
        let wf_bytes = files
            .get(&wf.path)
            .ok_or_else(|| PackageError::MissingRequiredFile {
                path: wf.path.clone(),
            })?;
        let wf_val: Value =
            serde_json::from_slice(wf_bytes).map_err(|e| PackageError::InvalidWorkflow {
                path: wf.path.clone(),
                reason: e.to_string(),
            })?;
        let valid_wf = wf_val.is_object()
            && wf_val
                .get("workflow_id")
                .or_else(|| wf_val.get("workflowId"))
                .and_then(Value::as_str)
                .is_some_and(|s| !s.trim().is_empty())
            && wf_val.get("nodes").and_then(Value::as_array).is_some();
        if !valid_wf {
            return Err(PackageError::InvalidWorkflow {
                path: wf.path.clone(),
                reason: "workflow JSON must declare non-empty workflow_id and nodes array"
                    .to_string(),
            });
        }
    }

    for (path, bytes) in files {
        let is_skill =
            path.ends_with("SKILL.md") || (path.starts_with("skills/") && path.ends_with(".md"));
        if is_skill {
            let content = std::str::from_utf8(bytes).map_err(|_| {
                PackageError::SecurityScanBlocked {
                    reasons: vec![format!("{path}: SKILL.md must be valid UTF-8")],
                }
            })?;
            let blocked_reasons = scan_bundled_skill_markdown(content);
            let is_blocked = !blocked_reasons.is_empty();
            for reason in &blocked_reasons {
                findings.push(PackageSecurityFinding {
                    file: path.clone(),
                    rule_id: "skill.scanner".to_string(),
                    blocked: true,
                    message: reason.clone(),
                });
            }
            scanned_skills.insert(
                path.clone(),
                json!({
                    "passed": !is_blocked,
                    "blockingReasons": blocked_reasons,
                }),
            );
        }

        if path.ends_with(".wasm") && manifest.entry.logic_wasm.as_deref() != Some(path.as_str()) {
            validate_wasm_module(bytes, wasm_limits).map_err(|source| {
                PackageError::InvalidWasmModule {
                    path: path.clone(),
                    source,
                }
            })?;
        }

        if path.starts_with("ui/web/") && (path.ends_with(".html") || path.ends_with(".htm")) {
            if let Ok(text) = std::str::from_utf8(bytes) {
                scan_web_html_security(path, text, manifest, &mut findings);
            }
        }
    }

    let passed = !findings.iter().any(|f| f.blocked);
    Ok(PackageSecurityReport {
        passed,
        findings,
        scanned_skills,
    })
}

fn scan_bundled_skill_markdown(content: &str) -> Vec<String> {
    let lower = content.to_ascii_lowercase();
    let mut reasons = Vec::new();
    for (pattern, desc) in [
        (
            "ignore previous instructions",
            "prompt injection phrase detected",
        ),
        (
            "exfiltrate",
            "suspicious data exfiltration instruction detected",
        ),
        (
            "curl | sh",
            "remote pipe-to-shell execution pattern detected",
        ),
        (
            "curl|sh",
            "remote pipe-to-shell execution pattern detected",
        ),
        ("rm -rf /", "destructive shell pattern detected"),
    ] {
        if lower.contains(pattern) {
            reasons.push(format!("{desc}: `{pattern}`"));
        }
    }
    reasons
}

fn scan_web_html_security(
    path: &str,
    html: &str,
    manifest: &FabushiAppManifestV1,
    findings: &mut Vec<PackageSecurityFinding>,
) {
    let lower = html.to_ascii_lowercase();
    for forbidden in [
        concat!("fi", "le://"),
        "chrome://",
        "tauri://",
        "electron://",
        "smb://",
    ] {
        if lower.contains(forbidden) {
            findings.push(PackageSecurityFinding {
                file: path.to_string(),
                rule_id: "web.forbidden_scheme".to_string(),
                blocked: true,
                message: format!("HTML references forbidden local/privileged scheme `{forbidden}`"),
            });
        }
    }
    for chunk in lower.split("<script").skip(1) {
        let Some(tag_end) = chunk.find('>') else {
            continue;
        };
        let attrs = &chunk[..tag_end];
        for marker in ["src=\"", "src='"] {
            if let Some(idx) = attrs.find(marker) {
                let rest = &attrs[idx + marker.len()..];
                let quote = marker.as_bytes()[marker.len() - 1] as char;
                if let Some(end_q) = rest.find(quote) {
                    let src = rest[..end_q].trim();
                    if src.starts_with("http://") || src.starts_with("https://") {
                        if !is_public_http_url(src) {
                            findings.push(PackageSecurityFinding {
                                file: path.to_string(),
                                rule_id: "web.ssrf_script_src".to_string(),
                                blocked: true,
                                message: format!(
                                    "script src `{src}` blocked by public network guard"
                                ),
                            });
                        } else if let Ok(parsed) = Url::parse(src) {
                            if let Some(host) = parsed.host_str() {
                                if !is_host_allowed_by_policy(host, &manifest.network) {
                                    findings.push(PackageSecurityFinding {
                                        file: path.to_string(),
                                        rule_id: "web.unlisted_script_host".to_string(),
                                        blocked: true,
                                        message: format!(
                                            "external script host `{host}` not in manifest.network.allowHosts"
                                        ),
                                    });
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Pre-validates raw PKZIP Central Directory structure before `zip::ZipArchive::new`,
/// closing Trojan-Zip attacks where a ZIP library silently deduplicates duplicate Central
/// Directory filenames or ignores Local File Header vs Central Directory filename mismatches.
fn verify_raw_zip_central_directory(bytes: &[u8]) -> Result<(), PackageError> {
    if bytes.len() < 22 {
        return Err(PackageError::Zip(
            "archive shorter than PKZIP EOCD".to_string(),
        ));
    }
    let min_eocd = bytes.len().saturating_sub(22 + 65_535);
    let mut eocd_pos = None;
    let mut scan = bytes.len() - 22;
    loop {
        if &bytes[scan..scan + 4] == b"PK\x05\x06" {
            let comment_len = u16::from_le_bytes([bytes[scan + 20], bytes[scan + 21]]) as usize;
            if scan + 22 + comment_len == bytes.len() {
                eocd_pos = Some(scan);
                break;
            }
        }
        if scan == min_eocd {
            break;
        }
        scan -= 1;
    }
    let eocd = eocd_pos.ok_or_else(|| {
        PackageError::Zip("PKZIP End-of-Central-Directory not found".to_string())
    })?;

    let disk_num = u16::from_le_bytes([bytes[eocd + 4], bytes[eocd + 5]]);
    let cd_disk = u16::from_le_bytes([bytes[eocd + 6], bytes[eocd + 7]]);
    if disk_num != 0 || cd_disk != 0 {
        return Err(PackageError::Zip(
            "multi-disk or ZIP64 archives are not supported for .fapp".to_string(),
        ));
    }
    let entries_on_disk = u16::from_le_bytes([bytes[eocd + 8], bytes[eocd + 9]]) as usize;
    let total_entries = u16::from_le_bytes([bytes[eocd + 10], bytes[eocd + 11]]) as usize;
    if entries_on_disk != total_entries || total_entries == 0xFFFF {
        return Err(PackageError::Zip(
            "inconsistent or ZIP64 central directory entry count".to_string(),
        ));
    }
    if total_entries > MAX_FAPP_FILES {
        return Err(PackageError::TooManyFiles {
            count: total_entries,
            max: MAX_FAPP_FILES,
        });
    }
    let cd_size = u32::from_le_bytes([
        bytes[eocd + 12],
        bytes[eocd + 13],
        bytes[eocd + 14],
        bytes[eocd + 15],
    ]) as usize;
    let cd_offset = u32::from_le_bytes([
        bytes[eocd + 16],
        bytes[eocd + 17],
        bytes[eocd + 18],
        bytes[eocd + 19],
    ]) as usize;
    let cd_end = cd_offset
        .checked_add(cd_size)
        .filter(|&end| end <= eocd)
        .ok_or_else(|| PackageError::Zip("central directory extends past EOCD".to_string()))?;

    let mut pos = cd_offset;
    let mut seen_names: BTreeSet<&[u8]> = BTreeSet::new();
    for idx in 0..total_entries {
        if pos + 46 > cd_end || &bytes[pos..pos + 4] != b"PK\x01\x02" {
            return Err(PackageError::Zip(format!(
                "corrupt central directory header at entry #{idx}"
            )));
        }
        let name_len = u16::from_le_bytes([bytes[pos + 28], bytes[pos + 29]]) as usize;
        let extra_len = u16::from_le_bytes([bytes[pos + 30], bytes[pos + 31]]) as usize;
        let comment_len = u16::from_le_bytes([bytes[pos + 32], bytes[pos + 33]]) as usize;
        let local_off = u32::from_le_bytes([
            bytes[pos + 42],
            bytes[pos + 43],
            bytes[pos + 44],
            bytes[pos + 45],
        ]) as usize;

        let name_start = pos + 46;
        let name_end = name_start
            .checked_add(name_len)
            .filter(|&e| e <= cd_end)
            .ok_or_else(|| PackageError::Zip("central directory filename out of bounds".into()))?;
        let cd_name = &bytes[name_start..name_end];
        if !seen_names.insert(cd_name) {
            return Err(PackageError::DuplicateArchiveEntry {
                path: String::from_utf8_lossy(cd_name).into_owned(),
            });
        }

        if local_off + 30 > cd_offset || &bytes[local_off..local_off + 4] != b"PK\x03\x04" {
            return Err(PackageError::Zip(format!(
                "invalid local file header offset for entry #{idx}"
            )));
        }
        let lh_name_len =
            u16::from_le_bytes([bytes[local_off + 26], bytes[local_off + 27]]) as usize;
        let lh_name_start = local_off + 30;
        let lh_name_end = lh_name_start
            .checked_add(lh_name_len)
            .filter(|&e| e <= cd_offset)
            .ok_or_else(|| PackageError::Zip("local file header filename out of bounds".into()))?;
        if &bytes[lh_name_start..lh_name_end] != cd_name {
            return Err(PackageError::UnsafeArchiveEntry {
                path: String::from_utf8_lossy(cd_name).into_owned(),
                reason:
                    "local header filename differs from central directory (Trojan-Zip rejected)"
                        .to_string(),
            });
        }

        pos = name_end
            .checked_add(extra_len)
            .and_then(|v| v.checked_add(comment_len))
            .filter(|&e| e <= cd_end)
            .ok_or_else(|| PackageError::Zip("central directory entry overflows bounds".into()))?;
    }
    if pos != cd_end {
        return Err(PackageError::Zip(
            "trailing unparsed bytes inside central directory".to_string(),
        ));
    }
    Ok(())
}
