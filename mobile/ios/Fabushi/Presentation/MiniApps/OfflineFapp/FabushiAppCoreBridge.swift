import Combine
import Foundation
import os

// MARK: - Canonical Wire DTOs (aligned 1:1 with `source/host/src/fapp_runtime/`)

/// Verified offline asset returned by Rust Core `fapp.resolveAsset`.
public struct FabushiMobileAssetPayload: Sendable, Equatable {
    public let bytes: Data
    public let mimeType: String
    public let cspHeader: String
    public let sha256: String

    public init(bytes: Data, mimeType: String, cspHeader: String, sha256: String) {
        self.bytes = bytes
        self.mimeType = mimeType
        self.cspHeader = cspHeader
        self.sha256 = sha256
    }
}

public struct FabushiTrustTierChange: Codable, Sendable, Equatable {
    public let from: String
    public let to: String
    public let downgraded: Bool

    public init(from: String, to: String, downgraded: Bool) {
        self.from = from
        self.to = to
        self.downgraded = downgraded
    }
}

/// Permission Diff Gate report returned on `.fapp` upgrades (`PermissionDiffReport`).
public struct FabushiPermissionDiffReport: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(appId):\(fromVersion)->\(toVersion)" }
    public let appId: String
    public let fromVersion: String
    public let toVersion: String
    public let addedRequired: [String]
    public let addedOptional: [String]
    public let removedCapabilities: [String]
    public let addedHosts: [String]
    public let removedHosts: [String]
    public let trustTierChanged: FabushiTrustTierChange?
    public let requiresUserApproval: Bool

    public init(
        appId: String,
        fromVersion: String,
        toVersion: String,
        addedRequired: [String] = [],
        addedOptional: [String] = [],
        removedCapabilities: [String] = [],
        addedHosts: [String] = [],
        removedHosts: [String] = [],
        trustTierChanged: FabushiTrustTierChange? = nil,
        requiresUserApproval: Bool
    ) {
        self.appId = appId
        self.fromVersion = fromVersion
        self.toVersion = toVersion
        self.addedRequired = addedRequired
        self.addedOptional = addedOptional
        self.removedCapabilities = removedCapabilities
        self.addedHosts = addedHosts
        self.removedHosts = removedHosts
        self.trustTierChanged = trustTierChanged
        self.requiresUserApproval = requiresUserApproval
    }
}

/// Matches Rust `fapp_runtime::CrashDecision` (`camelCase` JSON).
public struct FabushiCrashDecision: Codable, Sendable, Equatable {
    public let appId: String
    public let crashCountInWindow: Int
    public let threshold: Int
    public let quarantined: Bool
    public let status: String
    public let canRollback: Bool
    public let reason: String

    public init(
        appId: String,
        crashCountInWindow: Int,
        threshold: Int,
        quarantined: Bool,
        status: String,
        canRollback: Bool,
        reason: String
    ) {
        self.appId = appId
        self.crashCountInWindow = crashCountInWindow
        self.threshold = threshold
        self.quarantined = quarantined
        self.status = status
        self.canRollback = canRollback
        self.reason = reason
    }
}

/// Entrypoint metadata decoded from an installed `.fapp` manifest.
public struct FabushiInstalledAppEntrypoints: Codable, Sendable, Equatable {
    public let logicWasm: String?
    public let uiSchema: String?
    public let webDir: String?
    public let webIndex: String?
    public let fallbackWebUrl: String?

    public init(
        logicWasm: String? = nil,
        uiSchema: String? = nil,
        webDir: String? = nil,
        webIndex: String? = nil,
        fallbackWebUrl: String? = nil
    ) {
        self.logicWasm = logicWasm
        self.uiSchema = uiSchema
        self.webDir = webDir
        self.webIndex = webIndex
        self.fallbackWebUrl = fallbackWebUrl
    }
}

/// Subset of `FabushiAppManifestV1` attached to an installed app record for host rendering.
public struct FabushiInstalledAppManifestSummary: Codable, Sendable, Equatable {
    public let description: String?
    public let iconEmoji: String?
    public let category: String?
    public let entry: FabushiInstalledAppEntrypoints?

    public init(
        description: String? = nil,
        iconEmoji: String? = nil,
        category: String? = nil,
        entry: FabushiInstalledAppEntrypoints? = nil
    ) {
        self.description = description
        self.iconEmoji = iconEmoji
        self.category = category
        self.entry = entry
    }
}

