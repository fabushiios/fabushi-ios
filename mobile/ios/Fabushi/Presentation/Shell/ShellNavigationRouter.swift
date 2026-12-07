import Foundation
import Observation
import SwiftUI

// MARK: - Canonical 5-Tab Shell Identifiers (1:1 E2E Accessibility Contract)

/// Primary adaptive shell navigation destinations matching `FabushiAccessibilityIDs.Shell.tab*`.
public enum FabushiShellTab: String, CaseIterable, Hashable, Sendable, Identifiable {
    case chats
    case contacts
    case studio
    case remote
    case settings

    public var id: String { rawValue }

    public var accessibilityIdentifier: String {
        switch self {
        case .chats: return FabushiAccessibilityIDs.Shell.tabChats
        case .contacts: return FabushiAccessibilityIDs.Shell.tabContacts
        case .studio: return FabushiAccessibilityIDs.Shell.tabStudio
        case .remote: return FabushiAccessibilityIDs.Shell.tabRemote
        case .settings: return FabushiAccessibilityIDs.Shell.tabSettings
        }
    }

    public var systemImage: String {
        switch self {
        case .chats: return "bubble.left.and.bubble.right.fill"
        case .contacts: return "person.2.fill"
        case .studio: return "sparkles.rectangle.stack.fill"
        case .remote: return "desktopcomputer"
        case .settings: return "gearshape.fill"
        }
    }

    public var localizationKey: String {
        switch self {
        case .chats: return "hig.tab.chats"
        case .contacts: return "hig.tab.contacts"
        case .studio: return "hig.tab.studio"
        case .remote: return "hig.tab.remote"
        case .settings: return "hig.tab.settings"
        }
    }
}

// MARK: - Inspector & Floating Overlay Contracts (`PROJECT.md § Interface Contracts #3`)

public enum InspectorTarget: Equatable, Hashable, Sendable {
    case user(peerId: Int64)
    case group(chatId: Int64)
    case bot(botId: Int64, chatId: Int64?)
    case chat(chatId: Int64)
}

public struct MiniAppPipOverlayState: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let botUsername: String?
    public let statusText: String?

    public init(id: String, title: String, botUsername: String? = nil, statusText: String? = nil) {
        self.id = id
        self.title = title
        self.botUsername = botUsername
        self.statusText = statusText
    }
}

public struct CallPipOverlayState: Identifiable, Sendable, Equatable {
    public let id: String
    public let peerTitle: String
    public let stateText: String
    public let isMuted: Bool

    public init(id: String, peerTitle: String, stateText: String, isMuted: Bool = false) {
        self.id = id
        self.peerTitle = peerTitle
        self.stateText = stateText
        self.isMuted = isMuted
    }
}

public struct RemoteControlStatusState: Identifiable, Sendable, Equatable {
    public let id: String
    public let nodeName: String
    public let controllerLabel: String

    public init(id: String, nodeName: String, controllerLabel: String) {
        self.id = id
        self.nodeName = nodeName
        self.controllerLabel = controllerLabel
    }
}

// MARK: - `fabushi://` Deep Link Parser

public enum ShellDeepLinkDestination: Sendable, Equatable {
    case route(ShellRoute)
    case contacts
    case authCallback(action: String, queryItems: [String: String])
}

