import SwiftUI

/// Live Apple HIG Billing Center for Milestone B Pillar 2 (`PlatformModulesProviding.makeBillingCenterView`):
/// - Current Plan & Credit Balance card + Link Subscription & Redeem Promo Code CTAs
/// - Dual Concentric `FabushiUsageRingsView` (Weekly outer + 5h rolling inner + Monthly bar)
/// - Plan Upgrades (App Store StoreKit 2 → `billing.verifyIap` + Restore + Credits checkout)
/// - Extra Usage overflow toggle, Auto-Recharge threshold rule, Monthly Workspace Budgets
/// - Scoped `fb_sk_*` API Key manager with one-time `secret_once` + `FabushiSecureClipboard`
/// - Workspace BYOK Providers (`console-<slug>`) & Invoices
@MainActor
public struct FabushiBillingCenterView: View {
    @State private var viewModel: FabushiBillingViewModel
    private let initialSection: String?

    @State private var isConnectProviderPresented: Bool = false
    @State private var isRedeemSheetPresented: Bool = false
    @State private var isCreateApiKeyPresented: Bool = false
    @State private var isCreateBudgetPresented: Bool = false
    @State private var isAddByokPresented: Bool = false

    // Form drafts
    @State private var redeemCodeDraft: String = ""
    @State private var autoRechargeEnabledDraft: Bool = false
    @State private var autoRechargeTriggerUsdDraft: String = "5"
    @State private var autoRechargeTopupUsdDraft: String = "20"

    @State private var newApiKeyNameDraft: String = ""
    @State private var newApiKeyLevelDraft: FabushiApiKeyPermissionLevel = .restricted
    @State private var newApiKeyExpiryDaysDraft: String = "90"

    @State private var newBudgetNameDraft: String = ""
    @State private var newBudgetLimitUsdDraft: String = "50"

    @State private var newByokSlugDraft: String = ""
    @State private var newByokKindDraft: String = "openai_compatible"
    @State private var newByokBaseUrlDraft: String = ""
    @State private var newByokSecretDraft: String = ""

    @Environment(\.openURL) private var openURL
    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var locale: FabushiLocale { theme.locale }

    public init(
        initialSection: String? = nil,
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter
    ) {
        self.initialSection = initialSection
        _viewModel = State(
            initialValue: FabushiBillingViewModel(
                coordinator: coordinator,
                router: router
            )
        )
    }

