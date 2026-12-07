//! `fabushi.app/v1` manifest types, strict validation, SemVer / Host-API compatibility,
//! SSRF/network host validation, capability negotiation, and Permission Diff Gate.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;
use std::net::IpAddr;

use reqwest::Url;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use thiserror::Error;

/// Canonical manifest schema identifier.
pub const FABUSHI_APP_SCHEMA_V1: &str = "fabushi.app/v1";

/// Canonical Host Bridge JSON-RPC protocol identifier.
pub const FABUSHI_HOST_PROTOCOL_V1: &str = "fabushi.host.v1";

/// Current Host API SemVer supported by Fabushi iOS host.
pub const FABUSHI_HOST_API_VERSION: &str = "1.0.0";

/// Canonical MIME type for `.fapp` archives.
pub const FABUSHI_FAPP_MIME_TYPE: &str = "application/vnd.fabushi.app+zip";

/// Canonical custom URI scheme for verified offline `.fapp` asset serving.
pub const FABUSHI_APP_URI_SCHEME: &str = "fabushi-app";

/// Canonical deny-by-default capability identifiers recognized by `fabushi.app/v1`.
pub const CANONICAL_APP_CAPABILITIES: &[&str] = &[
    "identity.read",
    "theme.read",
    "ui.toast",
    "ui.modal",
    "ui.chrome",
    "ui.haptics",
    "ui.openExternal",
    "storage.local",
    "storage.sync",
    "vault.secrets",
    "net.fetch",
    "chat.readContext",
    "chat.sendCard",
    "chat.sendMessage",
    "ai.tools",
    "ai.invoke",
    "workflow.trigger",
    "clipboard.read",
    "clipboard.write",
    "media.camera",
    "media.microphone",
    "device.location",
    "payments",
];

/// High-risk capabilities requiring value-bound single-use approval on sensitive invocations.
pub const HIGH_RISK_CAPABILITIES: &[&str] = &[
    "payments",
    "chat.sendMessage",
    "workflow.trigger",
    "ui.openExternal",
];

fn default_schema_v1() -> String {
    FABUSHI_APP_SCHEMA_V1.to_string()
}

fn default_host_api_v1() -> String {
    FABUSHI_HOST_API_VERSION.to_string()
}