public enum ShellDeepLinkParser: Sendable {
    public static func parse(_ url: URL) -> ShellDeepLinkDestination? {
        guard let scheme = url.scheme?.lowercased(), scheme == "fabushi" else {
            return nil
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = (components?.host ?? url.host ?? "").lowercased()
        let pathParts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        var queryMap: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            if let value = item.value {
                queryMap[item.name] = value
            }
        }

        let primarySegment: String
        let remainingSegments: [String]
        if !host.isEmpty {
            primarySegment = host
            remainingSegments = pathParts
        } else if let first = pathParts.first?.lowercased() {
            primarySegment = first
            remainingSegments = Array(pathParts.dropFirst())
        } else {
            return nil
        }

        switch primarySegment {
        case "chat", "chats":
            let chatId = remainingSegments.first.flatMap(Int64.init)
                ?? queryMap["chatId"].flatMap(Int64.init)
            let messageId = queryMap["messageId"].flatMap(Int64.init)
                ?? queryMap["message_id"].flatMap(Int64.init)
            return .route(.chats(chatId: chatId, messageId: messageId))

        case "compose", "new":
            return .route(.compose)

        case "contacts":
            return .contacts

        case "studio", "agent-studio", "agentstudio":
            let tab = remainingSegments.first ?? queryMap["tab"]
            return .route(.agentStudio(tab: tab))

        case "calls", "call":
            return .route(.calls)

        case "remote", "computer", "computers":
            let nodeId = remainingSegments.first ?? queryMap["nodeId"] ?? queryMap["node_id"]
            return .route(.remoteComputer(nodeId: nodeId))

        case "miniapp", "miniapps":
            let id = remainingSegments.first ?? queryMap["id"]
            return .route(.miniApp(id: id))

        case "browser", "web":
            let rawURL = queryMap["url"]
                ?? (remainingSegments.isEmpty ? nil : remainingSegments.joined(separator: "/"))
            let trimmed = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedURL = (trimmed?.isEmpty == false) ? trimmed : nil
            return .route(.browser(url: resolvedURL))

        case "settings":
            let section = remainingSegments.first ?? queryMap["section"]
            return .route(.settings(section: section))

        case "workflow", "workflows":
            let workflowId = remainingSegments.first
                ?? queryMap["workflowId"]
                ?? queryMap["workflow_id"]
                ?? queryMap["id"]
            return .route(.workflows(workflowId: workflowId))

        case "community", "feed":
            let tab = remainingSegments.first ?? queryMap["tab"]
            let postId = (remainingSegments.count > 1 ? remainingSegments[1] : nil)
                ?? queryMap["postId"]
                ?? queryMap["post_id"]
            return .route(.community(tab: tab, postId: postId))

        case "hub", "content-hub", "contenthub", "catalog", "creations":
            let category = primarySegment == "creations"
                ? "creations"
                : (remainingSegments.first ?? queryMap["category"] ?? queryMap["section"])
            let itemId = (remainingSegments.count > 1 ? remainingSegments[1] : nil)
                ?? queryMap["itemId"]
                ?? queryMap["item_id"]
                ?? queryMap["id"]
            return .route(.contentHub(category: category, itemId: itemId))

        case "billing", "subscription", "plans", "usage":
            let section = primarySegment == "usage"
                ? "usage"
                : (remainingSegments.first ?? queryMap["section"])
            return .route(.billing(section: section))

        case "auth":
            let action = remainingSegments.first ?? "callback"
            return .authCallback(action: action, queryItems: queryMap)

        default:
            return nil
        }
    }
}

// MARK: - Unified Adaptive Shell Router

/// Canonical `@MainActor @Observable` router two-way synchronized with `FabushiCoordinator.activeRoute`,
/// managing adaptive sidebar/tab navigation, 3-way inspector state, floating PiP/call/remote overlays,
/// two-layer toast controller, `fabushi://` deep links, and generation-fenced account-switch resets.
@MainActor
@Observable
public final class ShellNavigationRouter {
    public var activeTab: FabushiShellTab = .chats
    public private(set) var activeRoute: ShellRoute = .chats(chatId: nil, messageId: nil)
    public private(set) var lastWorkspaceRoute: ShellRoute = .chats(chatId: nil, messageId: nil)
    public var isSidebarCollapsed: Bool = false

    public private(set) var inspectorTarget: InspectorTarget?
    public var isInspectorPresented: Bool = false {
        didSet {
            if !isInspectorPresented {
                inspectorTarget = nil
            }
        }
    }

    public var isAccountSwitcherPresented: Bool = false {
        didSet {
            if isAccountSwitcherPresented {
                toastController.clearAllChatScopedToasts()
            }
        }
    }
    public var isCallsSheetPresented: Bool = false {
        didSet {
            if isCallsSheetPresented {
                toastController.clearAllChatScopedToasts()
            }
        }
    }
    public var presentedMiniAppId: String? {
        didSet {
            if presentedMiniAppId != nil {
                toastController.clearAllChatScopedToasts()
            }
        }
    }
    public var isBrowserPresented: Bool = false {
        didSet {
            if isBrowserPresented {
                toastController.clearAllChatScopedToasts()
            }
        }
    }
    public var presentedBrowserURL: String?

    public var isWorkflowsPresented: Bool = false {
        didSet {
            if isWorkflowsPresented {
                toastController.clearAllChatScopedToasts()
            }
        }
    }
    public var presentedWorkflowId: String?

