import os
import SwiftUI
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Swift 6 `@MainActor` ASWebAuthenticationSession Coordinator

#if canImport(AuthenticationServices) && canImport(UIKit)
@MainActor
private final class FabushiWebAuthPresentationProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return keyWindow
        }
        if let firstWindow = scenes.flatMap(\.windows).first {
            return firstWindow
        }
        return ASPresentationAnchor()
    }
}

@MainActor
private final class FabushiOAuthWebSessionRunner {
    private let presentationProvider = FabushiWebAuthPresentationProvider()
    private var activeSession: ASWebAuthenticationSession?

    func authenticate(
        authorizeURL: URL,
        callbackURLScheme: String?
    ) async -> URL? {
        activeSession?.cancel()
        let callbackURL: URL? = await withCheckedContinuation { continuation in
            let settled = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (URL?) -> Void = { value in
                let shouldResume = settled.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: value)
                }
            }
            let session = ASWebAuthenticationSession(
                url: authorizeURL,
                callbackURLScheme: callbackURLScheme
            ) { url, _ in
                finish(url)
            }
            session.presentationContextProvider = presentationProvider
            session.prefersEphemeralWebBrowserSession = false
            activeSession = session
            if !session.start() {
                finish(nil)
            }
        }
        activeSession = nil
        return callbackURL
    }

    func cancel() {
        activeSession?.cancel()
        activeSession = nil
    }
}
#endif

// MARK: - Unified 5-Method Link-Subscription Connect Provider Sheet

/// Native Apple HIG sheet for linking AI provider subscriptions & managing multi-account
/// credentials:
/// - Searchable provider catalog (`Popular` / `All` + `/.well-known/opencode` org discovery)
/// - `ASWebAuthenticationSession` OAuth/PKCE + always-available **Paste-Redirect Fallback**
/// - RFC 8628 Device Flow (copy code + open verification URL + live polling)
/// - API Key & External self-hosted URL connection
/// - Multi-account activation, renaming, live verification, and revocation
@MainActor
public struct FabushiConnectProviderSheet: View {
    @State private var viewModel: FabushiBillingViewModel
    private let initialIntegrationId: String?
    private let ownsViewModel: Bool

    @State private var catalogFilter: CatalogFilter = .popular
    @State private var searchQuery: String = ""
    @State private var selectedIntegrationId: String? = nil
    @State private var selectedMethodId: String? = nil

    // Connect form fields
    @State private var accountLabelInput: String = ""
    @State private var apiKeyInput: String = ""
    @State private var externalBaseUrlInput: String = ""
    @State private var pastedRedirectInput: String = ""
    @State private var wellKnownOriginInput: String = ""
    @State private var isWellKnownExpanded: Bool = false

    // Rename credential sheet state
    @State private var renamingCredential: FabushiCredentialSummaryDto? = nil
    @State private var renameLabelDraft: String = ""

    #if canImport(AuthenticationServices) && canImport(UIKit)
    @State private var webAuthRunner = FabushiOAuthWebSessionRunner()
    #endif

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var locale: FabushiLocale { theme.locale }

    private enum CatalogFilter: String, CaseIterable, Identifiable {
        case popular
        case all
        var id: String { rawValue }
    }

    public init(
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        initialIntegrationId: String? = nil
    ) {
        self.initialIntegrationId = initialIntegrationId
        self.ownsViewModel = true
        _viewModel = State(
            initialValue: FabushiBillingViewModel(
                coordinator: coordinator,
                router: router
            )
        )
    }

    public init(
        viewModel: FabushiBillingViewModel,
        initialIntegrationId: String? = nil
    ) {
        self.initialIntegrationId = initialIntegrationId
        self.ownsViewModel = false
        _viewModel = State(initialValue: viewModel)
    }

