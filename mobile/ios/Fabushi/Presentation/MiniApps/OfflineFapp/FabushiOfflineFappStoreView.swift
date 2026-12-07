import SwiftUI

// MARK: - Unified Offline `.fapp` Host View (L1 Declarative SwiftUI + L2 `fabushi-app://` WebView)

/// Public Apple HIG host surface launching an installed offline `.fapp` Mini-App in either
/// L1 native declarative UI (`FabushiDeclarativeUiView`) or L2 verified `fabushi-app://` WebView
/// (`FabushiWebViewHost`), ready for Wave 2 wiring in `FabushiPlatformModule`.
@MainActor
public struct FabushiOfflineFappHostView: View {
    public enum RenderSurface: String, CaseIterable, Identifiable, Sendable {
        case declarative
        case webView

        public var id: String { rawValue }
    }

    public let appId: String
    @StateObject public var controller: FabushiAppHostController
    public var onClose: (@MainActor () -> Void)?

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    @State private var selectedSurface: RenderSurface = .webView
    @State private var loadedSchema: MiniAppUiSchema?
    @State private var schemaError: String?
    @State private var lastDeclarativeActionSummary: String?

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var locale: FabushiLocale { theme.locale }

    private var record: FabushiInstalledAppRecord? {
        controller.installedApps.first(where: { $0.appId == appId })
    }

    public init(
        appId: String,
        controller: FabushiAppHostController,
        onClose: (@MainActor () -> Void)? = nil
    ) {
        self.appId = appId
        _controller = StateObject(wrappedValue: controller)
        self.onClose = onClose
    }