    public var isCommunityPresented: Bool = false {
        didSet {
            if isCommunityPresented {
                toastController.clearAllChatScopedToasts()
            }
        }
    }
    public var presentedCommunityTab: String?
    public var presentedCommunityPostId: String?

    public var isContentHubPresented: Bool = false {
        didSet {
            if isContentHubPresented {
                toastController.clearAllChatScopedToasts()
            }
        }
    }
    public var presentedContentHubCategory: String?
    public var presentedContentHubItemId: String?

    public var isBillingPresented: Bool = false {
        didSet {
            if isBillingPresented {
                toastController.clearAllChatScopedToasts()
            }
        }
    }
    public var presentedBillingSection: String?

    public var isSecondarySurfacePresented: Bool {
        isBrowserPresented
            || isWorkflowsPresented
            || isCommunityPresented
            || isContentHubPresented
            || isBillingPresented
    }

    /// Runtime passcode lock policy and lock state (initialized from `launchConfiguration.requirePasscode`,
    /// writable by M2b Security when user enables/disables passcode at runtime).
    public var isPasscodeLockEnabled: Bool
    public var isPasscodeLocked: Bool

    public var activeMiniAppPip: MiniAppPipOverlayState?
    public var activeCallPip: CallPipOverlayState?
    public var activeRemoteControlStatus: RemoteControlStatusState?

    public var activeDeepLinkBannerText: String?
    public private(set) var pendingDeepLinkURL: URL?
    public private(set) var lastAuthCallbackURL: URL?
    public var activeProviderErrorMessage: String?

    /// Onboarding hold flags preventing Shell/AccountSwitcher from tearing down `FabushiAuthWizardView`
    /// while Split-Key V2 vault initialization and one-time Emergency Kit backup are active (D4).
    public private(set) var isHoldingPrimaryAuthGate: Bool = false
    public private(set) var isHoldingAddAccountGate: Bool = false

    /// Persistent one-time Emergency Kit surfaced non-blockingly in the authenticated Shell banner
    /// after silent login vault bootstrap or Legacy V1 -> Split-Key V2 upgrade (D4).
    public var pendingEmergencyKit: String? {
        didSet {
            if pendingEmergencyKit == nil {
                pendingEmergencyKitAccountId = nil
            }
        }
    }
    @ObservationIgnored public private(set) var pendingEmergencyKitAccountId: String?

    public let toastController: FabushiToastController
    public private(set) var observedGeneration: UInt64 = 1
    public private(set) var lastPasscodeLockTransitionGeneration: UInt64 = 0
    public private(set) var lastScenePhase: ScenePhase = .active

    public init(
        toastController: FabushiToastController = FabushiToastController(),
        isPasscodeLockEnabled: Bool = false
    ) {
        self.toastController = toastController
        self.isPasscodeLockEnabled = isPasscodeLockEnabled
        self.isPasscodeLocked = isPasscodeLockEnabled
    }

    public var activeChatId: Int64? {
        if case .chats(let chatId, _) = activeRoute {
            return chatId
        }
        return nil
    }

    // MARK: - Navigation & Coordinator Bidirectional Sync

    public func selectTab(_ tab: FabushiShellTab, coordinator: FabushiCoordinator) {
        let wasAlreadyOnChatsTab = activeTab == .chats
        let previousChatId = activeChatId
        activeTab = tab

        let targetRoute: ShellRoute
        switch tab {
        case .chats:
            // Re-tapping the already-active Chats tab while inside a conversation or compose
            // pops back to the root chat list cleanly (matching native Apple HIG TabView behavior).
            if wasAlreadyOnChatsTab && (previousChatId != nil || activeRoute == .compose) {
                targetRoute = .chats(chatId: nil, messageId: nil)
            } else {
                targetRoute = .chats(chatId: previousChatId, messageId: nil)
            }
        case .contacts:
            // Leaving an active conversation or modal sheet to the Contacts tab clears chat-scoped
            // toasts and dismisses any active modal sheet flags and stale inspector state without
            // discarding the underlying chat route until a specific peer is opened.
            if let old = previousChatId {
                toastController.clearToasts(forChatId: old)
            }
            clearModalSheetFlags()
            dismissInspector()
            switch activeRoute {
            case .calls, .miniApp, .browser, .workflows, .community, .contentHub, .billing:
                restoreLastWorkspaceRouteKeepingActiveTab(coordinator: coordinator)
            default:
                break
            }
            return
        case .studio:
            targetRoute = .agentStudio(tab: nil)
        case .remote:
            targetRoute = .remoteComputer(nodeId: nil)
        case .settings:
            targetRoute = .settings(section: nil)
        }

        navigate(to: targetRoute, coordinator: coordinator)
    }