/// Matches Rust `fapp_runtime::InstalledAppRecord` (`camelCase` JSON).
public struct FabushiInstalledAppRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String { appId }
    public let appId: String
    public let slug: String
    public let name: String
    public let version: String
    public let previousVersion: String?
    public let activeSlot: String
    public let previousSlot: String?
    public let packageSha256: String
    public let trustTier: String
    public let status: String
    public let quarantineReason: String?
    public let grantedCapabilities: [String]
    public let manifest: FabushiInstalledAppManifestSummary?

    public var isQuarantined: Bool {
        status == "quarantined" || status == "safeDisabled"
    }

    public var hasDeclarativeUi: Bool {
        guard let path = manifest?.entry?.uiSchema else { return false }
        return !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var webEntryPath: String? {
        guard let path = manifest?.entry?.webIndex else { return nil }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public init(
        appId: String,
        slug: String = "",
        name: String,
        version: String,
        previousVersion: String? = nil,
        activeSlot: String,
        previousSlot: String? = nil,
        packageSha256: String = "",
        trustTier: String,
        status: String = "active",
        quarantineReason: String? = nil,
        grantedCapabilities: [String] = [],
        manifest: FabushiInstalledAppManifestSummary? = nil
    ) {
        self.appId = appId
        self.slug = slug
        self.name = name
        self.version = version
        self.previousVersion = previousVersion
        self.activeSlot = activeSlot
        self.previousSlot = previousSlot
        self.packageSha256 = packageSha256
        self.trustTier = trustTier
        self.status = status
        self.quarantineReason = quarantineReason
        self.grantedCapabilities = grantedCapabilities
        self.manifest = manifest
    }
}

/// Envelope returned by `fapp.getDeclarativeUi`.
public struct FabushiDeclarativeUiEnvelope: Codable, Sendable, Equatable {
    public let appId: String
    public let version: String
    public let sha256: String
    public let schema: MiniAppUiSchema
}

/// Published version summary from `/api/v1/fabushi/apps/catalog`.
public struct FabushiFappCatalogVersionSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { version }
    public let version: String
    public let sha256: String
    public let sizeBytes: UInt64
    public let downloadUrl: String
    public let publishedAt: String
    public let minHostApi: String?
}

/// Single installable `.fapp` catalog item from `/api/v1/fabushi/apps/catalog`.
public struct FabushiFappCatalogItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let slug: String
    public let name: String
    public let version: String
    public let description: String
    public let category: String
    public let iconEmoji: String?
    public let trustTier: String
    public let platforms: [String]
    public let sha256: String
    public let downloadUrl: String
    public let installCount: UInt64
    public let versions: [FabushiFappCatalogVersionSummary]?

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case name
        case version
        case description
        case category
        case iconEmoji
        case trustTier
        case platforms
        case sha256
        case downloadUrl
        case installCount
        case versions
    }

    public init(
        id: String,
        slug: String,
        name: String,
        version: String,
        description: String = "",
        category: String = "",
        iconEmoji: String? = nil,
        trustTier: String = "community",
        platforms: [String] = ["ios"],
        sha256: String = "",
        downloadUrl: String = "",
        installCount: UInt64 = 0,
        versions: [FabushiFappCatalogVersionSummary]? = nil
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.version = version
        self.description = description
        self.category = category
        self.iconEmoji = iconEmoji
        self.trustTier = trustTier
        self.platforms = platforms
        self.sha256 = sha256
        self.downloadUrl = downloadUrl
        self.installCount = installCount
        self.versions = versions
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "0.0.0"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        iconEmoji = try c.decodeIfPresent(String.self, forKey: .iconEmoji)
        trustTier = try c.decodeIfPresent(String.self, forKey: .trustTier) ?? "community"
        platforms = try c.decodeIfPresent([String].self, forKey: .platforms) ?? []
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        downloadUrl = try c.decodeIfPresent(String.self, forKey: .downloadUrl) ?? ""
        installCount = try c.decodeIfPresent(UInt64.self, forKey: .installCount) ?? 0
        versions = try c.decodeIfPresent([FabushiFappCatalogVersionSummary].self, forKey: .versions)
    }
}

/// Catalog listing response from `GET /api/v1/fabushi/apps/catalog`.
public struct FabushiFappCatalogResponse: Codable, Sendable, Equatable {
    public let schemaVersion: Int?
    public let etag: String?
    public let items: [FabushiFappCatalogItem]

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case etag
        case items
        case apps
    }

    public init(schemaVersion: Int? = 1, etag: String? = nil, items: [FabushiFappCatalogItem]) {
        self.schemaVersion = schemaVersion
        self.etag = etag
        self.items = items
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion)
        etag = try c.decodeIfPresent(String.self, forKey: .etag)
        if let decodedItems = try c.decodeIfPresent([FabushiFappCatalogItem].self, forKey: .items) {
            items = decodedItems
        } else {
            items = try c.decodeIfPresent([FabushiFappCatalogItem].self, forKey: .apps) ?? []
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(schemaVersion, forKey: .schemaVersion)
        try c.encodeIfPresent(etag, forKey: .etag)
        try c.encode(items, forKey: .items)
    }
}

