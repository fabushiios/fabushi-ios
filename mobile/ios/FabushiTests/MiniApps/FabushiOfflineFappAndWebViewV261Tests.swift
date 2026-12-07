import CryptoKit
import Foundation
import WebKit
import XCTest
@testable import Fabushi

@MainActor
final class FabushiOfflineFappAndWebViewV261Tests: XCTestCase, @unchecked Sendable {
    private func makeTempDir(_ suffix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fabushi_v271_fapp_\(suffix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedKeychain() -> FabushiKeychainStore {
        FabushiKeychainStore(
            service: "com.ombhrum.fabushi.tests.v271.fapp.\(UUID().uuidString)",
            account: "v271-fapp"
        )
    }

    // MARK: - Deterministic Pure-Swift Ed25519 Signed `.fapp` PKZIP Builder

    private static func ieeeCrc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xEDB8_8320
                } else {
                    crc >>= 1
                }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func appendLE(_ data: inout Data, _ value: UInt16) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func appendLE(_ data: inout Data, _ value: UInt32) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func buildStoreZip(files: [(path: String, data: Data)]) -> Data {
        let sorted = files.sorted { $0.path < $1.path }
        var body = Data()
        var centralDir = Data()

        for entry in sorted {
            let nameData = Data(entry.path.utf8)
            let crc = ieeeCrc32(entry.data)
            let size = UInt32(entry.data.count)
            let localOffset = UInt32(body.count)

            // Local file header (`PK\x03\x04`)
            body.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
            appendLE(&body, UInt16(20)) // version needed
            appendLE(&body, UInt16(0)) // flags
            appendLE(&body, UInt16(0)) // STORE compression
            appendLE(&body, UInt16(0)) // mod time
            appendLE(&body, UInt16(0)) // mod date
            appendLE(&body, crc)
            appendLE(&body, size)
            appendLE(&body, size)
            appendLE(&body, UInt16(nameData.count))
            appendLE(&body, UInt16(0)) // extra length
            body.append(nameData)
            body.append(entry.data)

            // Central directory header (`PK\x01\x02`)
            centralDir.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            appendLE(&centralDir, UInt16((3 << 8) | 20)) // version made by: Unix
            appendLE(&centralDir, UInt16(20)) // version needed
            appendLE(&centralDir, UInt16(0)) // flags
            appendLE(&centralDir, UInt16(0)) // STORE
            appendLE(&centralDir, UInt16(0)) // mod time
            appendLE(&centralDir, UInt16(0)) // mod date
            appendLE(&centralDir, crc)
            appendLE(&centralDir, size)
            appendLE(&centralDir, size)
            appendLE(&centralDir, UInt16(nameData.count))
            appendLE(&centralDir, UInt16(0)) // extra length
            appendLE(&centralDir, UInt16(0)) // comment length
            appendLE(&centralDir, UInt16(0)) // disk number start
            appendLE(&centralDir, UInt16(0)) // internal attrs
            appendLE(&centralDir, UInt32(0o100644) << 16) // regular file 0644
            appendLE(&centralDir, localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(body.count)
        let cdSize = UInt32(centralDir.count)
        var archive = body
        archive.append(centralDir)

        // End of Central Directory (`PK\x05\x06`)
        archive.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        appendLE(&archive, UInt16(0))
        appendLE(&archive, UInt16(0))
        appendLE(&archive, UInt16(sorted.count))
        appendLE(&archive, UInt16(sorted.count))
        appendLE(&archive, cdSize)
        appendLE(&archive, cdOffset)
        appendLE(&archive, UInt16(0))
        return archive
    }

    private static func buildSignedFappArchive(
        signingKey: Curve25519.Signing.PrivateKey,
        keyId: String,
        appId: String,
        version: String,
        requiredCaps: [String],
        allowHosts: [String] = [],
        html: String
    ) throws -> Data {
        let manifestObj: [String: Any] = [
            "schema": "fabushi.app/v1",
            "id": appId,
            "slug": "zen-offline",
            "name": "Zen Offline \(version)",
            "version": version,
            "description": "Zero-JIT signed offline .fapp fixture",
            "author": ["name": "Fabushi Official"],
            "category": "lifestyle",
            "trustTier": "official",
            "minHostApi": "1.0.0",
            "targetHostApi": "1.0.0",
            "platforms": ["ios", "desktop"],
            "entry": [
                "uiSchema": "ui/schema.json",
                "webDir": "ui/web",
                "webIndex": "ui/web/index.html",
            ],
            "capabilities": [
                "required": requiredCaps,
                "optional": ["ui.haptics"],
            ],
            "network": [
                "allowHosts": allowHosts,
                "allowSubdomains": false,
                "allowLocalhost": false,
            ],
        ]
        let schemaObj: [String: Any] = [
            "title": "Zen Offline \(version)",
            "subtitle": "Offline Native Surface",
            "widgets": [
                ["id": "h1", "kind": "Header", "label": "Practice"],
                ["id": "c1", "kind": "Counter", "label": "Beads", "count": 27, "min": 0, "max": 108],
            ],
            "main_button": [
                "text": "Dedicate",
                "action_id": "dedicate",
                "is_visible": true,
                "is_active": true,
                "is_progress_visible": false,
                "sends_data": true,
            ],
            "copilot_suggestions": ["Summarize streak"],
        ]

        let manifestData = try JSONSerialization.data(withJSONObject: manifestObj, options: [.sortedKeys])
        let schemaData = try JSONSerialization.data(withJSONObject: schemaObj, options: [.sortedKeys])
        let htmlData = Data(html.utf8)

        let payloadFiles: [(path: String, data: Data)] = [
            ("manifest.json", manifestData),
            ("ui/schema.json", schemaData),
            ("ui/web/index.html", htmlData),
        ]

        var integrityLines = ""
        for entry in payloadFiles.sorted(by: { $0.path < $1.path }) {
            integrityLines += "\(sha256Hex(entry.data))  \(entry.path)\n"
        }
        let integrityData = Data(integrityLines.utf8)
        let signature = try signingKey.signature(for: integrityData)
        let sigObj: [String: Any] = [
            "algorithm": "ed25519",
            "keyId": keyId,
            "publicKey": signingKey.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined(),
            "signature": signature.map { String(format: "%02x", $0) }.joined(),
            "signedTarget": "integrity.sha256",
            "signedAt": "2026-12-07T00:00:00Z",
        ]
        let sigData = try JSONSerialization.data(withJSONObject: sigObj, options: [.sortedKeys])

        var allEntries = payloadFiles
        allEntries.append(("integrity.sha256", integrityData))
        allEntries.append(("signature.ed25519", sigData))
        return buildStoreZip(files: allEntries)
    }

    // MARK: - 1. `FabushiAppSchemeHandler` Host Pinning, Traversal Rejection & `'wasm-unsafe-eval'` CSP

    func testSchemeHandlerHostPinningTraversalAndWasmCsp() {
        let valid = URL(string: "fabushi-app://com.fabushi.global-dharma/ui/web/index.html")!
        let parsed = FabushiAppSchemeHandler.validateAndExtractAssetPath(
            url: valid,
            expectedAppId: "com.fabushi.global-dharma"
        )
        XCTAssertEqual(parsed?.appId, "com.fabushi.global-dharma")
        XCTAssertEqual(parsed?.relPath, "ui/web/index.html")

        let rootDefault = URL(string: "fabushi-app://com.fabushi.global-dharma/")!
        let parsedRoot = FabushiAppSchemeHandler.validateAndExtractAssetPath(
            url: rootDefault,
            expectedAppId: "com.fabushi.global-dharma"
        )
        XCTAssertEqual(parsedRoot?.relPath, "ui/web/index.html")

        // Cross-app host mismatch MUST be rejected
        let wrongHost = URL(string: "fabushi-app://com.evil.other/ui/web/index.html")!
        XCTAssertNil(
            FabushiAppSchemeHandler.validateAndExtractAssetPath(
                url: wrongHost,
                expectedAppId: "com.fabushi.global-dharma"
            )
        )

        // Path traversal & percent-encoded traversal MUST be rejected
        let traversal = URL(string: "fabushi-app://com.fabushi.global-dharma/ui/../secrets.txt")!
        XCTAssertNil(
            FabushiAppSchemeHandler.validateAndExtractAssetPath(
                url: traversal,
                expectedAppId: "com.fabushi.global-dharma"
            )
        )
        let encodedTraversal = URL(string: "fabushi-app://com.fabushi.global-dharma/%2e%2e/secrets.txt")!
        XCTAssertNil(
            FabushiAppSchemeHandler.validateAndExtractAssetPath(
                url: encodedTraversal,
                expectedAppId: "com.fabushi.global-dharma"
            )
        )

        // Strict offline CSP MUST include `'wasm-unsafe-eval'` while blocking arbitrary egress
        XCTAssertTrue(FabushiAppSchemeHandler.defaultOfflineCsp.contains("'wasm-unsafe-eval'"))
        XCTAssertTrue(FabushiAppSchemeHandler.defaultOfflineCsp.contains("connect-src 'none'"))
        XCTAssertTrue(FabushiAppSchemeHandler.defaultOfflineCsp.contains("object-src 'none'"))
    }

    // MARK: - 2. L1 Declarative UI (`MiniAppUiSchema`) Decodes All 10 Widget Kinds

    func testDeclarativeUiSchemaDecodesAllTenWidgetKindsAndAliases() throws {
        let json = """
        {
          "title": "Global Dharma",
          "subtitle": "Daily Merit",
          "widgets": [
            { "id": "w1", "kind": "header", "label": "Zen Room" },
            { "id": "w2", "kind": "Badge", "label": "Verified", "variant": "success" },
            { "id": "w3", "kind": "metric_card", "label": "Merit", "value": "108", "count": 108 },
            { "id": "w4", "kind": "Text", "label": "Sutra", "value": "Heart Sutra" },
            { "id": "w5", "kind": "text_input", "label": "Dedication", "placeholder": "Enter note" },
            { "id": "w6", "kind": "Select", "label": "Language", "value": "EN", "options": ["EN", "ZH"] },
            { "id": "w7", "kind": "Toggle", "label": "Sound", "checked": true },
            { "id": "w8", "kind": "Counter", "label": "Beads", "count": 27, "min": 0, "max": 108 },
            { "id": "w9", "kind": "list_item", "label": "History", "value": "7 days" },
            { "id": "w10", "kind": "Button", "label": "Complete", "action_id": "complete" }
          ],
          "main_button": { "text": "Dedicate", "action_id": "dedicate", "is_visible": true, "is_active": true, "is_progress_visible": false, "sends_data": true },
          "copilot_suggestions": ["Summarize streak"]
        }
        """
        let decoded = try JSONDecoder().decode(MiniAppUiSchema.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.title, "Global Dharma")
        XCTAssertEqual(decoded.widgets.count, 10)
        XCTAssertEqual(decoded.widgets.map(\.kind), MiniAppWidgetType.allCases)
        XCTAssertEqual(decoded.mainButton?.actionId, "dedicate")
        XCTAssertEqual(decoded.copilotSuggestions, ["Summarize streak"])

        // Ensure SwiftUI view initializes cleanly
        let view = FabushiDeclarativeUiView(schema: decoded) { _ in }
        XCTAssertEqual(view.schema.widgets.count, 10)
    }

    // MARK: - 3. Real Rust C-ABI Offline `.fapp` Lifecycle via `FabushiHostCAbiAppCoreAdapter`

    func testOfflineFappFullLifecyclePermissionDiffRollbackQuarantineAndSyncThroughRustHost() async throws {
        let dir = try makeTempDir("lifecycle")
        let kc = makeIsolatedKeychain()
        defer {
            try? kc.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: kc)
        try await coordinator.start(
            appDataDirectory: dir,
            serverURL: "http://127.0.0.1:1",
            testMode: true,
            startNetworkMonitor: false
        )

        do {
            let adapter = FabushiHostCAbiAppCoreAdapter(host: coordinator.host)
            let controller = FabushiAppHostController(core: adapter)
            let signingKey = Curve25519.Signing.PrivateKey()
            let pubHex = signingKey.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined()
            try await adapter.addTrustedPublicKeyAsync(keyId: "ios-official-k1", publicKeyHex: pubHex)

            // 1. Install signed v1.0.0 into slot_a
            let v1Bytes = try Self.buildSignedFappArchive(
                signingKey: signingKey,
                keyId: "ios-official-k1",
                appId: "com.fabushi.zen-offline",
                version: "1.0.0",
                requiredCaps: ["storage.local", "storage.sync", "ui.toast"],
                html: "<!doctype html><html><body>Zen v1</body></html>"
            )
            controller.beginInstall(fappBytes: v1Bytes)
            XCTAssertNil(controller.lastErrorMessage)
            XCTAssertNil(controller.pendingPermissionDiff)
            XCTAssertEqual(controller.installedApps.count, 1)
            XCTAssertEqual(controller.installedApps.first?.version, "1.0.0")
            XCTAssertEqual(controller.installedApps.first?.activeSlot, "slot_a")

            // 2. Resolve verified offline asset + check `'wasm-unsafe-eval'` CSP + load L1 declarative UI
            let asset = try await adapter.resolveAssetAsync(
                appId: "com.fabushi.zen-offline",
                relPath: "ui/web/index.html"
            )
            XCTAssertEqual(String(data: asset.bytes, encoding: .utf8), "<!doctype html><html><body>Zen v1</body></html>")
            XCTAssertEqual(asset.mimeType, "text/html; charset=utf-8")
            XCTAssertTrue(asset.cspHeader.contains("'wasm-unsafe-eval'"))

            let schema = try await controller.loadDeclarativeUiAsync(appId: "com.fabushi.zen-offline")
            XCTAssertEqual(schema.title, "Zen Offline 1.0.0")
            XCTAssertEqual(schema.widgets.count, 2)

            // 3. Bridge RPC: storage.sync write + export + LWW merge
            let setResp = try await adapter.dispatchBridgeRpcAsync(
                appId: "com.fabushi.zen-offline",
                requestJson: #"{"protocol":"fabushi.host.v1","id":"r1","method":"storage.sync.set","params":{"items":{"merit":"108"}}}"#
            )
            XCTAssertTrue(setResp.contains(#""ok":true"#))

            let exportedJson = try await adapter.exportSyncDeltasAsync(appId: "com.fabushi.zen-offline", sinceRev: 0)
            XCTAssertTrue(exportedJson.contains("merit"))

            // 4. Permission Diff Gate: v2.0.0 adds `net.fetch` + `api.example.com` -> blocks until approved!
            let v2Bytes = try Self.buildSignedFappArchive(
                signingKey: signingKey,
                keyId: "ios-official-k1",
                appId: "com.fabushi.zen-offline",
                version: "2.0.0",
                requiredCaps: ["storage.local", "storage.sync", "ui.toast", "net.fetch"],
                allowHosts: ["api.example.com"],
                html: "<!doctype html><html><body>Zen v2</body></html>"
            )
            controller.beginInstall(fappBytes: v2Bytes)
            let diff = try XCTUnwrap(controller.pendingPermissionDiff)
            XCTAssertTrue(diff.requiresUserApproval)
            XCTAssertEqual(diff.addedRequired, ["net.fetch"])
            XCTAssertEqual(diff.addedHosts, ["api.example.com"])

            // Approve upgrade -> atomic swap to slot_b
            controller.approvePendingUpgrade()
            XCTAssertNil(controller.pendingPermissionDiff)
            XCTAssertEqual(controller.installedApps.first?.version, "2.0.0")
            XCTAssertEqual(controller.installedApps.first?.activeSlot, "slot_b")

            // 5. Crash Circuit Breaker (3 crashes -> Quarantined) + Atomic Rollback to v1.0.0
            controller.recordCrash(appId: "com.fabushi.zen-offline", reason: "crash-1")
            XCTAssertFalse(controller.quarantinedAppIds.contains("com.fabushi.zen-offline"))
            controller.recordCrash(appId: "com.fabushi.zen-offline", reason: "crash-2")
            XCTAssertFalse(controller.quarantinedAppIds.contains("com.fabushi.zen-offline"))
            controller.recordCrash(appId: "com.fabushi.zen-offline", reason: "crash-3")
            XCTAssertTrue(controller.quarantinedAppIds.contains("com.fabushi.zen-offline"))

            controller.rollback(appId: "com.fabushi.zen-offline")
            XCTAssertFalse(controller.quarantinedAppIds.contains("com.fabushi.zen-offline"))
            XCTAssertEqual(controller.installedApps.first?.version, "1.0.0")
            XCTAssertEqual(controller.installedApps.first?.activeSlot, "slot_a")

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }

    // MARK: - 4. All 7 v2.6.1 Online WKWebView Fixes Verification

    func testV261Fix1DeferredLaunchSignedTgWebAppDataURL() async throws {
        // Pure resolver check (including offline `fabushi-app://` pass-through)
        let offlineURL = URL(string: "fabushi-app://com.fabushi.global-dharma/ui/web/index.html")!
        XCTAssertEqual(
            FabushiMiniAppURLResolver.resolveSignedLaunchURL(
                sanitizedCandidateURL: offlineURL,
                launchContext: nil,
                fallbackAppWebURL: "https://example.com"
            ),
            offlineURL
        )

        let server = try M2bLoopbackHTTPTestServer { req in
            switch (req.method, req.path) {
            case ("POST", "/api/v1/auth/login"):
                return .json(200, #"{"user_id":701,"username":"v261_user","session_id":"s-701","token":"tok-701","first_name":"Tester"}"#)
            case ("POST", "/api/v1/miniapps/dharma_bot/zen/launch"):
                return .jsonObject(200, [
                    "app": [
                        "app_id": "app-zen",
                        "bot_user_id": 9101,
                        "bot_username": "dharma_bot",
                        "bot_display_name": "Dharma Bot",
                        "short_name": "zen",
                        "title": "Zen Online",
                        "web_url": "https://fabushi.ombhrum.com/miniapps/zen/",
                        "app_tos_accepted": true,
                    ],
                    "companion_bot": [
                        "bot_user_id": 9101,
                        "owner_user_id": 701,
                        "username": "dharma_bot",
                        "display_name": "Dharma Bot",
                    ],
                    "companion_chat_id": 910100,
                    "init_data": [
                        "query_id": "q-9101",
                        "user_json": #"{"id":701}"#,
                        "auth_date": 1735000000,
                        "hash": "abcdef123456",
                        "raw_query_string": "query_id=q-9101&auth_date=1735000000&hash=abcdef123456",
                        "hmac_verified": true,
                    ],
                ])
            default:
                return .json(404, #"{"error":"not_found"}"#)
            }
        }
        defer { server.stop() }

        let dir = try makeTempDir("v261_deferred_launch")
        let kc = makeIsolatedKeychain()
        defer {
            try? kc.deletePassphrase()
            try? kc.deleteAccountKey(accountId: "701")
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: kc)
        try await coordinator.start(
            appDataDirectory: dir,
            serverURL: server.baseURLString,
            testMode: true,
            startNetworkMonitor: false
        )

        do {
            let _: FabushiRPCEnvelopeResult<FabushiAuthSessionResponse> = try await coordinator.dispatchAuthTransition(
                method: FabushiRPCNamespace.auth.method("login"),
                params: FabushiLegacyLoginRequest(username: "v261_user", password: "StrongPassword!1"),
                extractIdentity: { (res: FabushiAuthSessionResponse) in res.identityTuple }
            )

            let router = ShellNavigationRouter()
            let pool = FabushiMiniAppSessionPool()
            let vm = FabushiMiniAppHostViewModel(coordinator: coordinator, router: router, sessionPool: pool)
            defer {
                vm.detachLifecycleHooks()
                pool.teardownAll()
            }

            let entry = FabushiMiniAppEntry(
                appId: "app-zen",
                botUserId: 9101,
                botUsername: "dharma_bot",
                shortName: "zen",
                title: "Zen Online",
                webUrl: "https://fabushi.ombhrum.com/miniapps/zen/",
                appTosAccepted: true
            )

            let ok = await vm.launchMiniApp(entry, startMinimized: false, locale: .en)
            XCTAssertTrue(ok)
            XCTAssertFalse(vm.isAwaitingLaunchContext)

            let pooled = try XCTUnwrap(pool.existingSession(generation: coordinator.accountScopeGeneration, appKey: entry.appKey))
            // Must load ONLY ONCE after /launch returns `#tgWebAppData=...`
            XCTAssertEqual(pooled.loadCount, 1)
            let loadedAbs = try XCTUnwrap(pooled.loadedURL?.absoluteString)
            XCTAssertTrue(loadedAbs.contains("#tgWebAppData="), "Loaded URL must embed signed #tgWebAppData fragment: \(loadedAbs)")
            XCTAssertTrue(loadedAbs.contains("tgWebAppPlatform=ios"))

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }

    func testV261Fixes2Through7FragmentReloadEchoDropReceiveEventWebMcpPreserveNavErrorAndWasmCsp() {
        // Fix #2: Same-document #fragment detection + reload path
        XCTAssertTrue(
            FabushiMiniAppSessionPool.isSameDocumentFragmentChange(
                from: "https://fabushi.ombhrum.com/app/#tgWebAppData=old",
                to: "https://fabushi.ombhrum.com/app/#tgWebAppData=new"
            )
        )
        XCTAssertTrue(
            FabushiMiniAppSessionPool.isSameDocumentFragmentChange(
                from: "https://fabushi.ombhrum.com/app/",
                to: "https://fabushi.ombhrum.com/app/#tgWebAppData=new"
            )
        )
        XCTAssertFalse(
            FabushiMiniAppSessionPool.isSameDocumentFragmentChange(
                from: "https://fabushi.ombhrum.com/app/#tgWebAppData=same",
                to: "https://fabushi.ombhrum.com/app/#tgWebAppData=same"
            )
        )
        XCTAssertFalse(
            FabushiMiniAppSessionPool.isSameDocumentFragmentChange(
                from: "https://fabushi.ombhrum.com/app-a/#x",
                to: "https://fabushi.ombhrum.com/app-b/#y"
            )
        )

        let pool = FabushiMiniAppSessionPool()
        defer { pool.teardownAll() }
        let session = pool.acquireOrCreateSession(generation: 1, appKey: "bot/app", accountId: nil)

        session.loadIfNeeded(URL(string: "https://fabushi.ombhrum.com/app/#tgWebAppData=token1")!)
        XCTAssertEqual(session.loadCount, 1)
        XCTAssertEqual(session.fragmentReloadCount, 0)

        session.loadIfNeeded(URL(string: "https://fabushi.ombhrum.com/app/#tgWebAppData=token2")!)
        XCTAssertEqual(session.loadCount, 2)
        XCTAssertEqual(session.fragmentReloadCount, 1, "Same-document fragment change MUST trigger location.replace + reload")

        // Fix #3: Echo drop on `direction === 'host_to_app'` & `gpui_webmcp_*`
        XCTAssertTrue(
            FabushiMiniAppSessionPool.MiniAppPooledMessageReceiver.shouldDropEchoMessage([
                "eventType": "theme_changed",
                "direction": "host_to_app",
            ])
        )
        XCTAssertTrue(
            FabushiMiniAppSessionPool.MiniAppPooledMessageReceiver.shouldDropEchoMessage([
                "type": "gpui_webmcp_ready",
            ])
        )
        XCTAssertFalse(
            FabushiMiniAppSessionPool.MiniAppPooledMessageReceiver.shouldDropEchoMessage([
                "eventType": "web_app_ready",
                "direction": "app_to_host",
            ])
        )
        XCTAssertTrue(FabushiMiniAppSessionPool.v261BridgeShimJavaScript.contains("d.direction === 'host_to_app'"))

        // Fix #4: `Telegram.WebView.receiveEvent` defined & callable
        XCTAssertTrue(FabushiMiniAppSessionPool.v261BridgeShimJavaScript.contains("window.Telegram.WebView.receiveEvent"))
        session.dispatchHostEvent(eventType: "main_button_pressed", eventDataJSON: "{}")
        XCTAssertEqual(session.lastDispatchedHostEventType, "main_button_pressed")

        // Fix #5: Preserve early `__GPUI_WEBMCP__` and `navigator.modelContext` without clobbering
        XCTAssertTrue(FabushiMiniAppSessionPool.v261BridgeShimJavaScript.contains("existingMcp._isHostWrapper || !existingMcp._isEarlyShim") || FabushiMiniAppSessionPool.v261BridgeShimJavaScript.contains("!existingMcp._isHostWrapper && !existingMcp._isEarlyShim"))
        XCTAssertTrue(FabushiMiniAppSessionPool.v261BridgeShimJavaScript.contains("!navigator.modelContext"))

        // Fix #6: Navigation failure surfaces error, immediately settles pending WebMCP callbacks,
        // and explicit Reload uses `.reloadIgnoringLocalCacheData`
        var settledError: String? = nil
        _ = session.registerPendingWebMcpFailureHandler { msg in
            settledError = msg
        }
        var reportedError: String? = nil
        session.onNavigationErrorChanged = { msg in
            reportedError = msg
        }
        let fakeNetError = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorCannotConnectToHost,
            userInfo: [NSLocalizedDescriptionKey: "Could not connect to server"]
        )
        session.navigationDelegate.webView(session.webView, didFailProvisionalNavigation: nil, withError: fakeNetError)
        XCTAssertEqual(session.lastNavigationError, "Could not connect to server")
        XCTAssertEqual(reportedError, "Could not connect to server")
        XCTAssertEqual(settledError, "Could not connect to server")

        session.reloadIgnoringLocalCache()
        XCTAssertNil(session.lastNavigationError)
        XCTAssertNil(reportedError)
        XCTAssertEqual(session.lastReloadCachePolicy, .reloadIgnoringLocalCacheData)

        // Fix #7: Hardened HTML CSP permits `'wasm-unsafe-eval'` while blocking network egress
        let hardened = FabushiMiniAppSessionPool.hardenMiniAppHTMLWithWasmCSP(
            "<!doctype html><html><head></head><body><h1>WASM</h1></body></html>"
        )
        XCTAssertTrue(hardened.contains("'wasm-unsafe-eval'"))
        XCTAssertTrue(hardened.contains("connect-src 'none'"))
        XCTAssertTrue(hardened.contains("object-src 'none'"))
    }
}