    /// Pops from an active conversation or compose screen back to the root chat list,
    /// synchronously purging any chat-scoped Layer 1 / Layer 2 toasts.
    public func navigateBackToChatList(coordinator: FabushiCoordinator) {
        navigate(to: .chats(chatId: nil, messageId: nil), coordinator: coordinator)
    }

    public func navigate(to route: ShellRoute, coordinator: FabushiCoordinator) {
        let previousChatId = activeChatId
        clearChatScopedToastsIfLeavingChat(previousChatId: previousChatId, destination: route)

        activeRoute = route
        if coordinator.activeRoute != route {
            coordinator.activeRoute = route
        }
        applyTabAndModalState(for: route)
    }

    public func syncFromCoordinator(_ coordinator: FabushiCoordinator) {
        let incoming = coordinator.activeRoute
        guard incoming != activeRoute else { return }

        let previousChatId = activeChatId
        clearChatScopedToastsIfLeavingChat(previousChatId: previousChatId, destination: incoming)

        activeRoute = incoming
        applyTabAndModalState(for: incoming)
    }

    /// Dismisses active modal sheets and restores `activeRoute` & `coordinator.activeRoute`
    /// back to `lastWorkspaceRoute` whenever dismissing `.calls`, `.miniApp`, compact `.browser`,
    /// or compact v2.7.1 secondary surfaces (`.workflows`, `.community`, `.contentHub`, `.billing`).
    public func dismissActiveModalSheet(
        coordinator: FabushiCoordinator,
        dismissCompactInspector: Bool = false,
        dismissCompactBrowser: Bool = false,
        dismissCompactSecondarySurface: Bool = false
    ) {
        let hadAccountSwitcher = isAccountSwitcherPresented
        isAccountSwitcherPresented = false
        presentedMiniAppId = nil
        isCallsSheetPresented = false
        if dismissCompactInspector {
            dismissInspector()
        }

        switch activeRoute {
        case .calls, .miniApp:
            let restored = lastWorkspaceRoute
            activeRoute = restored
            if coordinator.activeRoute != restored {
                coordinator.activeRoute = restored
            }
            applyTabAndModalState(for: restored)
        case .browser where dismissCompactBrowser || dismissCompactSecondarySurface || !hadAccountSwitcher:
            isBrowserPresented = false
            presentedBrowserURL = nil
            let restored = lastWorkspaceRoute
            activeRoute = restored
            if coordinator.activeRoute != restored {
                coordinator.activeRoute = restored
            }
            applyTabAndModalState(for: restored)
        case .workflows, .community, .contentHub, .billing
            where dismissCompactSecondarySurface || !hadAccountSwitcher:
            clearSecondarySurfaceFlags()
            let restored = lastWorkspaceRoute
            activeRoute = restored
            if coordinator.activeRoute != restored {
                coordinator.activeRoute = restored
            }
            applyTabAndModalState(for: restored)
        default:
            break
        }
    }

    public func openInspector(for target: InspectorTarget) {
        inspectorTarget = target
        isInspectorPresented = true
    }

    public func dismissInspector() {
        isInspectorPresented = false
        inspectorTarget = nil
    }

    public func toggleSidebar() {
        isSidebarCollapsed.toggle()
    }

    public func dismissDeepLinkBanner() {
        activeDeepLinkBannerText = nil
    }

    public func dismissProviderErrorCard() {
        activeProviderErrorMessage = nil
    }

    // MARK: - Auth Onboarding Hold & Persistent Emergency Kit Banner (D4)

    public func beginAuthOnboardingHold(isAddAccount: Bool) {
        if isAddAccount {
            isHoldingAddAccountGate = true
        } else {
            isHoldingPrimaryAuthGate = true
        }
    }

    public func endAuthOnboardingHold(isAddAccount: Bool) {
        if isAddAccount {
            isHoldingAddAccountGate = false
        } else {
            isHoldingPrimaryAuthGate = false
        }
    }