/// Errors produced when validating manifests, versions, or capability negotiation.
#[derive(Debug, Error, PartialEq, Eq)]
pub enum ManifestError {
    #[error("unsupported manifest schema `{found}` (expected `{expected}`)")]
    UnsupportedSchema { found: String, expected: String },
    #[error("invalid app id `{id}`: must be reverse-DNS `^[a-z][a-z0-9-]*(\\.[a-z0-9][a-z0-9-]*)+$` (3..=96 chars)")]
    InvalidAppId { id: String },
    #[error("invalid app slug `{slug}`: must match `^[a-z0-9][a-z0-9-]{{0,63}}$`")]
    InvalidSlug { slug: String },
    #[error("manifest field `{field}` cannot be empty")]
    EmptyField { field: &'static str },
    #[error("invalid SemVer `{value}` in field `{field}`")]
    InvalidSemVer { field: &'static str, value: String },
    #[error("minHostApi `{min}` exceeds targetHostApi `{target}`")]
    HostApiRangeInvalid { min: String, target: String },
    #[error("host API `{host}` does not satisfy app minHostApi `{required}`")]
    IncompatibleHostApi { required: String, host: String },
    #[error("manifest declares no supported platforms")]
    EmptyPlatforms,
    #[error("app does not support platform `{platform}`")]
    UnsupportedPlatform { platform: String },
    #[error("unknown or disallowed capability `{capability}`")]
    UnknownCapability { capability: String },
    #[error("duplicate capability `{capability}` declared in manifest")]
    DuplicateCapability { capability: String },
    #[error("missing required capability `{capability}` (host_supported={host_supported}, user_granted={user_granted})")]
    MissingRequiredCapability {
        capability: String,
        host_supported: bool,
        user_granted: bool,
    },
    #[error("disallowed network host `{host}`: {reason}")]
    InvalidNetworkHost { host: String, reason: String },
    #[error("unsafe relative path `{path}` in field `{field}`: {reason}")]
    UnsafeRelativePath {
        field: String,
        path: String,
        reason: String,
    },
    #[error("invalid fallbackWebUrl `{url}`: {reason}")]
    InvalidFallbackUrl { url: String, reason: String },
    #[error("invalid contribution in `{field}`: {reason}")]
    InvalidContribution { field: String, reason: String },
}

/// Parsed SemVer (`major.minor.patch[-prerelease][+build]`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SemVer {
    pub major: u64,
    pub minor: u64,
    pub patch: u64,
    pub prerelease: Option<String>,
    pub build: Option<String>,
}

impl SemVer {
    pub fn parse(raw: &str) -> Option<Self> {
        let trimmed = raw.trim();
        if trimmed.is_empty() || trimmed.len() > 128 {
            return None;
        }
        let (without_build, build) = match trimmed.split_once('+') {
            Some((left, b)) => {
                if b.is_empty()
                    || !b
                        .bytes()
                        .all(|c| c.is_ascii_alphanumeric() || c == b'.' || c == b'-')
                {
                    return None;
                }
                (left, Some(b.to_string()))
            }
            None => (trimmed, None),
        };
        let (core, prerelease) = match without_build.split_once('-') {
            Some((left, pre)) => {
                if pre.is_empty()
                    || pre.split('.').any(|seg| {
                        seg.is_empty()
                            || !seg
                                .bytes()
                                .all(|c| c.is_ascii_alphanumeric() || c == b'-')
                    })
                {
                    return None;
                }
                (left, Some(pre.to_string()))
            }
            None => (without_build, None),
        };
        let mut parts = core.split('.');
        let major_s = parts.next()?;
        let minor_s = parts.next()?;
        let patch_s = parts.next()?;
        if parts.next().is_some() {
            return None;
        }
        let parse_num = |s: &str| -> Option<u64> {
            if s.is_empty() || (s.len() > 1 && s.starts_with('0')) {
                return None;
            }
            if !s.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            s.parse::<u64>().ok()
        };
        Some(Self {
            major: parse_num(major_s)?,
            minor: parse_num(minor_s)?,
            patch: parse_num(patch_s)?,
            prerelease,
            build,
        })
    }
}

impl Ord for SemVer {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        (self.major, self.minor, self.patch)
            .cmp(&(other.major, other.minor, other.patch))
            .then_with(|| match (&self.prerelease, &other.prerelease) {
                (None, None) => std::cmp::Ordering::Equal,
                (None, Some(_)) => std::cmp::Ordering::Greater,
                (Some(_), None) => std::cmp::Ordering::Less,
                (Some(a), Some(b)) => a.cmp(b),
            })
    }
}

impl PartialOrd for SemVer {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}

impl fmt::Display for SemVer {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}.{}.{}", self.major, self.minor, self.patch)?;
        if let Some(pre) = &self.prerelease {
            write!(f, "-{pre}")?;
        }
        if let Some(build) = &self.build {
            write!(f, "+{build}")?;
        }
        Ok(())
    }
}

/// Trust tier declared and verified for a `.fapp` package.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum AppTrustTier {
    #[default]
    LocalDev,
    Community,
    Verified,
    Official,
}

impl AppTrustTier {
    pub fn trust_rank(self) -> u8 {
        match self {
            Self::LocalDev => 0,
            Self::Community => 1,
            Self::Verified => 2,
            Self::Official => 3,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::LocalDev => "localDev",
            Self::Community => "community",
            Self::Verified => "verified",
            Self::Official => "official",
        }
    }
}

/// Supported host platforms.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AppPlatform {
    Desktop,
    Ios,
    Android,
    Web,
    Extension,
}