    public var body: some View {
        ScrollViewReader { proxy in
            List {
                statusAndNoticesSection

                currentPlanSection
                    .id("overview")

                usageRingsSection
                    .id("usage")

                plansAndCheckoutSection
                    .id("plans")

                extraUsageAndAutoRechargeSection
                    .id("controls")

                budgetsSection
                    .id("budgets")

                apiKeysSection
                    .id("api_keys")

                byokProvidersSection
                    .id("byok")

                if !viewModel.summary.invoices.isEmpty {
                    invoicesSection
                        .id("invoices")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(theme.surfacePrimary)
            .navigationTitle(locale == .zhHans ? "订阅与配额中心" : "Billing & Usage")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isConnectProviderPresented = true
                    } label: {
                        Label(
                            locale == .zhHans ? "关联订阅" : "Link Provider",
                            systemImage: "link.badge.plus"
                        )
                    }
                    .accessibilityIdentifier("fabushi.v271.billing.linkProviderToolbarButton")
                }
            }
            .refreshable {
                await viewModel.refreshAll()
                syncAutoRechargeDraftsFromSummary()
            }
            .task(id: viewModel.coordinator.accountScopeGeneration) {
                await viewModel.refreshAll()
                syncAutoRechargeDraftsFromSummary()
                if let section = initialSection?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   !section.isEmpty
                {
                    withAnimation {
                        proxy.scrollTo(section, anchor: .top)
                    }
                }
            }
            .onDisappear {
                viewModel.detachLifecycleHooks()
            }
            .sheet(isPresented: $isConnectProviderPresented) {
                FabushiConnectProviderSheet(viewModel: viewModel)
            }
            .sheet(isPresented: $isRedeemSheetPresented) {
                redeemPromoSheet
            }
            .sheet(isPresented: $isCreateApiKeyPresented) {
                createApiKeySheet
            }
            .sheet(isPresented: $isCreateBudgetPresented) {
                createBudgetSheet
            }
            .sheet(isPresented: $isAddByokPresented) {
                addByokProviderSheet
            }
        }
        .accessibilityIdentifier("fabushi.v271.billing.centerView")
    }

    // MARK: - Status, Offline Cache & Composer Limit Banner

    @ViewBuilder
    private var statusAndNoticesSection: some View {
        if viewModel.summary.isCachedOffline || viewModel.usageLimits.isCachedOffline {
            Section {
                Label(
                    locale == .zhHans
                        ? "当前离线，正在展示上次同步的本地加密缓存数据。"
                        : "Offline — showing cached billing snapshot from last sync.",
                    systemImage: "wifi.slash"
                )
                .fabushiFont(.caption)
                .foregroundStyle(theme.warningColor)
            }
        }

        if let notice = viewModel.activeSessionLimitNotice {
            Section {
                FabushiSessionLimitBannerView(
                    notice: notice,
                    onEnableExtraUsage: {
                        Task { _ = await viewModel.setExtraUsage(enabled: true, locale: locale) }
                    },
                    onOpenBilling: {
                        viewModel.clearSessionLimitNotice()
                    },
                    onConnectProvider: {
                        isConnectProviderPresented = true
                    },
                    onDismiss: {
                        viewModel.clearSessionLimitNotice()
                    }
                )
            }
        }

        if let err = viewModel.lastErrorMessage, !err.isEmpty {
            Section {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.destructiveColor)
            }
        }
    }

    // MARK: - Current Plan & Credit Balance Hero Card

    private var currentPlanSection: some View {
        Section(locale == .zhHans ? "当前套餐与余额" : "Current Plan & Balance") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(viewModel.summary.planTier.displayName(locale: locale))
                            .fabushiFont(.title2)
                            .foregroundStyle(theme.textPrimary)
                            .accessibilityIdentifier("fabushi.v271.billing.currentPlanLabel")

                        if let wsName = viewModel.summary.workspaceName, !wsName.isEmpty {
                            Text(wsName)
                                .fabushiFont(.caption)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(locale == .zhHans ? "信用额度余额" : "Credit Balance")
                            .fabushiFont(.caption2)
                            .foregroundStyle(theme.textSecondary)
                        Text(FabushiBillingFormatters.formatUsdMicros(viewModel.summary.creditBalanceMicros))
                            .fabushiFont(.title3)
                            .monospacedDigit()
                            .foregroundStyle(theme.accentColor)
                            .accessibilityIdentifier("fabushi.v271.billing.creditBalanceLabel")
                    }
                }

                if let sub = viewModel.summary.subscription {
                    HStack(spacing: 8) {
                        Label(
                            sub.cancelAtPeriodEnd
                                ? (locale == .zhHans ? "周期结束时取消" : "Cancels at period end")
                                : (locale == .zhHans ? "订阅状态：\(sub.status)" : "Status: \(sub.status)"),
                            systemImage: sub.cancelAtPeriodEnd ? "clock.badge.exclamationmark" : "checkmark.seal.fill"
                        )
                        .fabushiFont(.caption)
                        .foregroundStyle(sub.cancelAtPeriodEnd ? theme.warningColor : theme.successColor)

                        Spacer()

                        Text(sub.paymentRail.rawValue)
                            .fabushiFont(.monospacedCaption)
                            .foregroundStyle(theme.textSecondary)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        isConnectProviderPresented = true
                    } label: {
                        Label(
                            locale == .zhHans ? "关联已有订阅" : "Link Subscription",
                            systemImage: "link"
                        )
                        .fabushiFont(.footnote)
                        .foregroundStyle(theme.accentForegroundColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.accentColor, in: Capsule())
                        .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("fabushi.v271.billing.linkSubscriptionButton")

                    Button {
                        isRedeemSheetPresented = true
                    } label: {
                        Label(
                            locale == .zhHans ? "兑换优惠码" : "Redeem Code",
                            systemImage: "ticket.fill"
                        )
                        .fabushiFont(.footnote)
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.surfaceElevated, in: Capsule())
                        .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("fabushi.v271.billing.redeemCodeButton")

                    Button {
                        Task {
                            if let portal = await viewModel.openBillingPortal(locale: locale),
                               let url = URL(string: portal.url)
                            {
                                openURL(url)
                            }
                        }
                    } label: {
                        Label(
                            locale == .zhHans ? "账单门户" : "Portal",
                            systemImage: "arrow.up.right.square"
                        )
                        .fabushiFont(.footnote)
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(theme.surfaceElevated, in: Capsule())
                        .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Dual Concentric Usage Rings Section

    private var usageRingsSection: some View {
        Section(locale == .zhHans ? "AI 配额双环与三周期余量" : "Usage Rings & Allowance Windows") {
            FabushiUsageRingsView(
                windows: viewModel.activeGoWindows,
                variant: .detail,
                unavailable: viewModel.activeGoWindows == nil
            )

            if !viewModel.usageLimits.budgets.isEmpty {
                ForEach(viewModel.usageLimits.budgets) { budget in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(budget.name ?? budget.audienceType)
                                .fabushiFont(.subheadline)
                                .foregroundStyle(theme.textPrimary)
                            Spacer()
                            Text(
                                "\(FabushiBillingFormatters.formatUsdMicros(budget.spentMicros)) / \(FabushiBillingFormatters.formatUsdMicros(budget.monthlyLimitMicros))"
                            )
                            .fabushiFont(.monospacedCaption)
                            .foregroundStyle(theme.textSecondary)
                        }
                        ProgressView(value: min(max(budget.percent / 100.0, 0.0), 1.0))
                            .tint(budget.percent >= 90 ? theme.destructiveColor : theme.accentColor)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: - Plan Upgrades, StoreKit 2 Server Verification & Credits Checkout

    private var plansAndCheckoutSection: some View {
        Section(locale == .zhHans ? "升级套餐与 StoreKit 2 订阅" : "Upgrade Plans & StoreKit 2") {
            let goPlans: [FabushiPlanCatalogEntryDto] = {
                let serverPlans = viewModel.effectivePlansCatalog.filter { $0.planId.isGoPlan }
                if !serverPlans.isEmpty { return serverPlans }
                return [
                    FabushiPlanCatalogEntryDto(
                        planId: .go,
                        name: "Fabushi Go",
                        monthlyUsdMicros: 10_000_000,
                        features: [
                            locale == .zhHans ? "5小时滚动 + 每周 + 每月配额窗口" : "5h rolling, weekly & monthly allowance windows"
                        ]
                    ),
                    FabushiPlanCatalogEntryDto(
                        planId: .goPlus,
                        name: "Fabushi Go Plus",
                        monthlyUsdMicros: 20_000_000,
                        features: [
                            locale == .zhHans ? "更高配额上限与优先推理路由" : "Higher quota caps and priority inference routing"
                        ]
                    ),
                    FabushiPlanCatalogEntryDto(
                        planId: .goTeam,
                        name: "Fabushi Go Teams",
                        monthlyUsdMicros: 30_000_000,
                        minSeats: 2,
                        perSeat: true,
                        features: [
                            locale == .zhHans ? "团队共享预算、API 密钥与 BYOK 管理" : "Shared team budgets, scoped API keys & BYOK"
                        ]
                    ),
                ]
            }()

            ForEach(goPlans) { plan in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(plan.name)
                                    .fabushiFont(.headline)
                                    .foregroundStyle(theme.textPrimary)
                                if viewModel.summary.planTier == plan.planId {
                                    Text(locale == .zhHans ? "当前" : "Current")
                                        .fabushiFont(.caption2)
                                        .foregroundStyle(theme.successColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(theme.surfaceElevated, in: Capsule())
                                }
                            }
                            if let firstFeature = plan.features.first {
                                Text(firstFeature)
                                    .fabushiFont(.caption)
                                    .foregroundStyle(theme.textSecondary)
                            }
                        }
                        Spacer()
                        let displayPrice: String = {
                            if let sku = plan.planId.storeKitProductId,
                               let livePrice = viewModel.storeKitDisplayPrices[sku]
                            {
                                return livePrice
                            }
                            return "\(FabushiBillingFormatters.formatUsdMicros(plan.monthlyUsdMicros))/mo"
                        }()
                        Text(displayPrice)
                            .fabushiFont(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(theme.accentColor)
                    }

                    HStack(spacing: 8) {
                        if let sku = plan.planId.storeKitProductId {
                            Button {
                                Task {
                                    _ = await viewModel.purchasePlanViaStoreKit(
                                        productId: sku,
                                        locale: locale
                                    )
                                }
                            } label: {
                                Label(
                                    locale == .zhHans ? "App Store 订阅" : "Subscribe via App Store",
                                    systemImage: "apple.logo"
                                )
                                .fabushiFont(.footnote)
                                .foregroundStyle(theme.accentForegroundColor)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(theme.accentColor, in: Capsule())
                                .fabushiMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.isPurchasingStoreKit)
                        }

                        if viewModel.summary.creditBalanceMicros >= plan.monthlyUsdMicros {
                            Button {
                                Task {
                                    _ = await viewModel.checkoutSubscription(
                                        planId: plan.planId,
                                        rail: .credit,
                                        seatCount: plan.minSeats,
                                        locale: locale
                                    )
                                }
                            } label: {
                                Text(locale == .zhHans ? "余额开通" : "Pay with Credits")
                                    .fabushiFont(.footnote)
                                    .foregroundStyle(theme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(theme.surfaceElevated, in: Capsule())
                                    .fabushiMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.isMutating)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            // Prepaid Credits Quick Top-Up (StoreKit 2 SKUs matching server billing_cn.rs)
            VStack(alignment: .leading, spacing: 8) {
                Text(locale == .zhHans ? "预付 AI 额度充值" : "Prepaid Credits Top-Up")
                    .fabushiFont(.subheadline)
                    .foregroundStyle(theme.textPrimary)

                HStack(spacing: 8) {
                    creditTopupButton(label: "$10", sku: "fabushi.credits_10")
                    creditTopupButton(label: "$50", sku: "fabushi.credits_50")
                    creditTopupButton(label: "$100", sku: "fabushi.credits_100")
                }
            }
            .padding(.vertical, 4)

            Button {
                Task { _ = await viewModel.restoreStoreKitPurchases(locale: locale) }
            } label: {
                HStack {
                    Label(
                        locale == .zhHans ? "恢复 App Store 购买并同步服务器" : "Restore App Store Purchases",
                        systemImage: "arrow.clockwise.circle"
                    )
                    .fabushiFont(.body)
                    .foregroundStyle(theme.accentColor)
                    Spacer()
                    if viewModel.isPurchasingStoreKit {
                        ProgressView()
                    }
                }
                .fabushiMinimumTouchTarget()
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isPurchasingStoreKit)
            .accessibilityIdentifier("fabushi.v271.billing.restoreStoreKitButton")

            if let iap = viewModel.lastIapVerification {
                Label(
                    locale == .zhHans
                        ? "已通过服务器校验：\(iap.productId)（交易 \(iap.transactionId)）"
                        : "Server verified: \(iap.productId) (tx \(iap.transactionId))",
                    systemImage: "checkmark.shield.fill"
                )
                .fabushiFont(.caption)
                .foregroundStyle(theme.successColor)
            }

            if viewModel.summary.subscription != nil {
                Button(role: .destructive) {
                    Task { _ = await viewModel.cancelSubscription(immediate: false, locale: locale) }
                } label: {
                    Text(locale == .zhHans ? "在当前周期结束时取消订阅" : "Cancel Subscription at Period End")
                        .fabushiFont(.footnote)
                        .foregroundStyle(theme.destructiveColor)
                        .fabushiMinimumTouchTarget()
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func creditTopupButton(label: String, sku: String) -> some View {
        Button {
            Task {
                _ = await viewModel.purchasePlanViaStoreKit(productId: sku, locale: locale)
            }
        } label: {
            Text(viewModel.storeKitDisplayPrices[sku] ?? label)
                .fabushiFont(.footnote)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(theme.surfaceElevated, in: Capsule())
                .fabushiMinimumTouchTarget()
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isPurchasingStoreKit)
    }

    // MARK: - Extra Usage & Auto-Recharge Controls

    private var extraUsageAndAutoRechargeSection: some View {
        Section(locale == .zhHans ? "超额续用与自动充值" : "Extra Usage & Auto-Recharge") {
            Toggle(
                isOn: Binding(
                    get: { viewModel.summary.extraUsageEnabled },
                    set: { newVal in
                        Task { _ = await viewModel.setExtraUsage(enabled: newVal, locale: locale) }
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(locale == .zhHans ? "开启超额自动续用 (Extra Usage)" : "Extra Usage Credit Overflow")
                        .fabushiFont(.body)
                        .foregroundStyle(theme.textPrimary)
                    Text(
                        locale == .zhHans
                            ? "当 Go 周期配额用尽时自动扣除信用余额，避免对话中断。"
                            : "Automatically bill credit balance when Go windows hit 100%."
                    )
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.textSecondary)
                }
            }
            .accessibilityIdentifier("fabushi.v271.billing.extraUsageToggle")

            Toggle(
                locale == .zhHans ? "余额不足时自动充值" : "Enable Auto-Recharge",
                isOn: $autoRechargeEnabledDraft
            )
            .fabushiFont(.body)

            if autoRechargeEnabledDraft {
                HStack {
                    Text(locale == .zhHans ? "触发阈值 (USD)" : "Trigger Below (USD)")
                        .fabushiFont(.subheadline)
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    TextField("5", text: $autoRechargeTriggerUsdDraft)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .fabushiFont(.body)
                }

                HStack {
                    Text(locale == .zhHans ? "充值金额 (USD)" : "Top-Up Amount (USD)")
                        .fabushiFont(.subheadline)
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    TextField("20", text: $autoRechargeTopupUsdDraft)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .fabushiFont(.body)
                }
            }

            Button {
                let triggerUsd = Double(autoRechargeTriggerUsdDraft) ?? 5.0
                let topupUsd = Double(autoRechargeTopupUsdDraft) ?? 20.0
                Task {
                    _ = await viewModel.setAutoRecharge(
                        enabled: autoRechargeEnabledDraft,
                        triggerUsdMicros: Int64(max(0, triggerUsd) * 1_000_000),
                        topupUsdMicros: Int64(max(1, topupUsd) * 1_000_000),
                        locale: locale
                    )
                }
            } label: {
                Text(locale == .zhHans ? "保存自动充值设置" : "Save Auto-Recharge Rule")
                    .fabushiFont(.subheadline)
                    .foregroundStyle(theme.accentColor)
                    .fabushiMinimumTouchTarget()
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isMutating)
        }
    }

    // MARK: - Monthly Budgets Section

    private var budgetsSection: some View {
        Section {
            if viewModel.budgets.isEmpty {
                Text(locale == .zhHans ? "尚未配置月度支出上限策略" : "No monthly budget caps configured")
                    .fabushiFont(.footnote)
                    .foregroundStyle(theme.textSecondary)
            } else {
                ForEach(viewModel.budgets) { policy in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(policy.name ?? policy.audienceType)
                                .fabushiFont(.subheadline)
                                .foregroundStyle(theme.textPrimary)
                            Text(
                                "\(FabushiBillingFormatters.formatUsdMicros(policy.monthlyLimitMicros)) / mo · \(policy.coverage)"
                            )
                            .fabushiFont(.caption)
                            .foregroundStyle(theme.textSecondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Task { _ = await viewModel.deleteBudget(policyId: policy.policyId, locale: locale) }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(theme.destructiveColor)
                                .fabushiMinimumTouchTarget()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Button {
                isCreateBudgetPresented = true
            } label: {
                Label(
                    locale == .zhHans ? "新增月度预算上限" : "Add Monthly Budget Cap",
                    systemImage: "plus.circle"
                )
                .fabushiFont(.subheadline)
                .foregroundStyle(theme.accentColor)
                .fabushiMinimumTouchTarget()
            }
            .buttonStyle(.plain)
        } header: {
            Text(locale == .zhHans ? "工作区预算策略" : "Monthly Budgets")
        }
    }

    // MARK: - Scoped `fb_sk_*` API Keys Manager

    private var apiKeysSection: some View {
        Section {
            if let secretOnce = viewModel.revealedApiKeySecretOnce, !secretOnce.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        locale == .zhHans ? "新密钥仅显示一次，请立即安全复制" : "Save this API key now — it won't be shown again",
                        systemImage: "key.fill"
                    )
                    .fabushiFont(.subheadline)
                    .foregroundStyle(theme.warningColor)

                    Text(secretOnce)
                        .fabushiFont(.monospacedCaption)
                        .foregroundStyle(theme.textPrimary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("fabushi.v271.billing.apiKeySecretOnce")

                    HStack(spacing: 10) {
                        Button {
                            viewModel.copyRevealedApiKeyToSecureClipboard(locale: locale)
                        } label: {
                            Label(locale == .zhHans ? "安全复制" : "Secure Copy", systemImage: "doc.on.doc")
                                .fabushiFont(.footnote)
                                .foregroundStyle(theme.accentForegroundColor)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(theme.accentColor, in: Capsule())
                                .fabushiMinimumTouchTarget()
                        }
                        .buttonStyle(.plain)

                        Button {
                            viewModel.dismissRevealedApiKey()
                        } label: {
                            Text(locale == .zhHans ? "我已保存" : "Done")
                                .fabushiFont(.footnote)
                                .foregroundStyle(theme.textSecondary)
                                .fabushiMinimumTouchTarget()
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            if viewModel.apiKeys.isEmpty {
                Text(locale == .zhHans ? "暂无工作区 API 密钥" : "No scoped API keys yet")
                    .fabushiFont(.footnote)
                    .foregroundStyle(theme.textSecondary)
            } else {
                ForEach(viewModel.apiKeys) { key in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key.name)
                                .fabushiFont(.subheadline)
                                .foregroundStyle(theme.textPrimary)
                            Text("\(key.keyPrefix)… · \(key.permissionLevel.rawValue)")
                                .fabushiFont(.monospacedCaption)
                                .foregroundStyle(theme.textSecondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Task { _ = await viewModel.revokeApiKey(keyId: key.keyId, locale: locale) }
                        } label: {
                            Text(locale == .zhHans ? "吊销" : "Revoke")
                                .fabushiFont(.caption)
                                .foregroundStyle(theme.destructiveColor)
                                .fabushiMinimumTouchTarget()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Button {
                isCreateApiKeyPresented = true
            } label: {
                Label(
                    locale == .zhHans ? "创建作用域 API 密钥 (fb_sk_*)" : "Create Scoped API Key (fb_sk_*)",
                    systemImage: "plus.circle"
                )
                .fabushiFont(.subheadline)
                .foregroundStyle(theme.accentColor)
                .fabushiMinimumTouchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("fabushi.v271.billing.createApiKeyButton")
        } header: {
            Text(locale == .zhHans ? "作用域 API 密钥 (fb_sk_*)" : "Scoped API Keys (fb_sk_*)")
        }
    }

    // MARK: - Workspace BYOK Providers Section

    private var byokProvidersSection: some View {
        Section {
            if viewModel.byokProviders.isEmpty {
                Text(locale == .zhHans ? "暂无工作区自带密钥 (BYOK) 提供商" : "No workspace BYOK providers configured")
                    .fabushiFont(.footnote)
                    .foregroundStyle(theme.textSecondary)
            } else {
                ForEach(viewModel.byokProviders) { provider in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(provider.displayName)
                                .fabushiFont(.subheadline)
                                .foregroundStyle(theme.textPrimary)
                            Text("console-\(provider.slug) · \(provider.providerKind)")
                                .fabushiFont(.monospacedCaption)
                                .foregroundStyle(theme.textSecondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Task { _ = await viewModel.deleteByokProvider(slug: provider.slug, locale: locale) }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(theme.destructiveColor)
                                .fabushiMinimumTouchTarget()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Button {
                isAddByokPresented = true
            } label: {
                Label(
                    locale == .zhHans ? "添加 BYOK 提供商" : "Add BYOK Provider",
                    systemImage: "plus.circle"
                )
                .fabushiFont(.subheadline)
                .foregroundStyle(theme.accentColor)
                .fabushiMinimumTouchTarget()
            }
            .buttonStyle(.plain)
        } header: {
            Text(locale == .zhHans ? "自带密钥提供商 (BYOK)" : "BYOK Providers")
        }
    }

    // MARK: - Invoices Section

    private var invoicesSection: some View {
        Section(locale == .zhHans ? "账单与收据" : "Invoices & Receipts") {
            ForEach(viewModel.summary.invoices) { inv in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(inv.entryKind)
                            .fabushiFont(.subheadline)
                            .foregroundStyle(theme.textPrimary)
                        Text("\(inv.rail.rawValue) · \(inv.status)")
                            .fabushiFont(.caption2)
                            .foregroundStyle(theme.textSecondary)
                    }
                    Spacer()
                    Text(FabushiBillingFormatters.formatUsdMicros(inv.totalMicros))
                        .fabushiFont(.monospacedCaption)
                        .foregroundStyle(theme.textPrimary)
                }
            }
        }
    }

    // MARK: - Modal Sheets

    private var redeemPromoSheet: some View {
        NavigationStack {
            Form {
                Section(locale == .zhHans ? "输入兑换码" : "Enter Promo or Gift Code") {
                    TextField("FABUSHI-XXXX-XXXX", text: $redeemCodeDraft)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .fabushiFont(.body)
                }
                Section {
                    Button {
                        Task {
                            let res = await viewModel.redeemCode(redeemCodeDraft, locale: locale)
                            if res?.ok == true {
                                redeemCodeDraft = ""
                                isRedeemSheetPresented = false
                            }
                        }
                    } label: {
                        Text(locale == .zhHans ? "立即兑换" : "Redeem Now")
                            .fabushiFont(.headline)
                            .foregroundStyle(theme.accentColor)
                            .frame(maxWidth: .infinity)
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(redeemCodeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle(locale == .zhHans ? "兑换优惠码" : "Redeem Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(locale == .zhHans ? "取消" : "Cancel") {
                        isRedeemSheetPresented = false
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var createApiKeySheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(locale == .zhHans ? "密钥名称（如 iOS 自动化）" : "Key Name (e.g. CI Runner)", text: $newApiKeyNameDraft)
                        .fabushiFont(.body)
                    Picker(locale == .zhHans ? "权限级别" : "Permission Level", selection: $newApiKeyLevelDraft) {
                        Text(locale == .zhHans ? "全部权限" : "All").tag(FabushiApiKeyPermissionLevel.all)
                        Text(locale == .zhHans ? "受限权限" : "Restricted").tag(FabushiApiKeyPermissionLevel.restricted)
                        Text(locale == .zhHans ? "只读" : "Read Only").tag(FabushiApiKeyPermissionLevel.readOnly)
                    }
                    TextField(locale == .zhHans ? "有效期天数（1–365，可留空）" : "Expires in days (1-365, optional)", text: $newApiKeyExpiryDaysDraft)
                        .keyboardType(.numberPad)
                        .fabushiFont(.body)
                }
                Section {
                    Button {
                        let days = UInt32(newApiKeyExpiryDaysDraft.trimmingCharacters(in: .whitespacesAndNewlines))
                        let defaultScopes: [String] = newApiKeyLevelDraft == .restricted
                            ? ["models:read", "models:request", "usage:read"]
                            : []
                        Task {
                            let created = await viewModel.createApiKey(
                                name: newApiKeyNameDraft,
                                permissionLevel: newApiKeyLevelDraft,
                                scopes: defaultScopes,
                                expiresInDays: days,
                                locale: locale
                            )
                            if created != nil {
                                newApiKeyNameDraft = ""
                                isCreateApiKeyPresented = false
                            }
                        }
                    } label: {
                        Text(locale == .zhHans ? "生成密钥" : "Generate API Key")
                            .fabushiFont(.headline)
                            .foregroundStyle(theme.accentColor)
                            .frame(maxWidth: .infinity)
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(newApiKeyNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle(locale == .zhHans ? "新建 API 密钥" : "New Scoped API Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(locale == .zhHans ? "取消" : "Cancel") {
                        isCreateApiKeyPresented = false
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var createBudgetSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(locale == .zhHans ? "策略名称（可选）" : "Policy Name (optional)", text: $newBudgetNameDraft)
                        .fabushiFont(.body)
                    TextField(locale == .zhHans ? "每月限额 (USD)" : "Monthly Limit (USD)", text: $newBudgetLimitUsdDraft)
                        .keyboardType(.decimalPad)
                        .fabushiFont(.body)
                }
                Section {
                    Button {
                        let usd = Double(newBudgetLimitUsdDraft) ?? 50.0
                        Task {
                            let created = await viewModel.createBudget(
                                name: newBudgetNameDraft,
                                monthlyLimitMicros: Int64(max(1, usd) * 1_000_000),
                                locale: locale
                            )
                            if created != nil {
                                newBudgetNameDraft = ""
                                isCreateBudgetPresented = false
                            }
                        }
                    } label: {
                        Text(locale == .zhHans ? "保存预算策略" : "Create Budget Policy")
                            .fabushiFont(.headline)
                            .foregroundStyle(theme.accentColor)
                            .frame(maxWidth: .infinity)
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(locale == .zhHans ? "新增预算上限" : "Add Monthly Budget")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(locale == .zhHans ? "取消" : "Cancel") {
                        isCreateBudgetPresented = false
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var addByokProviderSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(locale == .zhHans ? "标识符 slug（如 acme-llm）" : "Slug (e.g. acme-llm)", text: $newByokSlugDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .fabushiFont(.body)
                    Picker(locale == .zhHans ? "协议类型" : "Protocol", selection: $newByokKindDraft) {
                        Text("OpenAI Compatible").tag("openai_compatible")
                        Text("Anthropic").tag("anthropic")
                        Text("Google Gemini").tag("google")
                    }
                    TextField("https://api.provider.example/v1", text: $newByokBaseUrlDraft)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .fabushiFont(.body)
                    SecureField(locale == .zhHans ? "上游 API Key" : "Upstream API Key", text: $newByokSecretDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .fabushiFont(.monospacedCaption)
                }
                Section {
                    Button {
                        Task {
                            let saved = await viewModel.upsertByokProvider(
                                slug: newByokSlugDraft,
                                providerKind: newByokKindDraft,
                                displayName: newByokSlugDraft,
                                baseUrl: newByokBaseUrlDraft,
                                apiKeySecret: newByokSecretDraft,
                                locale: locale
                            )
                            if saved != nil {
                                newByokSlugDraft = ""
                                newByokBaseUrlDraft = ""
                                newByokSecretDraft = ""
                                isAddByokPresented = false
                            }
                        }
                    } label: {
                        Text(locale == .zhHans ? "保存 BYOK 提供商" : "Save BYOK Provider")
                            .fabushiFont(.headline)
                            .foregroundStyle(theme.accentColor)
                            .frame(maxWidth: .infinity)
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(
                        newByokSlugDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || newByokBaseUrlDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
            .navigationTitle(locale == .zhHans ? "添加 BYOK 提供商" : "Add BYOK Provider")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(locale == .zhHans ? "取消" : "Cancel") {
                        isAddByokPresented = false
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func syncAutoRechargeDraftsFromSummary() {
        if let ar = viewModel.summary.autoRecharge {
            autoRechargeEnabledDraft = ar.enabled
            autoRechargeTriggerUsdDraft = String(format: "%.0f", Double(ar.triggerUsdMicros) / 1_000_000.0)
            autoRechargeTopupUsdDraft = String(format: "%.0f", Double(ar.topupUsdMicros) / 1_000_000.0)
        }
    }
}