    public func presentPendingEmergencyKit(_ emergencyKit: String, forAccountId accountId: String?) {
        let trimmed = emergencyKit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let rawAccountId = accountId else { return }
        let trimmedAccountId = rawAccountId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccountId.isEmpty else { return }
        pendingEmergencyKit = trimmed
        pendingEmergencyKitAccountId = trimmedAccountId
    }

    public func acknowledgePendingEmergencyKit() {
        pendingEmergencyKit = nil
        pendingEmergencyKitAccountId = nil
    }

    // MARK: - Runtime Passcode Lock Hooks (M2b Security Integration)

    public func engagePasscodeLockIfEnabled() {
        if isPasscodeLockEnabled {
            isPasscodeLocked = true
            toastController.clearAllChatScopedToasts()
        }
    }

    /// Engages passcode lock at most once per `accountScopeGeneration` auth transition so
    /// asynchronous post-login vault bootstrap cannot re-lock a session the user already unlocked.
    @discardableResult
    public func engagePasscodeLockIfEnabledForGeneration(_ generation: UInt64) -> Bool {
        guard isPasscodeLockEnabled else { return false }
        guard generation > lastPasscodeLockTransitionGeneration else { return false }
        lastPasscodeLockTransitionGeneration = generation
        isPasscodeLocked = true
        toastController.clearAllChatScopedToasts()
        return true
    }

    @discardableResult
    public func unlockPasscode(coordinator: FabushiCoordinator) -> Bool {
        isPasscodeLocked = false
        return replayPendingDeepLinkIfReady(coordinator: coordinator)
    }

    // MARK: - Blocking Overlay & Chat-Scoped Toast Reconciliation (v1.6.10 M2-D1 / M2-D3)

    /// Returns true whenever a blocking modal overlay or lock screen obscures the chat stage
    /// (passcode lock, primary/add-account onboarding hold, account switcher, calls sheet,
    /// mini app sheet, compact secondary surface sheet, or compact iPhone inspector sheet).
    public func hasBlockingOverlay(isCompact: Bool) -> Bool {
        if isPasscodeLocked || isHoldingPrimaryAuthGate || isHoldingAddAccountGate {
            return true
        }
        if isAccountSwitcherPresented || isCallsSheetPresented || presentedMiniAppId != nil {
            return true
        }
        if isCompact && (isInspectorPresented || isSecondarySurfacePresented) {
            return true
        }
        return false
    }

    /// Returns true iff `chatId` is currently the active visible chat stage with no blocking
    /// overlay and an authenticated session.
    public func isChatVisibleForToast(
        _ chatId: Int64,
        coordinator: FabushiCoordinator,
        isCompact: Bool
    ) -> Bool {
        guard coordinator.authState != .unauthenticated else { return false }
        guard !hasBlockingOverlay(isCompact: isCompact) else { return false }
        guard activeTab == .chats else { return false }
        guard case .chats(let currentChatId, _) = activeRoute, currentChatId == chatId else {
            return false
        }
        return true
    }

    /// Reconciles active and queued chat-scoped toasts against current visibility and blocking
    /// overlay state, purging chat-scoped toasts whenever the target chat is obscured while
    /// preserving unscoped non-chat toasts (`scopeChatId == nil`).
    public func reconcileChatScopedToasts(
        coordinator: FabushiCoordinator,
        isCompact: Bool
    ) {
        if coordinator.authState == .unauthenticated
            || hasBlockingOverlay(isCompact: isCompact)
            || activeTab != .chats {
            toastController.clearAllChatScopedToasts()
            return
        }
        guard case .chats(let visibleChatId, _) = activeRoute, let visibleChatId else {
            toastController.clearAllChatScopedToasts()
            return
        }
        if let stage = toastController.stagePill,
           let stageChatId = stage.scopeChatId,
           stageChatId != visibleChatId {
            toastController.clearToasts(forChatId: stageChatId)
        }
        let staleWindowChatIds = Set(
            ([toastController.windowBanner].compactMap { $0 } + toastController.windowQueue)
                .compactMap(\.scopeChatId)
                .filter { $0 != visibleChatId }
        )
        for staleChatId in staleWindowChatIds {
            toastController.clearToasts(forChatId: staleChatId)
        }
    }