impl AppPlatform {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Desktop => "desktop",
            Self::Ios => "ios",
            Self::Android => "android",
            Self::Web => "web",
            Self::Extension => "extension",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "desktop" => Some(Self::Desktop),
            "ios" => Some(Self::Ios),
            "android" => Some(Self::Android),
            "web" => Some(Self::Web),
            "extension" => Some(Self::Extension),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AppAuthorSpec {
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub public_key_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AppLocalizedStrings {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AppEntrypointsSpec {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub logic_wasm: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ui_schema: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub web_dir: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub web_index: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fallback_web_url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AppCapabilitiesSpec {
    #[serde(default)]
    pub required: Vec<String>,
    #[serde(default)]
    pub optional: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AppNetworkPolicy {
    #[serde(default)]
    pub allow_hosts: Vec<String>,
    #[serde(default)]
    pub allow_subdomains: bool,
    #[serde(default)]
    pub allow_localhost: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct NavRailContribution {
    pub id: String,
    pub title: String,
    pub icon: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub order: Option<i32>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct SlashCommandContribution {
    pub command: String,
    pub description: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub args_hint: Option<String>,
    pub handler: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct MessageCardContribution {
    pub card_type: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub schema_path: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct ContextInspectorContribution {
    pub id: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub schema_path: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct FloatingPipContribution {
    #[serde(default)]
    pub enabled: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_width: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_height: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AiToolContribution {
    pub name: String,
    pub description: String,
    #[serde(default)]
    pub input_schema: Value,
    #[serde(default)]
    pub output_schema: Value,
    #[serde(default)]
    pub risk_level: String,
    #[serde(default)]
    pub requires_approval: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct SkillContribution {
    pub slug: String,
    pub path: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct WorkflowContribution {
    pub id: String,
    pub path: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct HookContribution {
    pub event: String,
    pub handler: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AppContributions {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub nav_rail: Vec<NavRailContribution>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub slash_commands: Vec<SlashCommandContribution>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub message_cards: Vec<MessageCardContribution>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub context_inspector: Vec<ContextInspectorContribution>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub floating_pip: Option<FloatingPipContribution>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub ai_tools: Vec<AiToolContribution>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub skills: Vec<SkillContribution>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub workflows: Vec<WorkflowContribution>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub hooks: Vec<HookContribution>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AppCompatSpec {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bot_username: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub short_name: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub peer_types: Vec<String>,
}

/// Wire-identical `fabushi.app/v1` manifest parsed and validated by the offline `.fapp` kernel.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FabushiAppManifestV1 {
    #[serde(default = "default_schema_v1")]
    pub schema: String,
    pub id: String,
    pub slug: String,
    pub name: String,
    pub version: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub author: AppAuthorSpec,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub license: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub icon: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub icon_emoji: Option<String>,
    #[serde(default)]
    pub category: String,
    #[serde(default)]
    pub trust_tier: AppTrustTier,
    #[serde(default = "default_host_api_v1")]
    pub min_host_api: String,
    #[serde(default = "default_host_api_v1")]
    pub target_host_api: String,
    #[serde(default)]
    pub platforms: Vec<AppPlatform>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub i18n: BTreeMap<String, AppLocalizedStrings>,
    #[serde(default)]
    pub entry: AppEntrypointsSpec,
    #[serde(default)]
    pub capabilities: AppCapabilitiesSpec,
    #[serde(default)]
    pub network: AppNetworkPolicy,
    #[serde(default)]
    pub contributions: AppContributions,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub compat: Option<AppCompatSpec>,
}

impl Default for FabushiAppManifestV1 {
    fn default() -> Self {
        Self {
            schema: FABUSHI_APP_SCHEMA_V1.to_string(),
            id: String::new(),
            slug: String::new(),
            name: String::new(),
            version: "0.1.0".to_string(),
            description: String::new(),
            author: AppAuthorSpec::default(),
            license: None,
            icon: None,
            icon_emoji: None,
            category: "productivity".to_string(),
            trust_tier: AppTrustTier::LocalDev,
            min_host_api: FABUSHI_HOST_API_VERSION.to_string(),
            target_host_api: FABUSHI_HOST_API_VERSION.to_string(),
            platforms: vec![
                AppPlatform::Desktop,
                AppPlatform::Ios,
                AppPlatform::Android,
                AppPlatform::Web,
                AppPlatform::Extension,
            ],
            i18n: BTreeMap::new(),
            entry: AppEntrypointsSpec::default(),
            capabilities: AppCapabilitiesSpec::default(),
            network: AppNetworkPolicy::default(),
            contributions: AppContributions::default(),
            compat: None,
        }
    }
}

/// Cryptographic Ed25519 signature envelope stored at `signature.ed25519`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FappSignatureEnvelope {
    pub algorithm: String,
    pub key_id: String,
    pub public_key: String,
    pub signature: String,
    pub signed_target: String,
    pub signed_at: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrustTierChange {
    pub from: AppTrustTier,
    pub to: AppTrustTier,
    pub downgraded: bool,
}

/// Upgrade delta produced by the Permission Diff Gate.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PermissionDiffReport {
    pub app_id: String,
    pub from_version: String,
    pub to_version: String,
    #[serde(default)]
    pub added_required: Vec<String>,
    #[serde(default)]
    pub added_optional: Vec<String>,
    #[serde(default)]
    pub removed_capabilities: Vec<String>,
    #[serde(default)]
    pub added_hosts: Vec<String>,
    #[serde(default)]
    pub removed_hosts: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trust_tier_changed: Option<TrustTierChange>,
    pub requires_user_approval: bool,
}

/// Result of negotiating manifest capabilities against host support and user grants.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NegotiatedCapabilities {
    pub app_id: String,
    pub platform: AppPlatform,
    pub host_api_version: String,
    pub granted: BTreeSet<String>,
    pub degraded_optional: BTreeSet<String>,
    pub unsupported_by_host: BTreeSet<String>,
}

// ============================================================================
// Pure-Rust Path, SSRF & Manifest Validators
// ============================================================================

/// Returns `true` iff `stem` matches a reserved Windows DOS device name (`CON`, `NUL`, `COM1`, `LPT1`, etc.).
pub fn is_windows_device_name(stem: &str) -> bool {
    let upper = stem.trim().to_ascii_uppercase();
    if matches!(upper.as_str(), "CON" | "PRN" | "AUX" | "NUL") {
        return true;
    }
    if let Some(rest) = upper.strip_prefix("COM").or_else(|| upper.strip_prefix("LPT")) {
        if rest.len() == 1 && matches!(rest.as_bytes()[0], b'1'..=b'9') {
            return true;
        }
    }
    false
}

/// Returns `true` iff `ip` is a non-public address (loopback, private, link-local, CGNAT, multicast, unspecified).
pub fn is_non_public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            let oct = v4.octets();
            v4.is_private()
                || v4.is_loopback()
                || v4.is_link_local()
                || v4.is_broadcast()
                || v4.is_documentation()
                || v4.is_unspecified()
                || v4.is_multicast()
                || oct[0] == 0
                || (oct[0] == 100 && (oct[1] & 0b1100_0000) == 64) // 100.64.0.0/10 CGNAT
                || (oct[0] == 198 && (oct[1] == 18 || oct[1] == 19)) // 198.18.0.0/15 benchmark
                || oct[0] >= 240
        }
        IpAddr::V6(v6) => {
            if let Some(mapped) = v6.to_ipv4_mapped() {
                return is_non_public_ip(IpAddr::V4(mapped));
            }
            let seg0 = v6.segments()[0];
            v6.is_loopback()
                || v6.is_unspecified()
                || v6.is_multicast()
                || (seg0 & 0xfe00) == 0xfc00 // Unique local fc00::/7
                || (seg0 & 0xffc0) == 0xfe80 // Link-local fe80::/10
                || (seg0 & 0xffc0) == 0xfec0 // Site-local fec0::/10
        }
    }
}

/// Fail-closed public HTTP(S) URL validator guarding against SSRF, embedded credentials,
/// private/loopback IPs, and non-public local domains.
pub fn is_public_http_url(raw: &str) -> bool {
    let trimmed = raw.trim();
    if trimmed.is_empty()
        || trimmed
            .chars()
            .any(|c| c.is_whitespace() || c.is_control())
    {
        return false;
    }
    let Ok(parsed) = Url::parse(trimmed) else {
        return false;
    };
    if !matches!(parsed.scheme(), "http" | "https") {
        return false;
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return false;
    }
    let Some(host) = parsed.host_str() else {
        return false;
    };
    let lower = host.trim().trim_end_matches('.').to_ascii_lowercase();
    if lower.is_empty()
        || lower == "localhost"
        || lower.ends_with(".localhost")
        || lower.ends_with(".local")
        || lower.ends_with(".internal")
        || lower.ends_with(".home.arpa")
    {
        return false;
    }
    let unbracketed = lower
        .strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(&lower);
    if let Ok(ip) = unbracketed.parse::<IpAddr>() {
        return !is_non_public_ip(ip);
    }
    // Reject single-label intranet hostnames and invalid labels.
    if !lower.contains('.') {
        return false;
    }
    for label in lower.split('.') {
        if label.is_empty()
            || label.len() > 63
            || label.starts_with('-')
            || label.ends_with('-')
            || !label
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        {
            return false;
        }
    }
    true
}

/// Returns `true` iff `id` matches reverse-DNS `^[a-z][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)+$` (3..=96 chars).
pub fn is_valid_app_id(id: &str) -> bool {
    if id.len() < 3 || id.len() > 96 || id.contains("..") {
        return false;
    }
    let segments: Vec<&str> = id.split('.').collect();
    if segments.len() < 2 {
        return false;
    }
    for (idx, seg) in segments.iter().enumerate() {
        if seg.is_empty() || seg.starts_with('-') || seg.ends_with('-') {
            return false;
        }
        let first = seg.as_bytes()[0];
        if idx == 0 {
            if !first.is_ascii_lowercase() {
                return false;
            }
        } else if !(first.is_ascii_lowercase() || first.is_ascii_digit()) {
            return false;
        }
        if !seg
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        {
            return false;
        }
    }
    true
}

/// Returns `true` iff `slug` matches `^[a-z0-9][a-z0-9-]{0,63}$`.
pub fn is_valid_app_slug(slug: &str) -> bool {
    if slug.is_empty() || slug.len() > 64 || slug.ends_with('-') || slug.contains("--") {
        return false;
    }
    let first = slug.as_bytes()[0];
    if !(first.is_ascii_lowercase() || first.is_ascii_digit()) {
        return false;
    }
    slug.bytes()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

/// Validates a safe POSIX relative path inside a `.fapp` archive.
pub fn validate_safe_archive_rel_path(path: &str) -> Result<String, String> {
    if path.is_empty() {
        return Err("path is empty".to_string());
    }
    if path.contains('\0') || path.bytes().any(|b| b < 0x20 || b == 0x7F) {
        return Err("path contains NUL or control character".to_string());
    }
    if path.starts_with('/') || path.contains('\\') {
        return Err("path must be a POSIX relative path without leading `/` or `\\`".to_string());
    }
    let bytes = path.as_bytes();
    if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
        return Err("path must not contain a drive prefix".to_string());
    }
    let mut clean_segments = Vec::new();
    for seg in path.split('/') {
        if seg.is_empty() || seg == "." || seg == ".." {
            return Err(format!("invalid path segment `{seg}`"));
        }
        if is_windows_device_name(seg.split('.').next().unwrap_or(seg)) {
            return Err(format!("reserved device name `{seg}`"));
        }
        clean_segments.push(seg);
    }
    Ok(clean_segments.join("/"))
}

/// Checks whether `host` is permitted by `policy` (exact match, or dot-boundary subdomain when enabled).
pub fn is_host_allowed_by_policy(host: &str, policy: &AppNetworkPolicy) -> bool {
    let target = host.trim().to_ascii_lowercase();
    if target.is_empty() {
        return false;
    }
    for raw_allowed in &policy.allow_hosts {
        let allowed = raw_allowed.trim().to_ascii_lowercase();
        if allowed.is_empty() {
            continue;
        }
        if target == allowed {
            return true;
        }
        if policy.allow_subdomains && target.ends_with(&format!(".{allowed}")) {
            return true;
        }
    }
    false
}

/// Validates a single network host entry against SSRF, wildcards, schemes, and private IPs.
pub fn validate_network_host(
    raw_host: &str,
    allow_localhost: bool,
    trust_tier: AppTrustTier,
) -> Result<String, ManifestError> {
    let host = raw_host.trim().to_ascii_lowercase();
    if host.is_empty() {
        return Err(ManifestError::InvalidNetworkHost {
            host: raw_host.to_string(),
            reason: "host cannot be empty".to_string(),
        });
    }
    if host.contains('*')
        || host.contains('/')
        || host.contains('@')
        || host.contains("://")
        || host.chars().any(|c| c.is_whitespace() || c.is_control())
    {
        return Err(ManifestError::InvalidNetworkHost {
            host: raw_host.to_string(),
            reason: "wildcards, schemes, paths, credentials, and whitespace are forbidden"
                .to_string(),
        });
    }
    if host == "localhost" || host == "127.0.0.1" || host == "[::1]" || host == "::1" {
        if allow_localhost && trust_tier == AppTrustTier::LocalDev {
            return Ok(host);
        }
        return Err(ManifestError::InvalidNetworkHost {
            host: raw_host.to_string(),
            reason: "localhost is only permitted for localDev apps with allowLocalhost=true"
                .to_string(),
        });
    }
    let probe_url = format!("https://{host}/");
    if !is_public_http_url(&probe_url) {
        return Err(ManifestError::InvalidNetworkHost {
            host: raw_host.to_string(),
            reason: "host rejected by public network guard (SSRF/private/invalid)".to_string(),
        });
    }
    Ok(host)
}

/// Strictly validates a [`FabushiAppManifestV1`] before installation or packaging.
pub fn validate_manifest(manifest: &FabushiAppManifestV1) -> Result<(), ManifestError> {
    if manifest.schema != FABUSHI_APP_SCHEMA_V1 {
        return Err(ManifestError::UnsupportedSchema {
            found: manifest.schema.clone(),
            expected: FABUSHI_APP_SCHEMA_V1.to_string(),
        });
    }
    if !is_valid_app_id(&manifest.id) {
        return Err(ManifestError::InvalidAppId {
            id: manifest.id.clone(),
        });
    }
    if !is_valid_app_slug(&manifest.slug) {
        return Err(ManifestError::InvalidSlug {
            slug: manifest.slug.clone(),
        });
    }
    if manifest.name.trim().is_empty() {
        return Err(ManifestError::EmptyField { field: "name" });
    }
    if manifest.author.name.trim().is_empty() {
        return Err(ManifestError::EmptyField {
            field: "author.name",
        });
    }
    SemVer::parse(&manifest.version).ok_or_else(|| ManifestError::InvalidSemVer {
        field: "version",
        value: manifest.version.clone(),
    })?;
    let min_api = SemVer::parse(&manifest.min_host_api).ok_or_else(|| {
        ManifestError::InvalidSemVer {
            field: "minHostApi",
            value: manifest.min_host_api.clone(),
        }
    })?;
    let target_api = SemVer::parse(&manifest.target_host_api).ok_or_else(|| {
        ManifestError::InvalidSemVer {
            field: "targetHostApi",
            value: manifest.target_host_api.clone(),
        }
    })?;
    if min_api > target_api {
        return Err(ManifestError::HostApiRangeInvalid {
            min: manifest.min_host_api.clone(),
            target: manifest.target_host_api.clone(),
        });
    }
    if manifest.platforms.is_empty() {
        return Err(ManifestError::EmptyPlatforms);
    }

    let mut seen_caps = BTreeSet::new();
    for cap in manifest
        .capabilities
        .required
        .iter()
        .chain(manifest.capabilities.optional.iter())
    {
        if !CANONICAL_APP_CAPABILITIES.contains(&cap.as_str()) {
            return Err(ManifestError::UnknownCapability {
                capability: cap.clone(),
            });
        }
        if !seen_caps.insert(cap.as_str()) {
            return Err(ManifestError::DuplicateCapability {
                capability: cap.clone(),
            });
        }
    }

    if manifest.network.allow_localhost && manifest.trust_tier != AppTrustTier::LocalDev {
        return Err(ManifestError::InvalidNetworkHost {
            host: "localhost".to_string(),
            reason: "allowLocalhost is strictly restricted to localDev packages".to_string(),
        });
    }
    for host in &manifest.network.allow_hosts {
        validate_network_host(host, manifest.network.allow_localhost, manifest.trust_tier)?;
    }

    for (field, opt_path) in [
        ("entry.logicWasm", &manifest.entry.logic_wasm),
        ("entry.uiSchema", &manifest.entry.ui_schema),
        ("entry.webDir", &manifest.entry.web_dir),
        ("entry.webIndex", &manifest.entry.web_index),
        ("icon", &manifest.icon),
    ] {
        if let Some(p) = opt_path {
            validate_safe_archive_rel_path(p).map_err(|reason| {
                ManifestError::UnsafeRelativePath {
                    field: field.to_string(),
                    path: p.clone(),
                    reason,
                }
            })?;
        }
    }
    if let Some(url) = &manifest.entry.fallback_web_url {
        let trimmed = url.trim();
        let https_ok = trimmed.starts_with("https://")
            || (manifest.trust_tier == AppTrustTier::LocalDev && trimmed.starts_with("http://"));
        if !https_ok || !is_public_http_url(trimmed) {
            return Err(ManifestError::InvalidFallbackUrl {
                url: url.clone(),
                reason: "must be a public HTTPS URL without embedded credentials".to_string(),
            });
        }
    }

    for cmd in &manifest.contributions.slash_commands {
        let c = cmd.command.trim();
        let body = c.strip_prefix('/').unwrap_or(c);
        if body.is_empty()
            || body.len() > 32
            || !body.as_bytes()[0].is_ascii_alphanumeric()
            || !body
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
        {
            return Err(ManifestError::InvalidContribution {
                field: "contributions.slashCommands".to_string(),
                reason: format!("invalid slash command `{}`", cmd.command),
            });
        }
        if cmd.handler.trim().is_empty() {
            return Err(ManifestError::InvalidContribution {
                field: "contributions.slashCommands".to_string(),
                reason: format!("command `{}` missing handler", cmd.command),
            });
        }
    }
    for tool in &manifest.contributions.ai_tools {
        if tool.name.trim().is_empty()
            || !tool
                .name
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-' || b == b'.')
        {
            return Err(ManifestError::InvalidContribution {
                field: "contributions.aiTools".to_string(),
                reason: format!("invalid AI tool name `{}`", tool.name),
            });
        }
        if !tool.input_schema.is_null() && !tool.input_schema.is_object() {
            return Err(ManifestError::InvalidContribution {
                field: "contributions.aiTools".to_string(),
                reason: format!("AI tool `{}` inputSchema must be a JSON object", tool.name),
            });
        }
    }
    for skill in &manifest.contributions.skills {
        validate_safe_archive_rel_path(&skill.path).map_err(|reason| {
            ManifestError::UnsafeRelativePath {
                field: format!("contributions.skills[{}].path", skill.slug),
                path: skill.path.clone(),
                reason,
            }
        })?;
    }
    for wf in &manifest.contributions.workflows {
        if wf.id.trim().is_empty() {
            return Err(ManifestError::InvalidContribution {
                field: "contributions.workflows".to_string(),
                reason: "workflow id cannot be empty".to_string(),
            });
        }
        validate_safe_archive_rel_path(&wf.path).map_err(|reason| {
            ManifestError::UnsafeRelativePath {
                field: format!("contributions.workflows[{}].path", wf.id),
                path: wf.path.clone(),
                reason,
            }
        })?;
    }
    Ok(())
}

/// Verifies that `host_api_version` satisfies `manifest.min_host_api` (same major version and `host >= min`).
pub fn check_host_api_compatibility(
    manifest: &FabushiAppManifestV1,
    host_api_version: &str,
) -> Result<(), ManifestError> {
    let required = SemVer::parse(&manifest.min_host_api).ok_or_else(|| {
        ManifestError::InvalidSemVer {
            field: "minHostApi",
            value: manifest.min_host_api.clone(),
        }
    })?;
    let host = SemVer::parse(host_api_version).ok_or_else(|| ManifestError::InvalidSemVer {
        field: "hostApi",
        value: host_api_version.to_string(),
    })?;
    if host.major != required.major || host < required {
        return Err(ManifestError::IncompatibleHostApi {
            required: manifest.min_host_api.clone(),
            host: host_api_version.to_string(),
        });
    }
    Ok(())
}

/// Negotiates runtime capabilities given host support and user grants (fail-closed on missing required).
pub fn negotiate_capabilities(
    manifest: &FabushiAppManifestV1,
    platform: AppPlatform,
    host_api_version: &str,
    host_supported: &BTreeSet<String>,
    user_granted: &BTreeSet<String>,
) -> Result<NegotiatedCapabilities, ManifestError> {
    validate_manifest(manifest)?;
    check_host_api_compatibility(manifest, host_api_version)?;
    if !manifest.platforms.contains(&platform) {
        return Err(ManifestError::UnsupportedPlatform {
            platform: platform.as_str().to_string(),
        });
    }

    let mut granted = BTreeSet::new();
    let mut degraded_optional = BTreeSet::new();
    let mut unsupported_by_host = BTreeSet::new();

    for cap in &manifest.capabilities.required {
        let supported = host_supported.contains(cap);
        let allowed = user_granted.contains(cap);
        if !supported || !allowed {
            return Err(ManifestError::MissingRequiredCapability {
                capability: cap.clone(),
                host_supported: supported,
                user_granted: allowed,
            });
        }
        granted.insert(cap.clone());
    }

    for cap in &manifest.capabilities.optional {
        let supported = host_supported.contains(cap);
        let allowed = user_granted.contains(cap);
        if supported && allowed {
            granted.insert(cap.clone());
        } else {
            degraded_optional.insert(cap.clone());
            if !supported {
                unsupported_by_host.insert(cap.clone());
            }
        }
    }

    Ok(NegotiatedCapabilities {
        app_id: manifest.id.clone(),
        platform,
        host_api_version: host_api_version.to_string(),
        granted,
        degraded_optional,
        unsupported_by_host,
    })
}

/// Computes the Permission Diff Gate report between `previous` and `next` manifest versions.
pub fn compute_permission_diff(
    previous: &FabushiAppManifestV1,
    next: &FabushiAppManifestV1,
) -> PermissionDiffReport {
    let old_req: BTreeSet<&str> = previous
        .capabilities
        .required
        .iter()
        .map(String::as_str)
        .collect();
    let old_opt: BTreeSet<&str> = previous
        .capabilities
        .optional
        .iter()
        .map(String::as_str)
        .collect();
    let old_all: BTreeSet<&str> = old_req.union(&old_opt).copied().collect();

    let new_req: BTreeSet<&str> = next
        .capabilities
        .required
        .iter()
        .map(String::as_str)
        .collect();
    let new_opt: BTreeSet<&str> = next
        .capabilities
        .optional
        .iter()
        .map(String::as_str)
        .collect();
    let new_all: BTreeSet<&str> = new_req.union(&new_opt).copied().collect();

    let added_required: Vec<String> = new_req
        .difference(&old_req)
        .map(|s| (*s).to_string())
        .collect();
    let added_optional: Vec<String> = new_opt
        .difference(&old_all)
        .map(|s| (*s).to_string())
        .collect();
    let removed_capabilities: Vec<String> = old_all
        .difference(&new_all)
        .map(|s| (*s).to_string())
        .collect();

    let old_hosts: BTreeSet<String> = previous
        .network
        .allow_hosts
        .iter()
        .map(|h| h.trim().to_ascii_lowercase())
        .filter(|h| !h.is_empty())
        .collect();
    let new_hosts: BTreeSet<String> = next
        .network
        .allow_hosts
        .iter()
        .map(|h| h.trim().to_ascii_lowercase())
        .filter(|h| !h.is_empty())
        .collect();

    let mut added_hosts_set: BTreeSet<String> = new_hosts.difference(&old_hosts).cloned().collect();
    let removed_hosts: Vec<String> = old_hosts.difference(&new_hosts).cloned().collect();

    let trust_tier_changed = if previous.trust_tier != next.trust_tier {
        Some(TrustTierChange {
            from: previous.trust_tier,
            to: next.trust_tier,
            downgraded: next.trust_tier.trust_rank() < previous.trust_tier.trust_rank(),
        })
    } else {
        None
    };

    let subdomain_widened = next.network.allow_subdomains && !previous.network.allow_subdomains;
    let localhost_widened = next.network.allow_localhost && !previous.network.allow_localhost;
    if subdomain_widened {
        for host in &new_hosts {
            added_hosts_set.insert(format!("*.{host}"));
        }
    }
    if localhost_widened {
        added_hosts_set.insert("localhost".to_string());
    }
    let added_hosts: Vec<String> = added_hosts_set.into_iter().collect();
    let trust_downgraded = trust_tier_changed.as_ref().is_some_and(|c| c.downgraded);

    let requires_user_approval = !added_required.is_empty()
        || !added_optional.is_empty()
        || !added_hosts.is_empty()
        || subdomain_widened
        || localhost_widened
        || trust_downgraded;

    PermissionDiffReport {
        app_id: next.id.clone(),
        from_version: previous.version.clone(),
        to_version: next.version.clone(),
        added_required,
        added_optional,
        removed_capabilities,
        added_hosts,
        removed_hosts,
        trust_tier_changed,
        requires_user_approval,
    }
}

/// Returns the default full set of host capabilities supported by the mobile/desktop harness.
pub fn default_host_capabilities(platform: AppPlatform) -> BTreeSet<String> {
    let mut caps: BTreeSet<String> = CANONICAL_APP_CAPABILITIES
        .iter()
        .map(|s| (*s).to_string())
        .collect();
    if matches!(platform, AppPlatform::Web | AppPlatform::Extension) {
        caps.remove("ui.haptics");
        caps.remove("vault.secrets");
    }
    caps
}