    public init(
        appId: String,
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        onClose: (@MainActor () -> Void)? = nil
    ) {
        self.appId = appId
        _controller = StateObject(wrappedValue: FabushiAppHostController(host: coordinator.host))
        self.onClose = onClose ?? {
            router.dismissActiveModalSheet(coordinator: coordinator)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            statusHeaderBar

            if controller.quarantinedAppIds.contains(appId) || record?.isQuarantined == true {
                FabushiQuarantineBanner(
                    appId: appId,
                    canRollback: record?.previousSlot != nil,
                    onRollback: {
                        Task { @MainActor in
                            await controller.rollbackAsync(appId: appId)
                        }
                    },
                    onClearQuarantine: {
                        Task { @MainActor in
                            await controller.clearQuarantineAsync(appId: appId)
                        }
                    }
                )
            } else if selectedSurface == .declarative, let schema = loadedSchema {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        FabushiDeclarativeUiView(schema: schema) { action in
                            handleDeclarativeAction(action)
                        }
                        if let actionSummary = lastDeclarativeActionSummary {
                            Text(actionSummary)
                                .fabushiFont(.caption)
                                .foregroundStyle(theme.textSecondary)
                                .padding(.horizontal, 4)
                        }
                    }
                    .padding(16)
                }
                .background(theme.surfacePrimary)
            } else if selectedSurface == .declarative, let err = schemaError {
                FabushiEmptyStateView(
                    title: FabushiPlatformStrings.text(
                        locale,
                        en: "Declarative UI Unavailable",
                        zhHans: "原生声明式界面不可用"
                    ),
                    systemImage: "exclamationmark.triangle",
                    descriptionText: err,
                    accessibilityID: "fabushi.v271.fapp.declarativeError"
                )
            } else {
                FabushiWebViewHost(
                    appId: appId,
                    entryPath: record?.webEntryPath ?? "ui/web/index.html",
                    controller: controller,
                    onClose: onClose
                )
            }
        }
        .background(theme.surfacePrimary)
        .navigationTitle(record?.name ?? appId)
        .task(id: appId) {
            await controller.refreshInstalledAppsAsync()
            await resolvePreferredSurface()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.fapp.hostView")
    }

    private var statusHeaderBar: some View {
        HStack(spacing: 8) {
            Label(
                FabushiPlatformStrings.text(
                    locale,
                    en: "Offline Verified",
                    zhHans: "离线已验签"
                ),
                systemImage: "checkmark.shield.fill"
            )
            .fabushiFont(.caption2)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(theme.successColor.opacity(0.16), in: Capsule())
            .foregroundStyle(theme.successColor)

            if let rec = record {
                Text("v\(rec.version) · \(rec.activeSlot)")
                    .fabushiFont(.monospacedCaption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if let rec = record, rec.hasDeclarativeUi && rec.webEntryPath != nil {
                Picker("", selection: $selectedSurface) {
                    Text(FabushiPlatformStrings.text(locale, en: "Native", zhHans: "原生"))
                        .tag(RenderSurface.declarative)
                    Text(FabushiPlatformStrings.text(locale, en: "Web", zhHans: "网页"))
                        .tag(RenderSurface.webView)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 140)
            }

            Button {
                Task { @MainActor in
                    await controller.syncAppAsync(appId: appId)
                }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .fabushiFont(.caption)
            }
            .fabushiMinimumTouchTarget()
            .accessibilityLabel(FabushiPlatformStrings.text(locale, en: "Sync App Data", zhHans: "同步应用数据"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(theme.surfaceTopBar)
    }

    private func resolvePreferredSurface() async {
        let rec = record
        if rec?.hasDeclarativeUi == true {
            do {
                let schema = try await controller.loadDeclarativeUiAsync(appId: appId)
                loadedSchema = schema
                schemaError = nil
                if rec?.webEntryPath == nil {
                    selectedSurface = .declarative
                }
            } catch {
                schemaError = error.localizedDescription
                selectedSurface = .webView
            }
        } else {
            selectedSurface = .webView
        }
    }

    private func handleDeclarativeAction(_ action: FabushiDeclarativeUiAction) {
        let summaryValue = action.stringValue
            ?? action.boolValue.map(String.init)
            ?? action.intValue.map(String.init)
            ?? ""
        lastDeclarativeActionSummary = "\(action.actionId) (\(action.widgetId))\(summaryValue.isEmpty ? "" : ": \(summaryValue)")"
        let payloadObj: [String: Any] = [
            "protocol": "fabushi.host.v1",
            "id": UUID().uuidString,
            "method": "ui.toast",
            "params": ["message": lastDeclarativeActionSummary ?? action.actionId],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payloadObj),
              let json = String(data: data, encoding: .utf8)
        else { return }
        if let adapter = controller.cAbiAdapter {
            Task { @MainActor in
                _ = try? await adapter.dispatchBridgeRpcAsync(appId: appId, requestJson: json)
            }
        }
    }
}

// MARK: - Apple HIG Offline `.fapp` Mini-App Store View

/// Public Apple HIG store & offline package manager for zero-JIT `.fapp` Mini-Apps,
/// ready for Wave 2 wiring in `FabushiPlatformModule.makeOfflineFappStoreView(appId:coordinator:router:)`.
@MainActor
public struct FabushiOfflineFappStoreView: View {
    public let initialAppId: String?
    public let coordinator: FabushiCoordinator?
    public let router: ShellNavigationRouter?

    @StateObject private var controller: FabushiAppHostController
    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    @Environment(\.dismiss) private var dismiss
    @State private var searchQuery: String = ""
    @State private var launchedAppId: String?

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var locale: FabushiLocale { theme.locale }

    public init(
        appId: String? = nil,
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter
    ) {
        self.initialAppId = appId
        self.coordinator = coordinator
        self.router = router
        _controller = StateObject(
            wrappedValue: FabushiAppHostController(host: coordinator.host)
        )
    }

    public init(
        appId: String? = nil,
        controller: FabushiAppHostController,
        coordinator: FabushiCoordinator? = nil,
        router: ShellNavigationRouter? = nil
    ) {
        self.initialAppId = appId
        self.coordinator = coordinator
        self.router = router
        _controller = StateObject(wrappedValue: controller)
    }

    private var installedById: [String: FabushiInstalledAppRecord] {
        Dictionary(uniqueKeysWithValues: controller.installedApps.map { ($0.appId, $0) })
    }

    private var filteredInstalled: [FabushiInstalledAppRecord] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return controller.installedApps }
        return controller.installedApps.filter { rec in
            rec.name.lowercased().contains(q)
                || rec.appId.lowercased().contains(q)
                || rec.slug.lowercased().contains(q)
        }
    }

    private var filteredCatalog: [FabushiFappCatalogItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return controller.catalogItems }
        return controller.catalogItems.filter { item in
            item.name.lowercased().contains(q)
                || item.id.lowercased().contains(q)
                || item.description.lowercased().contains(q)
        }
    }

    public var body: some View {
        NavigationStack {
            List {
                offlineStatusSection
                installedSection
                catalogSection
            }
            .listStyle(.insetGrouped)
            .searchable(
                text: $searchQuery,
                prompt: Text(
                    FabushiPlatformStrings.text(
                        locale,
                        en: "Search offline .fapp apps",
                        zhHans: "搜索离线 .fapp 小程序"
                    )
                )
            )
            .navigationTitle(
                FabushiPlatformStrings.text(
                    locale,
                    en: "Offline Mini-Apps",
                    zhHans: "离线小程序"
                )
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(FabushiPlatformStrings.text(locale, en: "Done", zhHans: "完成")) {
                        dismiss()
                    }
                    .fabushiMinimumTouchTarget()
                    .accessibilityIdentifier("fabushi.v271.fapp.storeDismissButton")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { @MainActor in
                            await refreshAll()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .fabushiMinimumTouchTarget()
                    .accessibilityLabel(FabushiPlatformStrings.text(.refresh, locale: locale))
                }
            }
            .refreshable {
                await refreshAll()
            }
            .navigationDestination(item: $launchedAppId) { appId in
                FabushiOfflineFappHostView(
                    appId: appId,
                    controller: controller,
                    onClose: { launchedAppId = nil }
                )
            }
        }
        .sheet(item: $controller.pendingPermissionDiff) { diff in
            FabushiPermissionDiffSheet(
                report: diff,
                onApprove: { controller.approvePendingUpgrade() },
                onCancel: { controller.cancelPendingUpgrade() }
            )
        }
        .task {
            await refreshAll()
            if let target = initialAppId?.trimmingCharacters(in: .whitespacesAndNewlines),
               !target.isEmpty,
               installedById[target] != nil
            {
                launchedAppId = target
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.fapp.storeView")
    }

    private var offlineStatusSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "bolt.shield.fill")
                    .font(.title2)
                    .foregroundStyle(theme.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(
                        FabushiPlatformStrings.text(
                            locale,
                            en: "Local-First .fapp Runtime",
                            zhHans: "本地优先 .fapp 运行时"
                        )
                    )
                    .fabushiFont(.headline)
                    .foregroundStyle(theme.textPrimary)
                    Text(
                        FabushiPlatformStrings.text(
                            locale,
                            en: "Ed25519 signed · SHA-256 verified · Zero-JIT iOS sandbox",
                            zhHans: "Ed25519 签名校验 · SHA-256 资产完整 · 零 JIT 安全沙盒"
                        )
                    )
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.textSecondary)
                }
            }
            .padding(.vertical, 4)

            Toggle(
                FabushiPlatformStrings.text(
                    locale,
                    en: "Offline Mode",
                    zhHans: "离线模式"
                ),
                isOn: Binding(
                    get: { controller.isOfflineMode },
                    set: { controller.setOfflineMode($0) }
                )
            )
            .accessibilityIdentifier("fabushi.v271.fapp.offlineModeToggle")

            if let errorMsg = controller.lastErrorMessage {
                Label(errorMsg, systemImage: "exclamationmark.triangle.fill")
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.destructiveColor)
            }
            if let toast = controller.lastToastMessage {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.successColor)
            }
        }
    }

    private var installedSection: some View {
        Section(
            FabushiPlatformStrings.text(
                locale,
                en: "Installed on This Device (\(filteredInstalled.count))",
                zhHans: "本机已安装 (\(filteredInstalled.count))"
            )
        ) {
            if filteredInstalled.isEmpty {
                Text(
                    FabushiPlatformStrings.text(
                        locale,
                        en: "No offline .fapp packages installed yet.",
                        zhHans: "尚未安装离线 .fapp 小程序。"
                    )
                )
                .fabushiFont(.caption)
                .foregroundStyle(theme.textSecondary)
            } else {
                ForEach(filteredInstalled) { rec in
                    installedRow(rec)
                }
            }
        }
    }

    private func installedRow(_ rec: FabushiInstalledAppRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(rec.manifest?.iconEmoji ?? "📦")
                    .font(.title2)
                    .frame(width: 40, height: 40)
                    .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(rec.name)
                            .fabushiFont(.headline)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        trustBadge(rec.trustTier)
                    }
                    Text("\(rec.appId) · v\(rec.version) · \(rec.activeSlot)")
                        .fabushiFont(.monospacedCaption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()

                if rec.isQuarantined {
                    Text(FabushiPlatformStrings.text(locale, en: "Quarantined", zhHans: "已隔离"))
                        .fabushiFont(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(theme.warningColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(theme.warningColor)
                } else {
                    Text(FabushiPlatformStrings.text(locale, en: "Offline", zhHans: "可离线"))
                        .fabushiFont(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(theme.successColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(theme.successColor)
                }
            }

            HStack(spacing: 8) {
                Button(FabushiPlatformStrings.text(.open, locale: locale)) {
                    launchedAppId = rec.appId
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if rec.previousSlot != nil {
                    Button(
                        FabushiPlatformStrings.text(
                            locale,
                            en: "Rollback",
                            zhHans: "回滚"
                        )
                    ) {
                        Task { @MainActor in
                            await controller.rollbackAsync(appId: rec.appId)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if rec.isQuarantined {
                    Button(
                        FabushiPlatformStrings.text(
                            locale,
                            en: "Recover",
                            zhHans: "恢复"
                        )
                    ) {
                        Task { @MainActor in
                            await controller.clearQuarantineAsync(appId: rec.appId)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer()

                Button(role: .destructive) {
                    Task { @MainActor in
                        await controller.uninstallAsync(appId: rec.appId, purgeData: false)
                    }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(FabushiPlatformStrings.text(.uninstall, locale: locale))
            }
        }
        .padding(.vertical, 4)
    }

    private var catalogSection: some View {
        Section(
            FabushiPlatformStrings.text(
                locale,
                en: "Catalog",
                zhHans: "应用商店目录"
            )
        ) {
            if controller.isLoading && filteredCatalog.isEmpty {
                HStack {
                    ProgressView()
                    Text(FabushiPlatformStrings.text(.loading, locale: locale))
                        .fabushiFont(.caption)
                        .foregroundStyle(theme.textSecondary)
                }
            } else if filteredCatalog.isEmpty {
                Text(
                    FabushiPlatformStrings.text(
                        locale,
                        en: "Connect to your Fabushi server to browse signed .fapp packages.",
                        zhHans: "连接法布施服务器以浏览已签名的 .fapp 安装包。"
                    )
                )
                .fabushiFont(.caption)
                .foregroundStyle(theme.textSecondary)
            } else {
                ForEach(filteredCatalog) { item in
                    catalogRow(item)
                }
            }
        }
    }

    private func catalogRow(_ item: FabushiFappCatalogItem) -> some View {
        let installed = installedById[item.id]
        let isUpToDate = installed?.version == item.version
        return HStack(spacing: 12) {
            Text(item.iconEmoji ?? "🧩")
                .font(.title2)
                .frame(width: 40, height: 40)
                .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .fabushiFont(.headline)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    trustBadge(item.trustTier)
                }
                Text(item.description.isEmpty ? item.id : item.description)
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
                Text("v\(item.version)")
                    .fabushiFont(.monospacedCaption)
                    .foregroundStyle(theme.textMuted)
            }

            Spacer()

            if isUpToDate {
                Button(FabushiPlatformStrings.text(.open, locale: locale)) {
                    launchedAppId = item.id
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button(
                    installed == nil
                        ? FabushiPlatformStrings.text(.install, locale: locale)
                        : FabushiPlatformStrings.text(locale, en: "Update", zhHans: "更新")
                ) {
                    Task { @MainActor in
                        await controller.downloadAndInstallAsync(
                            appId: item.id,
                            version: item.version,
                            expectedSha256: item.sha256.isEmpty ? nil : item.sha256,
                            approvedDiff: false
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(controller.isOfflineMode)
            }
        }
        .padding(.vertical, 4)
    }

    private func trustBadge(_ tier: String) -> some View {
        let lower = tier.lowercased()
        let tint: Color = switch lower {
        case "official": theme.accentColor
        case "verified": theme.successColor
        case "community": theme.warningColor
        default: theme.textMuted
        }
        return Text(tier)
            .fabushiFont(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.16), in: Capsule())
            .foregroundStyle(tint)
    }

    private func refreshAll() async {
        await controller.refreshInstalledAppsAsync()
        if !controller.isOfflineMode {
            await controller.refreshCatalogAsync(query: searchQuery)
        }
    }
}