    /// Emits a chat-scoped toast ONLY when `chatId` is visibly foregrounded without a blocking overlay.
    @discardableResult
    public func showChatToastIfVisible(
        _ rawMessage: String,
        chatId: Int64,
        coordinator: FabushiCoordinator,
        isCompact: Bool,
        isError: Bool? = nil,
        durationSeconds: TimeInterval = FabushiToastController.defaultWindowDurationSeconds
    ) -> Bool {
        guard isChatVisibleForToast(chatId, coordinator: coordinator, isCompact: isCompact) else {
            return false
        }
        toastController.showChatToast(
            rawMessage,
            chatId: chatId,
            isError: isError,
            durationSeconds: durationSeconds
        )
        return true
    }

    // MARK: - Deep Link Handling (`fabushi://`)

    /// Returns and clears the most recent `fabushi://auth/...` callback URL so OAuth/Alipay
    /// callbacks are consumed exactly once and retries re-trigger SwiftUI observation cleanly.
    @discardableResult
    public func consumeLastAuthCallbackURL() -> URL? {
        let url = lastAuthCallbackURL
        lastAuthCallbackURL = nil
        return url
    }

    @discardableResult
    public func handleOpenURL(_ url: URL, coordinator: FabushiCoordinator) -> Bool {
        guard let destination = ShellDeepLinkParser.parse(url) else {
            return false
        }

        if case .authCallback = destination {
            lastAuthCallbackURL = url
            return true
        }

        let isReadyForShellNavigation = coordinator.isStarted
            && coordinator.authState != .unauthenticated
            && !isHoldingPrimaryAuthGate
            && !isPasscodeLocked
        guard isReadyForShellNavigation else {
            pendingDeepLinkURL = url
            return true
        }

        let currentChatId: Int64? = activeChatId ?? {
            if case .chats(let chatId, _) = lastWorkspaceRoute {
                return chatId
            }
            return nil
        }()

        pendingDeepLinkURL = nil
        switch destination {
        case .route(let route):
            if case .chats(let targetChatId, _) = route,
               targetChatId == nil || targetChatId != currentChatId {
                dismissInspector()
            }
            navigate(to: route, coordinator: coordinator)
        case .contacts:
            selectTab(.contacts, coordinator: coordinator)
        case .authCallback:
            break
        }

        activeDeepLinkBannerText = url.absoluteString
        return true
    }

    /// Replays a deferred deep link ONLY when started, authenticated, not holding onboarding, and NOT passcode-locked.
    /// Reconciles `coordinator.accountScopeGeneration` strictly BEFORE replaying so a delayed
    /// SwiftUI `.onChange(of: coordinator.accountScopeGeneration)` tick can never wipe the
    /// newly replayed route or deep-link banner.
    @discardableResult
    public func replayPendingDeepLinkIfReady(coordinator: FabushiCoordinator) -> Bool {
        guard coordinator.isStarted,
              coordinator.authState != .unauthenticated,
              !isHoldingPrimaryAuthGate,
              !isPasscodeLocked
        else {
            return false
        }

        if coordinator.accountScopeGeneration > observedGeneration {
            _ = handleAccountScopeChange(
                generation: coordinator.accountScopeGeneration,
                coordinator: coordinator
            )
        }

        guard let pending = pendingDeepLinkURL else {
            return false
        }
        pendingDeepLinkURL = nil
        return handleOpenURL(pending, coordinator: coordinator)
    }

    // MARK: - Generation-Fenced Account Switch & Logout Reset

    /// Resets transient navigation, inspector, overlay, and toast state when `generation` advances.
    /// Rejects stale generations (`generation <= observedGeneration`) without mutating state.
    /// Preserves `pendingDeepLinkURL` so pre-auth / cold-start deep links can replay immediately after,
    /// preserves `isAccountSwitcherPresented` while `.addAccount` Emergency Kit onboarding is held, and
    /// preserves `pendingEmergencyKit` for the same authenticated account until explicitly acknowledged.
    @discardableResult
    public func handleAccountScopeChange(
        generation: UInt64,
        coordinator: FabushiCoordinator
    ) -> Bool {
        guard generation > observedGeneration else {
            return false
        }
        observedGeneration = generation

        if coordinator.authState == .unauthenticated {
            isHoldingPrimaryAuthGate = false
            isHoldingAddAccountGate = false
            acknowledgePendingEmergencyKit()
        } else if pendingEmergencyKit != nil,
                  (pendingEmergencyKitAccountId == nil || coordinator.activeAccountId != pendingEmergencyKitAccountId) {
            acknowledgePendingEmergencyKit()
        }

        toastController.clearAll()
        inspectorTarget = nil
        isInspectorPresented = false
        if !isHoldingAddAccountGate {
            isAccountSwitcherPresented = false
        }
        isCallsSheetPresented = false
        presentedMiniAppId = nil
        clearSecondarySurfaceFlags()
        activeMiniAppPip = nil
        activeCallPip = nil
        activeRemoteControlStatus = nil
        activeDeepLinkBannerText = nil
        activeProviderErrorMessage = nil

        activeTab = .chats
        let defaultRoute: ShellRoute = .chats(chatId: nil, messageId: nil)
        activeRoute = defaultRoute
        lastWorkspaceRoute = defaultRoute
        if coordinator.activeRoute != defaultRoute {
            coordinator.activeRoute = defaultRoute
        }
        return true
    }