/// LWW sync delta entry for `storage.sync`.
public struct FabushiFappSyncEntry: Codable, Sendable, Equatable {
    public let key: String
    public let value: String?
    public let deleted: Bool
    public let revision: UInt64
    public let updatedAtMs: Int64
    public let deviceId: String

    public init(
        key: String,
        value: String?,
        deleted: Bool = false,
        revision: UInt64,
        updatedAtMs: Int64,
        deviceId: String
    ) {
        self.key = key
        self.value = value
        self.deleted = deleted
        self.revision = revision
        self.updatedAtMs = updatedAtMs
        self.deviceId = deviceId
    }
}

/// Incremental `storage.sync` LWW delta batch.
public struct FabushiFappSyncDeltaBatch: Codable, Sendable, Equatable {
    public let appId: String
    public let baseRevision: UInt64
    public let headRevision: UInt64
    public let entries: [FabushiFappSyncEntry]
}

/// Outcome returned by `fapp.mergeSyncDeltas`.
public struct FabushiFappSyncMergeReport: Codable, Sendable, Equatable {
    public let appId: String
    public let appliedEntries: Int
    public let skippedStaleEntries: Int
    public let newHeadRevision: UInt64
}

public enum FabushiAppCoreError: Error, LocalizedError, Equatable, Sendable {
    case invalidArgument(String)
    case permissionDiffRequired(FabushiPermissionDiffReport)
    case appNotFound(String)
    case appQuarantined(String)
    case integrityFailed(String)
    case storageError(String)
    case runtimeError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArgument(let msg):
            return "Invalid argument: \(msg)"
        case .permissionDiffRequired(let diff):
            return "Upgrade for \(diff.appId) (\(diff.fromVersion) -> \(diff.toVersion)) requires user approval."
        case .appNotFound(let msg):
            return "App or asset not found: \(msg)"
        case .appQuarantined(let msg):
            return "App quarantined by circuit breaker: \(msg)"
        case .integrityFailed(let msg):
            return "Package/asset integrity verification failed: \(msg)"
        case .storageError(let msg):
            return "Local-first storage error: \(msg)"
        case .runtimeError(let msg):
            return "Rust Core runtime error: \(msg)"
        }
    }
}

// MARK: - Canonical Mobile Core Protocol (1:1 with `IosFappCore` / `FabushiMobileAppCore`)

/// Thread-safe protocol matching the zero-JIT Rust `.fapp` runtime.
///
/// Strictly compliant with App Store Guideline 3.3.2:
/// - Zero JIT compilation or dynamic native executable downloads.
/// - Portable logic executes in the bounded Rust Core interpreter.
/// - Web UI renders inside Apple's system `WKWebView` over `fabushi-app://`.
public protocol FabushiMobileAppCoreProtocol: Sendable {
    func addTrustedPublicKey(keyId: String, publicKeyHex: String) throws
    func setAllowLocalDev(_ allow: Bool)
    func setOfflineMode(_ offline: Bool)
    func inspectPackage(fappBytes: Data) throws -> String
    func installPackage(fappBytes: Data, approvedDiff: Bool) throws -> String
    func rollbackApp(appId: String) throws -> String
    func uninstallApp(appId: String, purgeData: Bool) throws -> Bool
    func listInstalledApps() throws -> String
    func resolveAsset(appId: String, relPath: String) throws -> FabushiMobileAssetPayload
    func dispatchBridgeRpc(appId: String, requestJson: String) throws -> String
    func getDeclarativeUi(appId: String) throws -> String
    func exportSyncDeltas(appId: String, sinceRev: UInt64) throws -> String
    func mergeSyncDeltas(appId: String, batchJson: String) throws -> String
    func recordAppCrash(appId: String, reason: String) throws -> String
    func clearCrashState(appId: String) throws -> String
}

public extension FabushiMobileAppCoreProtocol {
    func clearCrashState(appId: String) throws -> String {
        try rollbackApp(appId: appId)
    }
}

// MARK: - Production C-ABI Adapter Backed Directly by `FabushiRustHostActor`

