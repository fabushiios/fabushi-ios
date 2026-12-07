import Foundation
import SwiftUI
import XCTest
@testable import Fabushi

@MainActor
final class FabushiMilestoneBIntegrationTests: XCTestCase, @unchecked Sendable {
    private func makeTempDir(_ suffix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fabushi_milestone_b_\(suffix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedKeychain(_ suffix: String) -> FabushiKeychainStore {
        FabushiKeychainStore(
            service: "com.ombhrum.fabushi.tests.milestone_b.\(suffix).\(UUID().uuidString)",
            account: "milestone-b"
        )
    }

    func testCanonicalBootstrapRegistersAllSixConcreteModulesAndV271Factories() async throws {
        let dir = try makeTempDir("bootstrap")
        let keychain = makeIsolatedKeychain("bootstrap")
        defer {
            try? keychain.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: keychain)
        try await coordinator.start(
            appDataDirectory: dir,
            serverURL: "http://127.0.0.1:1",
            testMode: true,
            startNetworkMonitor: false
        )

        do {
            XCTAssertEqual(FabushiShellTab.allCases.count, 5, "Compact 5-tab Apple HIG contract must stay intact")
            XCTAssertEqual(FabushiRPCNamespace.allCases.count, 42, "All 42 Rust JSON-RPC namespaces must be registered")

            let registry = FabushiFeatureModuleRegistry()
            let router = ShellNavigationRouter(toastController: FabushiToastController(autoDismissEnabled: false))

            FabushiCanonicalModuleBootstrap.registerAll(
                in: registry,
                coordinator: coordinator
            )

            XCTAssertTrue(registry.auth is FabushiAuthModule)
            XCTAssertTrue(registry.security is FabushiSecurityModule)
            XCTAssertTrue(registry.messaging is FabushiMessagingModule)
            XCTAssertTrue(registry.agentStudio is FabushiAgentStudioModule)
            XCTAssertTrue(registry.platform is FabushiPlatformModule)
            XCTAssertTrue(registry.communityHub is FabushiCommunityHubModule)

            // Exercise all v2.7.1 concrete module factories through the sealed protocol interfaces
            _ = registry.agentStudio.makeWorkflowsStudioView(
                workflowId: "wf_smoke",
                coordinator: coordinator,
                router: router
            )
            _ = registry.agentStudio.makeWorkflowsStudioView(
                coordinator: coordinator,
                router: router
            )
            _ = registry.platform.makeBillingCenterView(
                initialSection: "plans",
                coordinator: coordinator,
                router: router
            )
            _ = registry.platform.makeBillingCenterView(
                coordinator: coordinator,
                router: router
            )
            _ = registry.platform.makeConnectProviderSheet(
                coordinator: coordinator,
                router: router
            )
            _ = registry.platform.makeUsageRingsWidget(
                coordinator: coordinator,
                router: router
            )
            _ = registry.platform.makeOfflineFappStoreView(
                appId: "com.fabushi.demo",
                coordinator: coordinator,
                router: router
            )
            _ = registry.platform.makeOfflineFappStoreView(
                coordinator: coordinator,
                router: router
            )
            _ = registry.communityHub.makeCommunityFeedView(
                initialTab: "discover",
                postId: "post_1",
                coordinator: coordinator,
                router: router
            )
            _ = registry.communityHub.makeContentHubView(
                initialCategory: "books",
                itemId: "book_1",
                coordinator: coordinator,
                router: router
            )
            _ = registry.communityHub.makeMyCreationsView(
                coordinator: coordinator,
                router: router
            )

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }

    func testV271DeepLinkParsingRoutingCompactModalDismissalAndAccountScopeReset() async throws {
        // 1. Deep-link parser coverage for all Milestone B routes
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://workflows"))),
            .route(.workflows(workflowId: nil))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://workflows/wf_daily_digest"))),
            .route(.workflows(workflowId: "wf_daily_digest"))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://community"))),
            .route(.community(tab: nil, postId: nil))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://community/following/post_42"))),
            .route(.community(tab: "following", postId: "post_42"))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://hub"))),
            .route(.contentHub(category: nil, itemId: nil))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://content-hub/books/book_9"))),
            .route(.contentHub(category: "books", itemId: "book_9"))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://creations"))),
            .route(.contentHub(category: "creations", itemId: nil))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://billing"))),
            .route(.billing(section: nil))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://billing/plans"))),
            .route(.billing(section: "plans"))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://usage"))),
            .route(.billing(section: "usage"))
        )

        let dir = try makeTempDir("routing")
        let keychain = makeIsolatedKeychain("routing")
        defer {
            try? keychain.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: keychain)
        try await coordinator.start(
            appDataDirectory: dir,
            serverURL: "http://127.0.0.1:1",
            testMode: true,
            startNetworkMonitor: false
        )

        do {
            _ = try await coordinator.setAuthSession(
                FabushiSessionAuthParams(
                    userId: 9271,
                    username: "milestone_b_user",
                    sessionId: "sess-mb-9271",
                    token: "tok-mb-9271"
                )
            )

            let router = ShellNavigationRouter(toastController: FabushiToastController(autoDismissEnabled: false))
            _ = router.handleAccountScopeChange(
                generation: coordinator.accountScopeGeneration,
                coordinator: coordinator
            )

            // Anchor underlying workspace route at chat 501
            router.navigate(to: .chats(chatId: 501, messageId: nil), coordinator: coordinator)
            XCTAssertEqual(router.lastWorkspaceRoute, .chats(chatId: 501, messageId: nil))

            // Open each Milestone B surface via fabushi:// deep link & verify compact sheet vs iPad stage behavior
            let deepLinks: [(String, ShellRoute)] = [
                ("fabushi://workflows/wf_1", .workflows(workflowId: "wf_1")),
                ("fabushi://community/discover/p_7", .community(tab: "discover", postId: "p_7")),
                ("fabushi://hub/music/track_3", .contentHub(category: "music", itemId: "track_3")),
                ("fabushi://creations", .contentHub(category: "creations", itemId: nil)),
                ("fabushi://billing/usage", .billing(section: "usage")),
            ]

            for (rawURL, expectedRoute) in deepLinks {
                let parsedURL = try XCTUnwrap(URL(string: rawURL))
                XCTAssertTrue(router.handleOpenURL(parsedURL, coordinator: coordinator))
                XCTAssertEqual(router.activeRoute, expectedRoute)
                XCTAssertEqual(coordinator.activeRoute, expectedRoute)
                XCTAssertTrue(router.isSecondarySurfacePresented)
                XCTAssertTrue(
                    router.hasBlockingOverlay(isCompact: true),
                    "Compact iPhone must treat \(rawURL) modal sheet as blocking chat-scoped toasts"
                )
                XCTAssertFalse(
                    router.hasBlockingOverlay(isCompact: false),
                    "Regular iPad presents \(rawURL) inline in detail stage, not as a blocking modal"
                )

                router.dismissActiveModalSheet(
                    coordinator: coordinator,
                    dismissCompactSecondarySurface: true
                )
                XCTAssertEqual(router.activeRoute, .chats(chatId: 501, messageId: nil))
                XCTAssertEqual(coordinator.activeRoute, .chats(chatId: 501, messageId: nil))
                XCTAssertFalse(router.isSecondarySurfacePresented)
            }

            // Account scope generation advance must clear all Milestone B secondary presentation flags
            router.navigate(to: .community(tab: "following", postId: "p_99"), coordinator: coordinator)
            XCTAssertTrue(router.isCommunityPresented)
            let nextGen = try await coordinator.clearLocalSession()
            XCTAssertTrue(router.handleAccountScopeChange(generation: nextGen, coordinator: coordinator))
            XCTAssertFalse(router.isWorkflowsPresented)
            XCTAssertFalse(router.isCommunityPresented)
            XCTAssertFalse(router.isContentHubPresented)
            XCTAssertFalse(router.isBillingPresented)
            XCTAssertNil(router.presentedWorkflowId)
            XCTAssertNil(router.presentedCommunityTab)
            XCTAssertNil(router.presentedCommunityPostId)
            XCTAssertNil(router.presentedContentHubCategory)
            XCTAssertNil(router.presentedContentHubItemId)
            XCTAssertNil(router.presentedBillingSection)
            XCTAssertEqual(router.activeRoute, .chats(chatId: nil, messageId: nil))

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }

    func testV271SettingsRootPreserves26SectionsAndWiresAdaptiveShell() async throws {
        let dir = try makeTempDir("settings_shell")
        let keychain = makeIsolatedKeychain("settings_shell")
        defer {
            try? keychain.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: keychain)
        try await coordinator.start(
            appDataDirectory: dir,
            serverURL: "http://127.0.0.1:1",
            testMode: true,
            startNetworkMonitor: false
        )

        do {
            XCTAssertEqual(
                FabushiSettingsSectionType.allCases.count,
                26,
                "Canonical 26-section Settings taxonomy must remain intact alongside v2.7.1 Ecosystem entries"
            )

            let registry = FabushiFeatureModuleRegistry()
            FabushiCanonicalModuleBootstrap.registerAll(in: registry, coordinator: coordinator)
            let router = ShellNavigationRouter(toastController: FabushiToastController(autoDismissEnabled: false))
            let theme = FabushiTheme()

            let settingsView = registry.platform.makeSettingsRootView(
                initialSection: nil,
                coordinator: coordinator,
                router: router
            )
            let shellView = FabushiAdaptiveShellView(
                coordinator: coordinator,
                theme: theme,
                router: router,
                registry: registry
            )
            _ = (settingsView, shellView)
            XCTAssertTrue(registry.platform is FabushiPlatformModule)
            XCTAssertTrue(registry.communityHub is FabushiCommunityHubModule)

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }

    func testV271LocalizationKeysHaveBilingualParity() {
        let requiredKeys = [
            "hig.v271.billingCenter",
            "hig.v271.browser",
            "hig.v271.community",
            "hig.v271.connectProviders",
            "hig.v271.contentHub",
            "hig.v271.explore",
            "hig.v271.myCreations",
            "hig.v271.offlineFappStore",
            "hig.v271.workflows",
            "hig.v271.workspaceSection",
        ]
        for key in requiredKeys {
            let en = FabushiLocale.en.localized(key, bundle: .main)
            let zh = FabushiLocale.zhHans.localized(key, bundle: .main)
            XCTAssertFalse(en.isEmpty, "Missing en localization for \(key)")
            XCTAssertFalse(zh.isEmpty, "Missing zh-Hans localization for \(key)")
            XCTAssertNotEqual(en, key, "en localization fell back to raw key \(key)")
            XCTAssertNotEqual(zh, key, "zh-Hans localization fell back to raw key \(key)")
            XCTAssertNotEqual(en, zh, "en and zh-Hans must differ for \(key)")
        }
    }
}