    /// Preserves floating PiP / Call / Remote Control overlays across background/foreground transitions (`T3_06`).
    public func handleScenePhaseChange(_ phase: ScenePhase) {
        lastScenePhase = phase
    }

    private func clearChatScopedToastsIfLeavingChat(
        previousChatId: Int64?,
        destination route: ShellRoute
    ) {
        guard let old = previousChatId else { return }
        if case .chats(let newChatId, _) = route, newChatId == old {
            return
        }
        toastController.clearToasts(forChatId: old)
    }

    private func clearSecondarySurfaceFlags() {
        isBrowserPresented = false
        presentedBrowserURL = nil
        isWorkflowsPresented = false
        presentedWorkflowId = nil
        isCommunityPresented = false
        presentedCommunityTab = nil
        presentedCommunityPostId = nil
        isContentHubPresented = false
        presentedContentHubCategory = nil
        presentedContentHubItemId = nil
        isBillingPresented = false
        presentedBillingSection = nil
    }

    private func clearModalSheetFlags() {
        isCallsSheetPresented = false
        presentedMiniAppId = nil
        clearSecondarySurfaceFlags()
        isAccountSwitcherPresented = false
    }

    private func restoreLastWorkspaceRouteKeepingActiveTab(coordinator: FabushiCoordinator) {
        let restored = lastWorkspaceRoute
        activeRoute = restored
        if coordinator.activeRoute != restored {
            coordinator.activeRoute = restored
        }
    }

    private func applyTabAndModalState(for route: ShellRoute) {
        switch route {
        case .chats(let chatId, _):
            activeTab = .chats
            lastWorkspaceRoute = route
            clearModalSheetFlags()
            if chatId == nil {
                dismissInspector()
            }
        case .compose:
            activeTab = .chats
            lastWorkspaceRoute = route
            clearModalSheetFlags()
            dismissInspector()
        case .agentStudio:
            activeTab = .studio
            lastWorkspaceRoute = route
            clearModalSheetFlags()
            dismissInspector()
        case .remoteComputer:
            activeTab = .remote
            lastWorkspaceRoute = route
            clearModalSheetFlags()
            dismissInspector()
        case .settings:
            activeTab = .settings
            lastWorkspaceRoute = route
            clearModalSheetFlags()
            dismissInspector()
        case .calls:
            clearModalSheetFlags()
            dismissInspector()
            isCallsSheetPresented = true
        case .miniApp(let id):
            clearModalSheetFlags()
            dismissInspector()
            presentedMiniAppId = id ?? "catalog"
        case .browser(let url):
            clearModalSheetFlags()
            dismissInspector()
            isBrowserPresented = true
            presentedBrowserURL = url
        case .workflows(let workflowId):
            clearModalSheetFlags()
            dismissInspector()
            isWorkflowsPresented = true
            presentedWorkflowId = workflowId
        case .community(let tab, let postId):
            clearModalSheetFlags()
            dismissInspector()
            isCommunityPresented = true
            presentedCommunityTab = tab
            presentedCommunityPostId = postId
        case .contentHub(let category, let itemId):
            clearModalSheetFlags()
            dismissInspector()
            isContentHubPresented = true
            presentedContentHubCategory = category
            presentedContentHubItemId = itemId
        case .billing(let section):
            clearModalSheetFlags()
            dismissInspector()
            isBillingPresented = true
            presentedBillingSection = section
        }
    }
}