private final class SyncBridgeOutcomeBox<T: Sendable>: Sendable {
    private let lock = OSAllocatedUnfairLock<Result<T, any Error>?>(initialState: nil)

    func store(_ result: Result<T, any Error>) {
        lock.withLock { state in
            state = result
        }
    }

    func take() -> Result<T, any Error>? {
        lock.withLock { $0 }
    }
}

/// Bridges Swift directly to our canonical Rust C-ABI `FabushiRustHostActor` (`fapp.*` namespace),
/// eliminating any unlinked UniFFI dead-end while preserving 1:1 protocol parity.
public final class FabushiHostCAbiAppCoreAdapter: FabushiMobileAppCoreProtocol, Sendable {
    public let host: FabushiRustHostActor

    public init(host: FabushiRustHostActor = .shared) {
        self.host = host
    }

    // MARK: - Async Native Methods (Non-blocking for SwiftUI / @MainActor)

    public func addTrustedPublicKeyAsync(keyId: String, publicKeyHex: String) async throws {
        struct Params: Encodable, Sendable {
            let key_id: String
            let public_key_hex: String
        }
        let _: FabushiJSONValue = try await dispatchFapp(
            action: "addTrustedPublicKey",
            params: Params(key_id: keyId, public_key_hex: publicKeyHex)
        )
    }

    public func setAllowLocalDevAsync(_ allow: Bool) async throws {
        struct Params: Encodable, Sendable { let allow: Bool }
        let _: FabushiJSONValue = try await dispatchFapp(
            action: "setAllowLocalDev",
            params: Params(allow: allow)
        )
    }

    public func setOfflineModeAsync(_ offline: Bool) async throws {
        struct Params: Encodable, Sendable { let offline: Bool }
        let _: FabushiJSONValue = try await dispatchFapp(
            action: "setOfflineMode",
            params: Params(offline: offline)
        )
    }

    public func inspectPackageAsync(fappBytes: Data) async throws -> String {
        struct Params: Encodable, Sendable { let fapp_bytes_b64: String }
        let val: FabushiJSONValue = try await dispatchFapp(
            action: "inspectPackage",
            params: Params(fapp_bytes_b64: fappBytes.base64EncodedString())
        )
        return val.toJSONString()
    }

    public func installPackageAsync(fappBytes: Data, approvedDiff: Bool) async throws -> String {
        struct Params: Encodable, Sendable {
            let fapp_bytes_b64: String
            let approved_diff: Bool
        }
        let val: FabushiJSONValue = try await dispatchFapp(
            action: "installPackage",
            params: Params(
                fapp_bytes_b64: fappBytes.base64EncodedString(),
                approved_diff: approvedDiff
            )
        )
        return val.toJSONString()
    }

    public func rollbackAppAsync(appId: String) async throws -> String {
        struct Params: Encodable, Sendable { let app_id: String }
        let val: FabushiJSONValue = try await dispatchFapp(
            action: "rollbackApp",
            params: Params(app_id: appId)
        )
        return val.toJSONString()
    }

    public func uninstallAppAsync(appId: String, purgeData: Bool) async throws -> Bool {
        struct Params: Encodable, Sendable {
            let app_id: String
            let purge_data: Bool
        }
        struct Response: Decodable, Sendable {
            let uninstalled: Bool
        }
        let res: Response = try await dispatchFapp(
            action: "uninstallApp",
            params: Params(app_id: appId, purge_data: purgeData)
        )
        return res.uninstalled
    }

    public func listInstalledAppsAsync() async throws -> [FabushiInstalledAppRecord] {
        try await dispatchFapp(action: "listInstalledApps", params: FabushiEmptyParams())
    }

    public func listInstalledAppsJsonAsync() async throws -> String {
        let val: FabushiJSONValue = try await dispatchFapp(
            action: "listInstalledApps",
            params: FabushiEmptyParams()
        )
        return val.toJSONString()
    }

    public func resolveAssetAsync(appId: String, relPath: String) async throws -> FabushiMobileAssetPayload {
        struct Params: Encodable, Sendable {
            let app_id: String
            let rel_path: String
        }
        struct WireAsset: Decodable, Sendable {
            let bytes_b64: String
            let mime_type: String
            let csp_header: String
            let sha256: String
        }
        let wire: WireAsset = try await dispatchFapp(
            action: "resolveAsset",
            params: Params(app_id: appId, rel_path: relPath)
        )
        guard let decodedBytes = Data(base64Encoded: wire.bytes_b64) else {
            throw FabushiAppCoreError.integrityFailed("Invalid base64 payload from fapp.resolveAsset")
        }
        return FabushiMobileAssetPayload(
            bytes: decodedBytes,
            mimeType: wire.mime_type,
            cspHeader: wire.csp_header,
            sha256: wire.sha256
        )
    }

