import Foundation
import SwiftUI
import XCTest
@testable import Fabushi

@MainActor
final class FabushiMilestoneAIntegrationTests: XCTestCase, @unchecked Sendable {
    private func makeTempDir(_ suffix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fabushi_milestone_a_\(suffix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedKeychain(_ suffix: String) -> FabushiKeychainStore {
        FabushiKeychainStore(
            service: "com.ombhrum.fabushi.tests.milestone_a.\(suffix).\(UUID().uuidString)",
            account: "milestone-a"
        )
    }

    func testCanonicalBootstrapRegistersAllFiveRealModulesAndBrowserFactory() async throws {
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
            XCTAssertEqual(FabushiHostConfig.defaultServerURL, "https://connect.ombhrum.com")
            XCTAssertEqual(FabushiShellTab.allCases.count, 5)

            let registry = FabushiFeatureModuleRegistry()
            let router = ShellNavigationRouter(toastController: FabushiToastController(autoDismissEnabled: false))
            let launchConfig = FabushiLaunchConfiguration(environment: [:], arguments: [])

            FabushiCanonicalModuleBootstrap.registerAll(
                in: registry,
                coordinator: coordinator
            )

            XCTAssertTrue(registry.auth is FabushiAuthModule)
            XCTAssertTrue(registry.security is FabushiSecurityModule)
            XCTAssertTrue(registry.messaging is FabushiMessagingModule)
            XCTAssertTrue(registry.agentStudio is FabushiAgentStudioModule)
            XCTAssertTrue(registry.platform is FabushiPlatformModule)

            // Exercise live module factories through the sealed protocol interfaces
            _ = registry.auth.makeAuthGateView(
                coordinator: coordinator,
                router: router,
                launchConfiguration: launchConfig
            )
            _ = registry.security.makePrivacyBlurOverlay()
            _ = registry.messaging.makeChatSidebarView(coordinator: coordinator, router: router)
            _ = registry.agentStudio.makeAgentStudioWorkspaceView(
                initialTab: "overview",
                coordinator: coordinator,
                router: router
            )
            let browserURL = try XCTUnwrap(URL(string: "https://connect.ombhrum.com"))
            _ = registry.platform.makeBrowserWorkspaceView(
                initialURL: browserURL,
                coordinator: coordinator,
                router: router
            )
            _ = registry.platform.makeBrowserWorkspaceView(
                coordinator: coordinator,
                router: router
            )

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }

    func testBrowserDeepLinkRoutingModalDismissalAndAccountScopeReset() async throws {
        // 1. Deep-link parser coverage for fabushi://browser and fabushi://web
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://browser"))),
            .route(.browser(url: nil))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://browser?url=https%3A%2F%2Fconnect.ombhrum.com"))),
            .route(.browser(url: "https://connect.ombhrum.com"))
        )
        XCTAssertEqual(
            ShellDeepLinkParser.parse(try XCTUnwrap(URL(string: "fabushi://web?url=https://example.com/docs"))),
            .route(.browser(url: "https://example.com/docs"))
        )

        let dir = try makeTempDir("browser_routing")
        let keychain = makeIsolatedKeychain("browser_routing")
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
                    userId: 901,
                    username: "milestone_a_user",
                    sessionId: "sess-ma-901",
                    token: "tok-ma-901"
                )
            )

            let router = ShellNavigationRouter(toastController: FabushiToastController(autoDismissEnabled: false))
            _ = router.handleAccountScopeChange(
                generation: coordinator.accountScopeGeneration,
                coordinator: coordinator
            )

            // 2. Establish an active chat + inspector, then open Browser via deep link
            router.navigate(to: .chats(chatId: 42, messageId: nil), coordinator: coordinator)
            router.openInspector(for: .chat(chatId: 42))
            XCTAssertTrue(router.isInspectorPresented)

            let browserDeepLink = try XCTUnwrap(URL(string: "fabushi://browser?url=https%3A%2F%2Fconnect.ombhrum.com"))
            XCTAssertTrue(router.handleOpenURL(browserDeepLink, coordinator: coordinator))
            XCTAssertEqual(router.activeRoute, .browser(url: "https://connect.ombhrum.com"))
            XCTAssertEqual(coordinator.activeRoute, .browser(url: "https://connect.ombhrum.com"))
            XCTAssertTrue(router.isBrowserPresented)
            XCTAssertEqual(router.presentedBrowserURL, "https://connect.ombhrum.com")
            XCTAssertFalse(router.isInspectorPresented, "Opening .browser must clear prior chat inspector")
            XCTAssertTrue(router.hasBlockingOverlay(isCompact: true))
            XCTAssertFalse(router.hasBlockingOverlay(isCompact: false))

            // 3. On iPad (regular width), dismissing Account Switcher preserves active Browser stage
            router.isAccountSwitcherPresented = true
            router.dismissActiveModalSheet(
                coordinator: coordinator,
                dismissCompactInspector: false,
                dismissCompactBrowser: false
            )
            XCTAssertFalse(router.isAccountSwitcherPresented)
            XCTAssertTrue(router.isBrowserPresented)
            XCTAssertEqual(router.activeRoute, .browser(url: "https://connect.ombhrum.com"))

            // 4. Dismissing compact Browser sheet restores previous workspace chat route cleanly
            router.dismissActiveModalSheet(
                coordinator: coordinator,
                dismissCompactInspector: true,
                dismissCompactBrowser: true
            )
            XCTAssertFalse(router.isBrowserPresented)
            XCTAssertNil(router.presentedBrowserURL)
            XCTAssertEqual(router.activeRoute, .chats(chatId: 42, messageId: nil))
            XCTAssertEqual(coordinator.activeRoute, .chats(chatId: 42, messageId: nil))

            // 5. Account scope generation advance resets Browser state cleanly
            router.navigate(to: .browser(url: "https://connect.ombhrum.com"), coordinator: coordinator)
            XCTAssertTrue(router.isBrowserPresented)
            let nextGen = coordinator.accountScopeGeneration + 1
            XCTAssertTrue(router.handleAccountScopeChange(generation: nextGen, coordinator: coordinator))
            XCTAssertFalse(router.isBrowserPresented)
            XCTAssertNil(router.presentedBrowserURL)
            XCTAssertEqual(router.activeRoute, .chats(chatId: nil, messageId: nil))

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }
}