    private var filteredIntegrations: [FabushiIntegrationViewDto] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return viewModel.integrations.filter { item in
            if query.isEmpty && catalogFilter == .popular && !item.popular && item.connectedCount == 0 {
                return false
            }
            if query.isEmpty { return true }
            return item.name.lowercased().contains(query)
                || item.id.lowercased().contains(query)
                || (item.description?.lowercased().contains(query) ?? false)
        }
    }

    private var selectedIntegration: FabushiIntegrationViewDto? {
        guard let targetId = selectedIntegrationId else { return nil }
        return viewModel.integrations.first { $0.id == targetId }
    }

    private var selectedMethod: FabushiConnectMethodDto? {
        guard let integration = selectedIntegration else { return nil }
        if let mid = selectedMethodId,
           let matched = integration.methods.first(where: { $0.id == mid })
        {
            return matched
        }
        return integration.methods.first
    }

    public var body: some View {
        NavigationStack {
            List {
                if let error = viewModel.lastErrorMessage, !error.isEmpty {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .fabushiFont(.caption)
                            .foregroundStyle(theme.destructiveColor)
                    }
                }

                // Active OAuth / Device Flow Attempt Card (always surfaced prominently when in flight)
                if let attempt = viewModel.activeOAuthAttempt {
                    activeAttemptSection(attempt)
                }

                // Selected Provider Connect Panel
                if let integration = selectedIntegration {
                    connectSelectedProviderSection(integration)
                }

                // Provider Catalog (Popular / All + Search)
                providerCatalogSection

                // Multi-Account Connected Credentials Manager
                connectedCredentialsSection

                // Organization `/.well-known/opencode` Discovery
                wellKnownDiscoverySection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(theme.surfacePrimary)
            .searchable(
                text: $searchQuery,
                prompt: Text(locale == .zhHans ? "搜索提供商（Claude、OpenAI、Copilot…）" : "Search providers (Claude, OpenAI, Copilot…)")
            )
            .navigationTitle(locale == .zhHans ? "关联订阅与提供商" : "Link Subscription")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(locale == .zhHans ? "完成" : "Done") {
                        dismiss()
                    }
                    .accessibilityIdentifier("fabushi.v271.integrations.doneButton")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await viewModel.refreshIntegrationsAndCredentials() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(locale == .zhHans ? "刷新列表" : "Refresh")
                }
            }
            .task {
                await viewModel.refreshIntegrationsAndCredentials()
                if selectedIntegrationId == nil {
                    selectedIntegrationId = initialIntegrationId ?? viewModel.integrations.first?.id
                    selectedMethodId = selectedIntegration?.methods.first?.id
                }
            }
            .onDisappear {
                viewModel.stopBackgroundPolling()
                #if canImport(AuthenticationServices) && canImport(UIKit)
                webAuthRunner.cancel()
                #endif
                if ownsViewModel {
                    viewModel.detachLifecycleHooks()
                }
            }
            .sheet(item: $renamingCredential) { cred in
                renameCredentialSheet(cred)
            }
        }
        .accessibilityIdentifier("fabushi.v271.integrations.connectSheet")
    }

    // MARK: - Active OAuth / PKCE / Device Flow + Paste-Redirect Fallback

    @ViewBuilder
    private func activeAttemptSection(_ attempt: FabushiStartOAuthResponseDto) -> some View {
        Section(
            locale == .zhHans
                ? (attempt.isDeviceFlow ? "设备码授权进行中" : "OAuth 授权进行中")
                : (attempt.isDeviceFlow ? "Device Code Authorization" : "OAuth Authorization In Progress")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Text(attempt.instructions)
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.textSecondary)

                if let userCode = attempt.userCode, !userCode.isEmpty {
                    // RFC 8628 Device Flow User Code Box
                    VStack(alignment: .leading, spacing: 8) {
                        Text(locale == .zhHans ? "设备验证码" : "Device Verification Code")
                            .fabushiFont(.caption2)
                            .foregroundStyle(theme.textSecondary)

                        HStack {
                            Text(userCode)
                                .fabushiFont(.title2)
                                .monospaced()
                                .foregroundStyle(theme.textPrimary)
                                .accessibilityIdentifier("fabushi.v271.integrations.deviceCode")
                            Spacer()
                            Button {
                                _ = FabushiSecureClipboard.copySensitive(userCode)
                                viewModel.router.toastController.showNonChatToast(
                                    locale == .zhHans ? "验证码已复制" : "Verification code copied",
                                    isError: false
                                )
                            } label: {
                                Label(locale == .zhHans ? "复制" : "Copy", systemImage: "doc.on.doc")
                                    .fabushiFont(.footnote)
                                    .foregroundStyle(theme.accentForegroundColor)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(theme.accentColor, in: Capsule())
                                    .fabushiMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: 10))
                    }
                }

                // Launch Browser / ASWebAuthenticationSession CTA
                HStack(spacing: 8) {
                    if let targetURL = URL(string: attempt.verificationUri ?? attempt.authorizeUrl) {
                        Button {
                            launchBrowserAuthorization(attempt: attempt, url: targetURL)
                        } label: {
                            Label(
                                locale == .zhHans ? "打开授权页面" : "Open Sign-In Page",
                                systemImage: "safari.fill"
                            )
                            .fabushiFont(.footnote)
                            .foregroundStyle(theme.accentForegroundColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(theme.accentColor, in: Capsule())
                            .fabushiMinimumTouchTarget()
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fabushi.v271.integrations.openAuthorizeButton")
                    }

                    Button {
                        Task {
                            _ = await viewModel.pollOAuthAttempt(
                                integrationId: attempt.integrationId,
                                attemptId: attempt.attemptId,
                                locale: locale
                            )
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if viewModel.isPollingOAuth {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(locale == .zhHans ? "检查状态" : "Check Status")
                                .fabushiFont(.footnote)
                                .foregroundStyle(theme.textPrimary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.surfaceElevated, in: Capsule())
                        .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button(role: .destructive) {
                        Task {
                            await viewModel.cancelOAuthAttempt(
                                integrationId: attempt.integrationId,
                                attemptId: attempt.attemptId,
                                locale: locale
                            )
                        }
                    } label: {
                        Text(locale == .zhHans ? "取消" : "Cancel")
                            .fabushiFont(.footnote)
                            .foregroundStyle(theme.destructiveColor)
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                }

                // Paste-Redirect Fallback (Auto-Expanded for iOS when localhost redirect is unreachable!)
                if attempt.pasteSupported || attempt.mode == .code || !attempt.isDeviceFlow {
                    Divider().overlay(theme.separatorHairline)

                    VStack(alignment: .leading, spacing: 8) {
                        Label(
                            locale == .zhHans
                                ? "粘贴回调链接回退（iOS 推荐）"
                                : "Paste-Redirect Fallback (iOS)",
                            systemImage: "link.badge.plus"
                        )
                        .fabushiFont(.subheadline)
                        .foregroundStyle(theme.textPrimary)

                        Text(
                            locale == .zhHans
                                ? "若浏览器跳转到 127.0.0.1 提示无法连接，请直接复制地址栏完整回调 URL（或授权码）并粘贴到下方完成绑定。"
                                : "If Safari redirects to an unreachable localhost URL, copy the full address-bar redirect URL (or authorization code) and paste it below."
                        )
                        .fabushiFont(.caption2)
                        .foregroundStyle(theme.textSecondary)

                        TextField(
                            locale == .zhHans
                                ? "粘贴完整回调 URL 或授权码…"
                                : "Paste full redirect URL or auth code…",
                            text: $pastedRedirectInput,
                            axis: .vertical
                        )
                        .fabushiFont(.monospacedCaption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(2...4)
                        .padding(8)
                        .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityIdentifier("fabushi.v271.integrations.pasteRedirectField")

                        HStack(spacing: 8) {
                            #if canImport(UIKit)
                            Button {
                                if let str = UIPasteboard.general.string {
                                    pastedRedirectInput = str
                                }
                            } label: {
                                Label(locale == .zhHans ? "从剪贴板粘贴" : "Paste", systemImage: "doc.on.clipboard")
                                    .fabushiFont(.footnote)
                                    .foregroundStyle(theme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(theme.surfaceElevated, in: Capsule())
                                    .fabushiMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)
                            #endif

                            Button {
                                Task {
                                    let res = await viewModel.completeOAuthWithPaste(
                                        integrationId: attempt.integrationId,
                                        attemptId: attempt.attemptId,
                                        redirectUrlOrCode: pastedRedirectInput,
                                        label: accountLabelInput,
                                        locale: locale
                                    )
                                    if res?.status == .complete {
                                        pastedRedirectInput = ""
                                        accountLabelInput = ""
                                    }
                                }
                            } label: {
                                Text(locale == .zhHans ? "提交完成授权" : "Complete Sign-In")
                                    .fabushiFont(.footnote)
                                    .foregroundStyle(theme.accentForegroundColor)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(theme.accentColor, in: Capsule())
                                    .fabushiMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)
                            .disabled(
                                viewModel.isMutating
                                    || pastedRedirectInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )
                            .accessibilityIdentifier("fabushi.v271.integrations.completeOAuthButton")
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Selected Provider Connection Form

    @ViewBuilder
    private func connectSelectedProviderSection(_ integration: FabushiIntegrationViewDto) -> some View {
        Section(
            locale == .zhHans ? "连接：\(integration.name)" : "Connect \(integration.name)"
        ) {
            if let desc = integration.description, !desc.isEmpty {
                Text(desc)
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.textSecondary)
            }

            if integration.methods.count > 1 {
                Picker(
                    locale == .zhHans ? "认证方式" : "Method",
                    selection: Binding(
                        get: { selectedMethodId ?? integration.methods.first?.id ?? "" },
                        set: { selectedMethodId = $0 }
                    )
                ) {
                    ForEach(integration.methods) { method in
                        Text(method.label).tag(method.id)
                    }
                }
                .pickerStyle(.segmented)
            }

            TextField(
                locale == .zhHans ? "账号备注名（可选，如 个人 / 工作）" : "Account label (optional, e.g. Personal / Work)",
                text: $accountLabelInput
            )
            .fabushiFont(.body)

            if let method = selectedMethod {
                switch method.kind {
                case .oauth:
                    Button {
                        Task {
                            if method.isDeviceFlow {
                                if let started = await viewModel.startDeviceFlow(
                                    integrationId: integration.id,
                                    methodId: method.id,
                                    label: accountLabelInput,
                                    locale: locale
                                ) {
                                    viewModel.beginBackgroundDevicePolling(
                                        integrationId: started.integrationId,
                                        attemptId: started.attemptId,
                                        locale: locale
                                    )
                                }
                            } else {
                                if let started = await viewModel.startOAuth(
                                    integrationId: integration.id,
                                    methodId: method.id,
                                    label: accountLabelInput,
                                    locale: locale
                                ), let url = URL(string: started.authorizeUrl) {
                                    launchBrowserAuthorization(attempt: started, url: url)
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Label(
                                method.isDeviceFlow
                                    ? (locale == .zhHans ? "获取设备验证码" : "Start Device Code Sign-In")
                                    : (locale == .zhHans ? "开始 OAuth / PKCE 授权" : "Start OAuth / PKCE Sign-In"),
                                systemImage: method.isDeviceFlow ? "qrcode" : "person.badge.key.fill"
                            )
                            .fabushiFont(.headline)
                            .foregroundStyle(theme.accentForegroundColor)
                            Spacer()
                            if viewModel.isMutating {
                                ProgressView().tint(theme.accentForegroundColor)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(theme.accentColor, in: RoundedRectangle(cornerRadius: 10))
                        .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isMutating)
                    .accessibilityIdentifier("fabushi.v271.integrations.startOAuthButton")

                case .key:
                    SecureField(
                        locale == .zhHans ? "输入 API Key" : "Enter API Key",
                        text: $apiKeyInput
                    )
                    .fabushiFont(.monospacedCaption)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("fabushi.v271.integrations.apiKeyField")

                    Button {
                        Task {
                            let created = await viewModel.connectApiKey(
                                integrationId: integration.id,
                                apiKey: apiKeyInput,
                                label: accountLabelInput,
                                methodId: method.id,
                                locale: locale
                            )
                            if created != nil {
                                apiKeyInput = ""
                                accountLabelInput = ""
                            }
                        }
                    } label: {
                        Text(locale == .zhHans ? "加密保存并连接" : "Save & Connect API Key")
                            .fabushiFont(.headline)
                            .foregroundStyle(theme.accentColor)
                            .frame(maxWidth: .infinity)
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(
                        viewModel.isMutating
                            || apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                    .accessibilityIdentifier("fabushi.v271.integrations.connectKeyButton")

                case .external:
                    TextField(
                        locale == .zhHans ? "HTTPS 端点地址（例如 https://api.example.com/v1）" : "HTTPS Base URL (e.g. https://api.example.com/v1)",
                        text: $externalBaseUrlInput
                    )
                    .fabushiFont(.body)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                    Button {
                        Task {
                            let created = await viewModel.connectExternal(
                                integrationId: integration.id,
                                baseUrl: externalBaseUrlInput,
                                label: accountLabelInput,
                                methodId: method.id,
                                locale: locale
                            )
                            if created != nil {
                                externalBaseUrlInput = ""
                                accountLabelInput = ""
                            }
                        }
                    } label: {
                        Text(locale == .zhHans ? "连接外部提供商" : "Connect External Endpoint")
                            .fabushiFont(.headline)
                            .foregroundStyle(theme.accentColor)
                            .frame(maxWidth: .infinity)
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isMutating)

                case .command, .env:
                    Text(
                        locale == .zhHans
                            ? "iOS 沙盒不支持本地命令行子进程认证，请切换到 OAuth 或 API Key 方式连接。"
                            : "CLI command / environment auth is unavailable in the iOS sandbox. Use OAuth or API Key instead."
                    )
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.textSecondary)
                }
            }
        }
    }

    // MARK: - Provider Catalog List

    private var providerCatalogSection: some View {
        Section {
            Picker(
                locale == .zhHans ? "筛选" : "Filter",
                selection: $catalogFilter
            ) {
                Text(locale == .zhHans ? "热门" : "Popular").tag(CatalogFilter.popular)
                Text(locale == .zhHans ? "全部" : "All").tag(CatalogFilter.all)
            }
            .pickerStyle(.segmented)

            if filteredIntegrations.isEmpty {
                Text(
                    viewModel.isLoading
                        ? (locale == .zhHans ? "正在加载提供商目录…" : "Loading providers…")
                        : (locale == .zhHans ? "未找到匹配的提供商" : "No matching providers")
                )
                .fabushiFont(.footnote)
                .foregroundStyle(theme.textSecondary)
            } else {
                ForEach(filteredIntegrations) { provider in
                    Button {
                        selectedIntegrationId = provider.id
                        selectedMethodId = provider.methods.first?.id
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: provider.connectedCount > 0 ? "checkmark.seal.fill" : "plus.circle")
                                .foregroundStyle(provider.connectedCount > 0 ? theme.successColor : theme.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.name)
                                    .fabushiFont(.subheadline)
                                    .foregroundStyle(theme.textPrimary)
                                Text(provider.methods.map(\.label).joined(separator: " · "))
                                    .fabushiFont(.caption2)
                                    .foregroundStyle(theme.textSecondary)
                            }
                            Spacer()
                            if provider.connectedCount > 0 {
                                Text("\(provider.connectedCount)")
                                    .fabushiFont(.monospacedCaption)
                                    .foregroundStyle(theme.successColor)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(theme.surfaceElevated, in: Capsule())
                            }
                            if selectedIntegrationId == provider.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(theme.accentColor)
                            }
                        }
                        .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text(locale == .zhHans ? "提供商目录" : "Provider Catalog")
        }
    }

    // MARK: - Multi-Account Connected Credentials Section

    private var connectedCredentialsSection: some View {
        Section(locale == .zhHans ? "已关联账号（多账号切换）" : "Connected Accounts") {
            if viewModel.credentials.isEmpty {
                Text(locale == .zhHans ? "尚未绑定外部提供商账号" : "No linked provider accounts yet")
                    .fabushiFont(.footnote)
                    .foregroundStyle(theme.textSecondary)
            } else {
                ForEach(viewModel.credentials) { cred in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(cred.label)
                                        .fabushiFont(.subheadline)
                                        .foregroundStyle(theme.textPrimary)
                                    if cred.active {
                                        Text(locale == .zhHans ? "当前活跃" : "Active")
                                            .fabushiFont(.caption2)
                                            .foregroundStyle(theme.successColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(theme.surfaceElevated, in: Capsule())
                                    }
                                    if cred.hasDpopKey {
                                        Text("DPoP")
                                            .fabushiFont(.caption2)
                                            .foregroundStyle(theme.accentColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(theme.surfaceElevated, in: Capsule())
                                    }
                                }
                                Text("\(cred.integrationId) · \(cred.valueKind)\(cred.email.map { " · \($0)" } ?? "")")
                                    .fabushiFont(.caption2)
                                    .foregroundStyle(theme.textSecondary)
                            }
                            Spacer()
                        }

                        HStack(spacing: 12) {
                            if !cred.active {
                                Button {
                                    Task {
                                        _ = await viewModel.activateCredential(
                                            credentialId: cred.credentialId,
                                            locale: locale
                                        )
                                    }
                                } label: {
                                    Text(locale == .zhHans ? "设为活跃" : "Activate")
                                        .fabushiFont(.caption)
                                        .foregroundStyle(theme.accentColor)
                                        .fabushiMinimumTouchTarget()
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                renameLabelDraft = cred.label
                                renamingCredential = cred
                            } label: {
                                Text(locale == .zhHans ? "重命名" : "Rename")
                                    .fabushiFont(.caption)
                                    .foregroundStyle(theme.textSecondary)
                                    .fabushiMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task {
                                    _ = await viewModel.testCredential(
                                        credentialId: cred.credentialId,
                                        locale: locale
                                    )
                                }
                            } label: {
                                Text(locale == .zhHans ? "检测" : "Verify")
                                    .fabushiFont(.caption)
                                    .foregroundStyle(theme.textSecondary)
                                    .fabushiMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button(role: .destructive) {
                                Task {
                                    _ = await viewModel.revokeCredential(
                                        credentialId: cred.credentialId,
                                        locale: locale
                                    )
                                }
                            } label: {
                                Text(locale == .zhHans ? "断开" : "Revoke")
                                    .fabushiFont(.caption)
                                    .foregroundStyle(theme.destructiveColor)
                                    .fabushiMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Organization Well-Known Discovery

    private var wellKnownDiscoverySection: some View {
        Section {
            DisclosureGroup(
                locale == .zhHans ? "企业 /.well-known/opencode 发现" : "Enterprise /.well-known/opencode Discovery",
                isExpanded: $isWellKnownExpanded
            ) {
                TextField(
                    "https://ai.yourcompany.com",
                    text: $wellKnownOriginInput
                )
                .fabushiFont(.body)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Button {
                    Task {
                        let ok = await viewModel.registerWellKnown(
                            origin: wellKnownOriginInput,
                            locale: locale
                        )
                        if ok {
                            wellKnownOriginInput = ""
                        }
                    }
                } label: {
                    Text(locale == .zhHans ? "发现并注册组织配置" : "Discover & Register Organization")
                        .fabushiFont(.subheadline)
                        .foregroundStyle(theme.accentColor)
                        .fabushiMinimumTouchTarget()
                }
                .buttonStyle(.plain)
                .disabled(wellKnownOriginInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    // MARK: - Rename Credential Sheet

    private func renameCredentialSheet(_ cred: FabushiCredentialSummaryDto) -> some View {
        NavigationStack {
            Form {
                Section(locale == .zhHans ? "新账号名称" : "New Account Label") {
                    TextField(cred.label, text: $renameLabelDraft)
                        .fabushiFont(.body)
                }
                Section {
                    Button {
                        Task {
                            let updated = await viewModel.renameCredential(
                                credentialId: cred.credentialId,
                                label: renameLabelDraft,
                                locale: locale
                            )
                            if updated != nil {
                                renamingCredential = nil
                            }
                        }
                    } label: {
                        Text(locale == .zhHans ? "保存名称" : "Save Label")
                            .fabushiFont(.headline)
                            .foregroundStyle(theme.accentColor)
                            .frame(maxWidth: .infinity)
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(locale == .zhHans ? "重命名账号" : "Rename Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(locale == .zhHans ? "取消" : "Cancel") {
                        renamingCredential = nil
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Browser OAuth Launch Helper

    private func launchBrowserAuthorization(attempt: FabushiStartOAuthResponseDto, url: URL) {
        if attempt.isDeviceFlow {
            openURL(url)
            return
        }
        #if canImport(AuthenticationServices) && canImport(UIKit)
        // Use ASWebAuthenticationSession when callback uses custom scheme (`fabushi://`),
        // otherwise open in Safari so the user can easily copy the final loopback redirect URL
        // into the Paste-Redirect Fallback box.
        let redirectScheme = attempt.redirectUri.flatMap { URL(string: $0)?.scheme?.lowercased() }
        if let scheme = redirectScheme, scheme != "http", scheme != "https" {
            Task { @MainActor in
                if let callbackURL = await webAuthRunner.authenticate(
                    authorizeURL: url,
                    callbackURLScheme: scheme
                ) {
                    pastedRedirectInput = callbackURL.absoluteString
                    _ = await viewModel.completeOAuthWithPaste(
                        integrationId: attempt.integrationId,
                        attemptId: attempt.attemptId,
                        redirectUrlOrCode: callbackURL.absoluteString,
                        label: accountLabelInput,
                        locale: locale
                    )
                }
            }
        } else {
            openURL(url)
        }
        #else
        openURL(url)
        #endif
    }
}

/// Convenience alias matching Blueprint naming.
public typealias FabushiConnectProviderSheetView = FabushiConnectProviderSheet