    public func dispatchBridgeRpcAsync(appId: String, requestJson: String) async throws -> String {
        struct Params: Encodable, Sendable {
            let app_id: String
            let request_json: String
        }
        let val: FabushiJSONValue = try await dispatchFapp(
            action: "dispatchBridgeRpc",
            params: Params(app_id: appId, request_json: requestJson)
        )
        return val.toJSONString()
    }

    public func getDeclarativeUiAsync(appId: String) async throws -> String {
        struct Params: Encodable, Sendable { let app_id: String }
        let val: FabushiJSONValue = try await dispatchFapp(
            action: "getDeclarativeUi",
            params: Params(app_id: appId)
        )
        return val.toJSONString()
    }

    public func exportSyncDeltasAsync(appId: String, sinceRev: UInt64) async throws -> String {
        struct Params: Encodable, Sendable {
            let app_id: String
            let since_rev: UInt64
        }
        let val: FabushiJSONValue = try await dispatchFapp(
            action: "exportSyncDeltas",
            params: Params(app_id: appId, since_rev: sinceRev)
        )
        return val.toJSONString()
    }

    public func mergeSyncDeltasAsync(appId: String, batchJson: String) async throws -> String {
        struct Params: Encodable, Sendable {
            let app_id: String
            let batch_json: String
        }
        let val: FabushiJSONValue = try await dispatchFapp(
            action: "mergeSyncDeltas",
            params: Params(app_id: appId, batch_json: batchJson)
        )
        return val.toJSONString()
    }

    public func recordAppCrashAsync(appId: String, reason: String) async throws -> String {
        struct Params: Encodable, Sendable {
            let app_id: String
            let reason: String
        }
        let val: FabushiJSONValue = try await dispatchFapp(
            action: "recordAppCrash",
            params: Params(app_id: appId, reason: reason)
        )
        return val.toJSONString()
    }

    public func clearCrashStateAsync(appId: String) async throws -> String {
        struct Params: Encodable, Sendable { let app_id: String }
        let val: FabushiJSONValue = try await dispatchFapp(
            action: "clearCrashState",
            params: Params(app_id: appId)
        )
        return val.toJSONString()
    }

    public func fetchCatalogAsync(
        query: String? = nil,
        category: String? = nil,
        platform: String? = "ios"
    ) async throws -> FabushiFappCatalogResponse {
        struct Params: Encodable, Sendable {
            let q: String?
            let category: String?
            let platform: String?
        }
        return try await dispatchFapp(
            action: "catalogList",
            params: Params(q: query, category: category, platform: platform)
        )
    }

    public func downloadAndInstallAsync(
        appId: String,
        version: String,
        expectedSha256: String? = nil,
        approvedDiff: Bool = false
    ) async throws -> FabushiJSONValue {
        struct Params: Encodable, Sendable {
            let app_id: String
            let version: String
            let expected_sha256: String?
            let approved_diff: Bool
        }
        return try await dispatchFapp(
            action: "downloadAndInstall",
            params: Params(
                app_id: appId,
                version: version,
                expected_sha256: expectedSha256,
                approved_diff: approvedDiff
            )
        )
    }

    public func syncPullAsync(appId: String, sinceRev: UInt64 = 0) async throws -> FabushiJSONValue {
        struct Params: Encodable, Sendable {
            let app_id: String
            let since_rev: UInt64
            let merge_local: Bool
        }
        return try await dispatchFapp(
            action: "syncPull",
            params: Params(app_id: appId, since_rev: sinceRev, merge_local: true)
        )
    }

    public func syncPushAsync(appId: String, sinceRev: UInt64 = 0) async throws -> FabushiJSONValue {
        struct Params: Encodable, Sendable {
            let app_id: String
            let since_rev: UInt64
            let merge_local: Bool
        }
        return try await dispatchFapp(
            action: "syncPush",
            params: Params(app_id: appId, since_rev: sinceRev, merge_local: true)
        )
    }

    // MARK: - Synchronous `FabushiMobileAppCoreProtocol` Conformance

    public func addTrustedPublicKey(keyId: String, publicKeyHex: String) throws {
        try runSync {
            try await self.addTrustedPublicKeyAsync(keyId: keyId, publicKeyHex: publicKeyHex)
        }
    }

    public func setAllowLocalDev(_ allow: Bool) {
        _ = try? runSync {
            try await self.setAllowLocalDevAsync(allow)
        }
    }

    public func setOfflineMode(_ offline: Bool) {
        _ = try? runSync {
            try await self.setOfflineModeAsync(offline)
        }
    }

    public func inspectPackage(fappBytes: Data) throws -> String {
        try runSync {
            try await self.inspectPackageAsync(fappBytes: fappBytes)
        }
    }

    public func installPackage(fappBytes: Data, approvedDiff: Bool) throws -> String {
        try runSync {
            try await self.installPackageAsync(fappBytes: fappBytes, approvedDiff: approvedDiff)
        }
    }

    public func rollbackApp(appId: String) throws -> String {
        try runSync {
            try await self.rollbackAppAsync(appId: appId)
        }
    }

    public func uninstallApp(appId: String, purgeData: Bool) throws -> Bool {
        try runSync {
            try await self.uninstallAppAsync(appId: appId, purgeData: purgeData)
        }
    }

    public func listInstalledApps() throws -> String {
        try runSync {
            try await self.listInstalledAppsJsonAsync()
        }
    }

    public func resolveAsset(appId: String, relPath: String) throws -> FabushiMobileAssetPayload {
        try runSync {
            try await self.resolveAssetAsync(appId: appId, relPath: relPath)
        }
    }

    public func dispatchBridgeRpc(appId: String, requestJson: String) throws -> String {
        try runSync {
            try await self.dispatchBridgeRpcAsync(appId: appId, requestJson: requestJson)
        }
    }

    public func getDeclarativeUi(appId: String) throws -> String {
        try runSync {
            try await self.getDeclarativeUiAsync(appId: appId)
        }
    }

    public func exportSyncDeltas(appId: String, sinceRev: UInt64) throws -> String {
        try runSync {
            try await self.exportSyncDeltasAsync(appId: appId, sinceRev: sinceRev)
        }
    }

    public func mergeSyncDeltas(appId: String, batchJson: String) throws -> String {
        try runSync {
            try await self.mergeSyncDeltasAsync(appId: appId, batchJson: batchJson)
        }
    }

    public func recordAppCrash(appId: String, reason: String) throws -> String {
        try runSync {
            try await self.recordAppCrashAsync(appId: appId, reason: reason)
        }
    }

    public func clearCrashState(appId: String) throws -> String {
        try runSync {
            try await self.clearCrashStateAsync(appId: appId)
        }
    }

    // MARK: - Internal RPC Dispatch & Error Mapping

    private func dispatchFapp<Req: Encodable & Sendable, Res: Decodable & Sendable>(
        action: String,
        params: Req
    ) async throws -> Res {
        do {
            return try await host.dispatch(
                method: FabushiRPCNamespace.fapp.method(action),
                params: params
            )
        } catch {
            throw Self.mapHostError(error)
        }
    }

    private func runSync<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) throws -> T {
        let semaphore = DispatchSemaphore(value: 0)
        let box = SyncBridgeOutcomeBox<T>()
        Task.detached(priority: .userInitiated) {
            do {
                let value = try await operation()
                box.store(.success(value))
            } catch {
                box.store(.failure(error))
            }
            semaphore.signal()
        }
        semaphore.wait()
        switch box.take() {
        case .success(let value):
            return value
        case .failure(let error):
            throw Self.mapHostError(error)
        case .none:
            throw FabushiAppCoreError.runtimeError("Rust host bridge returned no result")
        }
    }

    public static func mapHostError(_ error: any Error) -> FabushiAppCoreError {
        if let alreadyMapped = error as? FabushiAppCoreError {
            return alreadyMapped
        }
        guard let hostErr = error as? FabushiHostError else {
            return .runtimeError(error.localizedDescription)
        }
        switch hostErr {
        case .invalidArguments(let msg):
            return .invalidArgument(msg)
        case .notFound(let msg):
            return .appNotFound(msg)
        case .cryptoError(let msg):
            return .integrityFailed(msg)
        case .storageError(let msg):
            return .storageError(msg)
        case .rpcError(let code, let message, _):
            switch code.lowercased() {
            case "permission_diff_required":
                if let data = message.data(using: .utf8),
                   let report = try? JSONDecoder().decode(FabushiPermissionDiffReport.self, from: data)
                {
                    return .permissionDiffRequired(report)
                }
                return .runtimeError("Permission diff approval required: \(message)")
            case "app_not_found", "asset_not_found":
                return .appNotFound(message)
            case "app_quarantined":
                return .appQuarantined(message)
            case "integrity_failed":
                return .integrityFailed(message)
            case "storage_error":
                return .storageError(message)
            case "invalid_arguments":
                return .invalidArgument(message)
            default:
                return .runtimeError(message)
            }
        default:
            return .runtimeError(hostErr.localizedDescription)
        }
    }
}

// MARK: - MainActor Host State Coordinator

@MainActor
public final class FabushiAppHostController: ObservableObject {
    public let core: any FabushiMobileAppCoreProtocol

    @Published public private(set) var installedApps: [FabushiInstalledAppRecord] = []
    @Published public private(set) var catalogItems: [FabushiFappCatalogItem] = []
    @Published public var pendingPermissionDiff: FabushiPermissionDiffReport?
    @Published public private(set) var activeTakeoverAgent: String?
    @Published public private(set) var quarantinedAppIds: Set<String> = []
    @Published public private(set) var isOfflineMode: Bool = false
    @Published public private(set) var isLoading: Bool = false
    @Published public var lastToastMessage: String?
    @Published public var lastErrorMessage: String?

    private var pendingPackageBytes: Data?
    private var pendingCatalogDownload: (appId: String, version: String, expectedSha256: String?)?
    private let decoder = JSONDecoder()

    public init(core: any FabushiMobileAppCoreProtocol) {
        self.core = core
    }

    public convenience init(host: FabushiRustHostActor = .shared) {
        self.init(core: FabushiHostCAbiAppCoreAdapter(host: host))
    }

    public var cAbiAdapter: FabushiHostCAbiAppCoreAdapter? {
        core as? FabushiHostCAbiAppCoreAdapter
    }

    public func setOfflineMode(_ offline: Bool) {
        isOfflineMode = offline
        if let adapter = cAbiAdapter {
            Task { @MainActor in
                try? await adapter.setOfflineModeAsync(offline)
            }
        } else {
            core.setOfflineMode(offline)
        }
    }

    // MARK: - Synchronous Protocol-Driven API (1:1 upstream parity)

    public func refreshInstalledApps() {
        do {
            let json = try core.listInstalledApps()
            if let data = json.data(using: .utf8),
               let apps = try? decoder.decode([FabushiInstalledAppRecord].self, from: data)
            {
                self.installedApps = apps
                self.quarantinedAppIds = Set(apps.filter(\.isQuarantined).map(\.appId))
            }
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func loadDeclarativeUi(appId: String) throws -> MiniAppUiSchema {
        let rawJson = try core.getDeclarativeUi(appId: appId)
        guard let data = rawJson.data(using: .utf8) else {
            throw FabushiAppCoreError.runtimeError("Invalid UTF-8 declarative UI payload")
        }
        let envelope = try decoder.decode(FabushiDeclarativeUiEnvelope.self, from: data)
        return envelope.schema
    }

    public func beginInstall(fappBytes: Data) {
        do {
            _ = try core.installPackage(fappBytes: fappBytes, approvedDiff: false)
            self.pendingPackageBytes = nil
            self.pendingCatalogDownload = nil
            self.pendingPermissionDiff = nil
            self.lastErrorMessage = nil
            refreshInstalledApps()
        } catch FabushiAppCoreError.permissionDiffRequired(let diff) {
            self.pendingPackageBytes = fappBytes
            self.pendingCatalogDownload = nil
            self.pendingPermissionDiff = diff
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func approvePendingUpgrade() {
        if let bytes = pendingPackageBytes {
            do {
                _ = try core.installPackage(fappBytes: bytes, approvedDiff: true)
                self.pendingPackageBytes = nil
                self.pendingPermissionDiff = nil
                self.lastErrorMessage = nil
                refreshInstalledApps()
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
            return
        }
        if let pending = pendingCatalogDownload {
            Task { @MainActor in
                await self.downloadAndInstallAsync(
                    appId: pending.appId,
                    version: pending.version,
                    expectedSha256: pending.expectedSha256,
                    approvedDiff: true
                )
            }
        }
    }

    public func cancelPendingUpgrade() {
        self.pendingPackageBytes = nil
        self.pendingCatalogDownload = nil
        self.pendingPermissionDiff = nil
    }

    public func rollback(appId: String) {
        do {
            _ = try core.rollbackApp(appId: appId)
            self.quarantinedAppIds.remove(appId)
            self.lastErrorMessage = nil
            refreshInstalledApps()
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func recordCrash(appId: String, reason: String) {
        do {
            let decisionJson = try core.recordAppCrash(appId: appId, reason: reason)
            if let data = decisionJson.data(using: .utf8),
               let decision = try? decoder.decode(FabushiCrashDecision.self, from: data),
               decision.quarantined
            {
                self.quarantinedAppIds.insert(appId)
            }
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func clearQuarantine(appId: String) {
        do {
            _ = try core.clearCrashState(appId: appId)
            self.quarantinedAppIds.remove(appId)
            self.lastErrorMessage = nil
            refreshInstalledApps()
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func setTakeover(agentName: String?) {
        self.activeTakeoverAgent = agentName
    }

    public func releaseTakeoverToHuman() {
        self.activeTakeoverAgent = nil
    }

    // MARK: - Non-Blocking Async API (For Apple HIG Store & Host Views)

    public func refreshInstalledAppsAsync() async {
        guard let adapter = cAbiAdapter else {
            refreshInstalledApps()
            return
        }
        do {
            let apps = try await adapter.listInstalledAppsAsync()
            self.installedApps = apps
            self.quarantinedAppIds = Set(apps.filter(\.isQuarantined).map(\.appId))
            self.lastErrorMessage = nil
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func refreshCatalogAsync(query: String? = nil) async {
        guard let adapter = cAbiAdapter else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let resp = try await adapter.fetchCatalogAsync(
                query: query?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? query : nil,
                platform: "ios"
            )
            self.catalogItems = resp.items
            self.lastErrorMessage = nil
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func downloadAndInstallAsync(
        appId: String,
        version: String,
        expectedSha256: String? = nil,
        approvedDiff: Bool = false
    ) async {
        guard let adapter = cAbiAdapter else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            _ = try await adapter.downloadAndInstallAsync(
                appId: appId,
                version: version,
                expectedSha256: expectedSha256,
                approvedDiff: approvedDiff
            )
            self.pendingCatalogDownload = nil
            self.pendingPermissionDiff = nil
            self.lastErrorMessage = nil
            self.lastToastMessage = "Installed \(appId) v\(version)"
            await refreshInstalledAppsAsync()
        } catch FabushiAppCoreError.permissionDiffRequired(let diff) {
            self.pendingPackageBytes = nil
            self.pendingCatalogDownload = (appId: appId, version: version, expectedSha256: expectedSha256)
            self.pendingPermissionDiff = diff
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func rollbackAsync(appId: String) async {
        guard let adapter = cAbiAdapter else {
            rollback(appId: appId)
            return
        }
        do {
            _ = try await adapter.rollbackAppAsync(appId: appId)
            self.quarantinedAppIds.remove(appId)
            self.lastErrorMessage = nil
            self.lastToastMessage = "Rolled back \(appId)"
            await refreshInstalledAppsAsync()
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func uninstallAsync(appId: String, purgeData: Bool = false) async {
        guard let adapter = cAbiAdapter else {
            _ = try? core.uninstallApp(appId: appId, purgeData: purgeData)
            refreshInstalledApps()
            return
        }
        do {
            _ = try await adapter.uninstallAppAsync(appId: appId, purgeData: purgeData)
            self.quarantinedAppIds.remove(appId)
            self.lastErrorMessage = nil
            self.lastToastMessage = "Uninstalled \(appId)"
            await refreshInstalledAppsAsync()
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func clearQuarantineAsync(appId: String) async {
        guard let adapter = cAbiAdapter else {
            clearQuarantine(appId: appId)
            return
        }
        do {
            _ = try await adapter.clearCrashStateAsync(appId: appId)
            self.quarantinedAppIds.remove(appId)
            self.lastErrorMessage = nil
            await refreshInstalledAppsAsync()
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func loadDeclarativeUiAsync(appId: String) async throws -> MiniAppUiSchema {
        let rawJson: String
        if let adapter = cAbiAdapter {
            rawJson = try await adapter.getDeclarativeUiAsync(appId: appId)
        } else {
            rawJson = try core.getDeclarativeUi(appId: appId)
        }
        guard let data = rawJson.data(using: .utf8) else {
            throw FabushiAppCoreError.runtimeError("Invalid UTF-8 declarative UI payload")
        }
        let envelope = try decoder.decode(FabushiDeclarativeUiEnvelope.self, from: data)
        return envelope.schema
    }

    public func syncAppAsync(appId: String) async {
        guard let adapter = cAbiAdapter else { return }
        do {
            _ = try await adapter.syncPushAsync(appId: appId, sinceRev: 0)
            _ = try await adapter.syncPullAsync(appId: appId, sinceRev: 0)
            self.lastToastMessage = "Synced \(appId)"
            self.lastErrorMessage = nil
        } catch {
            self.lastErrorMessage = error.localizedDescription
        }
    }
}
