import Foundation
import Observation
import os
import StoreKit

/// Generation-fenced `@MainActor @Observable` ViewModel driving Milestone B Pillar 2:
/// Subscriptions, Dual Usage Rings & Quotas, StoreKit 2 Server Receipt Verification
/// (`POST /api/v1/billing/iap/verify`), Promo Redeem, Budgets, Scoped `fb_sk_*` API Keys,
/// BYOK Providers, and Link-Subscription OAuth/PKCE + Paste-Redirect + Device Flow + Credentials.
@MainActor
@Observable
public final class FabushiBillingViewModel {
    public let coordinator: FabushiCoordinator
    public let router: ShellNavigationRouter

    // MARK: - Billing & Usage State

    public private(set) var summary: FabushiBillingSummaryDto = FabushiBillingSummaryDto()
    public private(set) var usageLimits: FabushiUsageLimitsInfoDto = FabushiUsageLimitsInfoDto()
    public private(set) var plans: [FabushiPlanCatalogEntryDto] = []
    public private(set) var budgets: [FabushiBudgetPolicyDto] = []
    public private(set) var apiKeys: [FabushiScopedApiKeyDto] = []
    public private(set) var byokProviders: [FabushiWorkspaceByokProviderDto] = []
    public private(set) var inferenceModels: [FabushiInferenceModelDto] = []
    public private(set) var storeKitDisplayPrices: [String: String] = [:]

    public private(set) var revealedApiKeySecretOnce: String? = nil
    public private(set) var lastRedeemResult: FabushiRedeemBillingCodeResponseDto? = nil
    public private(set) var lastCheckout: FabushiCheckoutResponseDto? = nil
    public private(set) var lastIapVerification: FabushiIapVerifyResponseDto? = nil
    public private(set) var activeSessionLimitNotice: FabushiSessionLimitNotice? = nil

    // MARK: - Link-Subscription Integrations & Credentials State

    public private(set) var integrations: [FabushiIntegrationViewDto] = []
    public private(set) var credentials: [FabushiCredentialSummaryDto] = []
    public private(set) var activeOAuthAttempt: FabushiStartOAuthResponseDto? = nil
    public private(set) var lastOAuthStatus: FabushiOAuthAttemptStatusDto? = nil
    public private(set) var isPollingOAuth: Bool = false

    // MARK: - Lifecycle & Status

    public private(set) var isLoading: Bool = false
    public private(set) var isMutating: Bool = false
    public private(set) var isPurchasingStoreKit: Bool = false
    public private(set) var lastErrorMessage: String? = nil
    public private(set) var lastSuccessMessage: String? = nil
    public private(set) var observedGeneration: UInt64

    @ObservationIgnored private let purgerId = "v271.billing.\(UUID().uuidString)"
    @ObservationIgnored private var oauthPollTask: Task<Void, Never>? = nil

    public init(
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter
    ) {
        self.coordinator = coordinator
        self.router = router
        self.observedGeneration = coordinator.accountScopeGeneration
        installAccountResetHooks()
    }

    public var activeGoWindows: FabushiGoAllowanceWindowsDto? {
        usageLimits.go ?? summary.goUsage
    }

    public var effectivePlansCatalog: [FabushiPlanCatalogEntryDto] {
        plans.isEmpty ? summary.catalog : plans
    }

    // MARK: - Generation Fencing & Account-Switch Wipe

    private func installAccountResetHooks() {
        coordinator.registerAccountSecretsPurger(id: purgerId) { [weak self] _ in
            self?.resetStateForAccountScopeChange()
        }
        coordinator.registerServerSwitchSecretsPurger(id: purgerId) { [weak self] in
            self?.resetStateForAccountScopeChange()
        }
    }

    public func detachLifecycleHooks() {
        oauthPollTask?.cancel()
        oauthPollTask = nil
        coordinator.unregisterAccountSecretsPurger(id: purgerId)
        coordinator.unregisterServerSwitchSecretsPurger(id: purgerId)
    }

    public func reconcileAccountScopeIfNeeded() {
        let current = coordinator.accountScopeGeneration
        guard current != observedGeneration else { return }
        resetStateForAccountScopeChange()
    }

    private func resetStateForAccountScopeChange() {
        oauthPollTask?.cancel()
        oauthPollTask = nil
        observedGeneration = coordinator.accountScopeGeneration
        summary = FabushiBillingSummaryDto()
        usageLimits = FabushiUsageLimitsInfoDto()
        plans = []
        budgets = []
        apiKeys = []
        byokProviders = []
        inferenceModels = []
        revealedApiKeySecretOnce = nil
        lastRedeemResult = nil
        lastCheckout = nil
        lastIapVerification = nil
        activeSessionLimitNotice = nil
        integrations = []
        credentials = []
        activeOAuthAttempt = nil
        lastOAuthStatus = nil
        isPollingOAuth = false
        isLoading = false
        isMutating = false
        isPurchasingStoreKit = false
        lastErrorMessage = nil
        lastSuccessMessage = nil
    }

    private func captureError(_ error: Error) {
        let desc = error.localizedDescription
        lastErrorMessage = desc
        if let parsed = FabushiSessionLimitNotice.parse(from: desc) {
            activeSessionLimitNotice = parsed
        }
    }

    public func clearSessionLimitNotice() {
        activeSessionLimitNotice = nil
    }

    public func dismissRevealedApiKey() {
        revealedApiKeySecretOnce = nil
    }

    public func copyRevealedApiKeyToSecureClipboard(locale: FabushiLocale = .en) {
        guard let secret = revealedApiKeySecretOnce, !secret.isEmpty else { return }
        _ = FabushiSecureClipboard.copySensitive(secret)
        router.toastController.showNonChatToast(
            locale == .zhHans ? "密钥已安全复制（60秒后自动清除）" : "API key copied securely (expires in 60s)",
            isError: false
        )
    }

    // MARK: - Refresh Billing & Usage

    public func refreshAll() async {
        reconcileAccountScopeIfNeeded()
        isLoading = true
        lastErrorMessage = nil
        defer { isLoading = false }

        await refreshPlans()
        await refreshSummary()
        await refreshUsageLimits()
        await refreshBudgets()
        await refreshApiKeys()
        await refreshByokProviders()
        await refreshStoreKitCatalog()
    }

    public func refreshSummary() async {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        do {
            let fetched: FabushiBillingSummaryDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("getSummary"),
                params: FabushiEmptyParams()
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            summary = fetched
            if plans.isEmpty && !fetched.catalog.isEmpty {
                plans = fetched.catalog
            }
            lastErrorMessage = nil
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            captureError(error)
        }
    }

    public func refreshUsageLimits() async {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        do {
            let fetched: FabushiUsageLimitsInfoDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("usageLimits"),
                params: FabushiEmptyParams()
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            usageLimits = fetched
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            captureError(error)
        }
    }

    public func refreshPlans() async {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        do {
            let fetched: FabushiPlansCatalogResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("plans"),
                params: FabushiEmptyParams()
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            plans = fetched.plans
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            // Non-fatal if catalog also comes inside summary.
        }
    }

    public func refreshBudgets() async {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        do {
            let fetched: FabushiBudgetsListResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("listBudgets"),
                params: FabushiEmptyParams()
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            budgets = fetched.budgets
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return }
        }
    }

    public func refreshApiKeys() async {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        do {
            let fetched: FabushiApiKeysListResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("listApiKeys"),
                params: FabushiEmptyParams()
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            apiKeys = fetched.apiKeys
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return }
        }
    }

    public func refreshByokProviders() async {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        do {
            let fetched: FabushiByokProvidersListResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("listByokProviders"),
                params: FabushiEmptyParams()
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            byokProviders = fetched.providers
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return }
        }
    }

    public func refreshInferenceModels() async {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        do {
            let fetched: FabushiInferenceModelsResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("inferenceModels"),
                params: FabushiEmptyParams()
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            inferenceModels = fetched.data
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return }
        }
    }

    // MARK: - StoreKit 2 & Server Receipt Verification (`POST /api/v1/billing/iap/verify`)

    public func refreshStoreKitCatalog() async {
        let productIds = ["fabushi.go", "fabushi.go_plus", "fabushi.go_team", "fabushi.credits_10", "fabushi.credits_50", "fabushi.credits_100"]
        let fetchedPrices: [String: String]? = await withCheckedContinuation { continuation in
            let settled = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable ([String: String]?) -> Void = { value in
                let shouldResume = settled.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: value)
                }
            }
            Task {
                guard let products = try? await Product.products(for: productIds) else {
                    finish(nil)
                    return
                }
                var map: [String: String] = [:]
                for product in products {
                    map[product.id] = product.displayPrice
                }
                finish(map)
            }
            Task {
                try? await Task.sleep(for: .seconds(2))
                finish(nil)
            }
        }
        if let fetchedPrices {
            storeKitDisplayPrices = fetchedPrices
        }
    }

    @discardableResult
    public func verifyIap(
        signedTransactionInfo: String,
        productId: String? = nil,
        transactionId: String? = nil,
        locale: FabushiLocale = .en
    ) async -> FabushiIapVerifyResponseDto? {
        reconcileAccountScopeIfNeeded()
        let trimmedJws = signedTransactionInfo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedJws.isEmpty else {
            lastErrorMessage = locale == .zhHans ? "缺少 StoreKit 2 签名交易凭据" : "Missing StoreKit 2 signed transaction JWS"
            return nil
        }
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct VerifyIapParams: Encodable, Sendable {
            let provider: String
            let signed_transaction_info: String
            let product_id: String?
            let transaction_id: String?
        }

        do {
            let res: FabushiIapVerifyResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("verifyIap"),
                params: VerifyIapParams(
                    provider: "apple",
                    signed_transaction_info: trimmedJws,
                    product_id: productId,
                    transaction_id: transactionId
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            lastIapVerification = res
            let msg = locale == .zhHans
                ? "App Store 订阅已在服务器校验生效（\(res.productId)）"
                : "App Store purchase verified on server (\(res.productId))"
            lastSuccessMessage = msg
            router.toastController.showNonChatToast(msg, isError: false)
            await refreshSummary()
            await refreshUsageLimits()
            return res
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func purchasePlanViaStoreKit(
        productId: String,
        locale: FabushiLocale = .en
    ) async -> FabushiIapVerifyResponseDto? {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isPurchasingStoreKit = true
        lastErrorMessage = nil
        defer { isPurchasingStoreKit = false }

        do {
            guard let product = try await Product.products(for: [productId]).first else {
                let msg = locale == .zhHans
                    ? "App Store 暂未返回商品 \(productId)，请稍后重试或使用其他支付方式。"
                    : "App Store product \(productId) is not available right now."
                lastErrorMessage = msg
                router.toastController.showNonChatToast(msg, isError: true)
                return nil
            }
            let purchaseResult = try await product.purchase()
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }

            switch purchaseResult {
            case .success(let verification):
                guard case .verified(let transaction) = verification else {
                    let msg = locale == .zhHans ? "StoreKit 2 本地签名校验失败" : "StoreKit 2 local transaction verification failed"
                    lastErrorMessage = msg
                    router.toastController.showNonChatToast(msg, isError: true)
                    return nil
                }
                let serverResult = await verifyIap(
                    signedTransactionInfo: verification.jwsRepresentation,
                    productId: transaction.productID,
                    transactionId: String(transaction.id),
                    locale: locale
                )
                if serverResult?.ok == true {
                    await transaction.finish()
                }
                return serverResult
            case .pending:
                let msg = locale == .zhHans ? "交易正在等待 App Store 审核确认" : "Purchase is pending App Store approval"
                lastSuccessMessage = msg
                router.toastController.showNonChatToast(msg, isError: false)
                return nil
            case .userCancelled:
                return nil
            @unknown default:
                return nil
            }
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func restoreStoreKitPurchases(locale: FabushiLocale = .en) async -> Int {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isPurchasingStoreKit = true
        lastErrorMessage = nil
        defer { isPurchasingStoreKit = false }

        do {
            try await AppStore.sync()
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return 0 }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return 0
        }

        var verifiedCount = 0
        for await verification in Transaction.currentEntitlements {
            guard coordinator.accountScopeGeneration == capturedGen else { return verifiedCount }
            if case .verified(let transaction) = verification {
                if let res = await verifyIap(
                    signedTransactionInfo: verification.jwsRepresentation,
                    productId: transaction.productID,
                    transactionId: String(transaction.id),
                    locale: locale
                ), res.ok {
                    verifiedCount += 1
                    await transaction.finish()
                }
            }
        }
        if verifiedCount == 0 && lastErrorMessage == nil {
            let msg = locale == .zhHans ? "未发现可恢复的 App Store 订阅" : "No restorable App Store subscriptions found"
            lastSuccessMessage = msg
            router.toastController.showNonChatToast(msg, isError: false)
        }
        return verifiedCount
    }

    // MARK: - Checkout, Redeem, Extra Usage & Auto-Recharge

    @discardableResult
    public func checkoutSubscription(
        planId: FabushiBillingPlanId,
        rail: FabushiBillingPaymentRail,
        seatCount: UInt32? = nil,
        locale: FabushiLocale = .en
    ) async -> FabushiCheckoutResponseDto? {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct SubCheckoutParams: Encodable, Sendable {
            let plan_id: String
            let rail: String
            let seat_count: UInt32?
            let idempotency_key: String
        }

        do {
            let res: FabushiCheckoutResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("checkoutSubscription"),
                params: SubCheckoutParams(
                    plan_id: planId.rawValue,
                    rail: rail.rawValue,
                    seat_count: seatCount,
                    idempotency_key: UUID().uuidString.lowercased()
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            lastCheckout = res
            await refreshSummary()
            return res
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func checkoutCredits(
        amountUsdMicros: Int64,
        rail: FabushiBillingPaymentRail = .stripe,
        locale: FabushiLocale = .en
    ) async -> FabushiCheckoutResponseDto? {
        reconcileAccountScopeIfNeeded()
        guard amountUsdMicros >= 1_000_000 else { return nil }
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct CreditsCheckoutParams: Encodable, Sendable {
            let amount_usd_micros: Int64
            let rail: String
            let idempotency_key: String
        }

        do {
            let res: FabushiCheckoutResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("checkoutCredits"),
                params: CreditsCheckoutParams(
                    amount_usd_micros: amountUsdMicros,
                    rail: rail.rawValue,
                    idempotency_key: UUID().uuidString.lowercased()
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            lastCheckout = res
            return res
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func openBillingPortal(locale: FabushiLocale = .en) async -> FabushiBillingPortalResponseDto? {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        do {
            let res: FabushiBillingPortalResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("portal"),
                params: FabushiEmptyParams()
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            return res
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func cancelSubscription(immediate: Bool = false, locale: FabushiLocale = .en) async -> Bool {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct CancelParams: Encodable, Sendable {
            let immediate: Bool
        }

        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("cancelSubscription"),
                params: CancelParams(immediate: immediate)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            let msg = locale == .zhHans ? "已更新订阅取消状态" : "Subscription cancellation scheduled"
            lastSuccessMessage = msg
            router.toastController.showNonChatToast(msg, isError: false)
            await refreshSummary()
            return true
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    public func setExtraUsage(enabled: Bool, locale: FabushiLocale = .en) async -> Bool {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct ExtraUsageParams: Encodable, Sendable {
            let enabled: Bool
        }

        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("extraUsage"),
                params: ExtraUsageParams(enabled: enabled)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            await refreshSummary()
            await refreshUsageLimits()
            let msg = locale == .zhHans
                ? (enabled ? "已开启超额额度自动续用" : "已关闭超额额度自动续用")
                : (enabled ? "Extra Usage credit overflow enabled" : "Extra Usage credit overflow disabled")
            lastSuccessMessage = msg
            router.toastController.showNonChatToast(msg, isError: false)
            return true
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    public func setAutoRecharge(
        enabled: Bool,
        triggerUsdMicros: Int64,
        topupUsdMicros: Int64,
        locale: FabushiLocale = .en
    ) async -> Bool {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct AutoRechargeParams: Encodable, Sendable {
            let enabled: Bool
            let trigger_usd_micros: Int64
            let topup_usd_micros: Int64
        }

        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("autoRecharge"),
                params: AutoRechargeParams(
                    enabled: enabled,
                    trigger_usd_micros: max(0, triggerUsdMicros),
                    topup_usd_micros: max(1_000_000, topupUsdMicros)
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            await refreshSummary()
            let msg = locale == .zhHans ? "自动充值规则已保存" : "Auto-recharge settings saved"
            lastSuccessMessage = msg
            router.toastController.showNonChatToast(msg, isError: false)
            return true
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    public func redeemCode(
        _ rawCode: String,
        locale: FabushiLocale = .en
    ) async -> FabushiRedeemBillingCodeResponseDto? {
        reconcileAccountScopeIfNeeded()
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return nil }
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct RedeemParams: Encodable, Sendable {
            let code: String
        }

        do {
            let res: FabushiRedeemBillingCodeResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("redeem"),
                params: RedeemParams(code: code)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            lastRedeemResult = res
            let msg = locale == .zhHans
                ? "兑换成功：余额 \(FabushiBillingFormatters.formatUsdMicros(res.newCreditBalanceMicros))"
                : "Redeemed! New credit balance: \(FabushiBillingFormatters.formatUsdMicros(res.newCreditBalanceMicros))"
            lastSuccessMessage = msg
            router.toastController.showNonChatToast(msg, isError: false)
            await refreshSummary()
            await refreshUsageLimits()
            return res
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    // MARK: - Budgets, Scoped API Keys (`fb_sk_*`) & BYOK Providers

    @discardableResult
    public func createBudget(
        name: String?,
        audienceType: String = "workspace",
        monthlyLimitMicros: Int64,
        locale: FabushiLocale = .en
    ) async -> FabushiBudgetPolicyDto? {
        reconcileAccountScopeIfNeeded()
        guard monthlyLimitMicros > 0 else { return nil }
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct CreateBudgetParams: Encodable, Sendable {
            let name: String?
            let audience_type: String
            let monthly_limit_micros: Int64
            let enabled: Bool
        }

        do {
            let created: FabushiBudgetPolicyDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("createBudget"),
                params: CreateBudgetParams(
                    name: name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? name : nil,
                    audience_type: audienceType,
                    monthly_limit_micros: monthlyLimitMicros,
                    enabled: true
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            await refreshBudgets()
            await refreshUsageLimits()
            return created
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func updateBudget(
        policyId: String,
        monthlyLimitMicros: Int64? = nil,
        enabled: Bool? = nil,
        locale: FabushiLocale = .en
    ) async -> FabushiBudgetPolicyDto? {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct UpdateBudgetParams: Encodable, Sendable {
            let id: String
            let monthly_limit_micros: Int64?
            let enabled: Bool?
        }

        do {
            let updated: FabushiBudgetPolicyDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("updateBudget"),
                params: UpdateBudgetParams(
                    id: policyId,
                    monthly_limit_micros: monthlyLimitMicros,
                    enabled: enabled
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            await refreshBudgets()
            return updated
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func deleteBudget(policyId: String, locale: FabushiLocale = .en) async -> Bool {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct IdParam: Encodable, Sendable { let id: String }

        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("deleteBudget"),
                params: IdParam(id: policyId)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            budgets.removeAll { $0.policyId == policyId }
            return true
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    public func createApiKey(
        name: String,
        permissionLevel: FabushiApiKeyPermissionLevel = .all,
        scopes: [String] = [],
        expiresInDays: UInt32? = nil,
        locale: FabushiLocale = .en
    ) async -> FabushiScopedApiKeyDto? {
        reconcileAccountScopeIfNeeded()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct CreateKeyParams: Encodable, Sendable {
            let name: String
            let permission_level: String
            let scopes: [String]
            let expires_in_days: UInt32?
        }

        do {
            let created: FabushiScopedApiKeyDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("createApiKey"),
                params: CreateKeyParams(
                    name: trimmed,
                    permission_level: permissionLevel.rawValue,
                    scopes: scopes,
                    expires_in_days: expiresInDays
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            revealedApiKeySecretOnce = created.secretOnce
            apiKeys.insert(created, at: 0)
            return created
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func revokeApiKey(keyId: String, locale: FabushiLocale = .en) async -> Bool {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct IdParam: Encodable, Sendable { let id: String }

        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("revokeApiKey"),
                params: IdParam(id: keyId)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            apiKeys.removeAll { $0.keyId == keyId }
            let msg = locale == .zhHans ? "API 密钥已吊销" : "API key revoked"
            router.toastController.showNonChatToast(msg, isError: false)
            return true
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    public func upsertByokProvider(
        slug: String,
        providerKind: String,
        displayName: String?,
        baseUrl: String,
        apiKeySecret: String?,
        models: [String] = [],
        locale: FabushiLocale = .en
    ) async -> FabushiWorkspaceByokProviderDto? {
        reconcileAccountScopeIfNeeded()
        let cleanSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBaseUrl = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSlug.isEmpty, !cleanBaseUrl.isEmpty else { return nil }
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct UpsertByokParams: Encodable, Sendable {
            let slug: String
            let provider_kind: String
            let display_name: String?
            let base_url: String
            let api_key_secret: String?
            let models: [String]
            let enabled: Bool
        }

        do {
            let saved: FabushiWorkspaceByokProviderDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("upsertByokProvider"),
                params: UpsertByokParams(
                    slug: cleanSlug,
                    provider_kind: providerKind,
                    display_name: displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? displayName : nil,
                    base_url: cleanBaseUrl,
                    api_key_secret: apiKeySecret?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? apiKeySecret : nil,
                    models: models,
                    enabled: true
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            await refreshByokProviders()
            return saved
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func deleteByokProvider(slug: String, locale: FabushiLocale = .en) async -> Bool {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct SlugParam: Encodable, Sendable { let slug: String }

        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.billing.method("deleteByokProvider"),
                params: SlugParam(slug: slug)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            byokProviders.removeAll { $0.slug == slug }
            return true
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return false
        }
    }

    // MARK: - Link-Subscription Integrations & Multi-Account Credentials

    public func refreshIntegrationsAndCredentials(integrationId: String? = nil) async {
        reconcileAccountScopeIfNeeded()
        isLoading = true
        lastErrorMessage = nil
        defer { isLoading = false }
        await refreshIntegrations()
        await refreshCredentials(integrationId: integrationId)
    }

    public func refreshIntegrations() async {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        do {
            let fetched: FabushiIntegrationsListResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.integrations.method("list"),
                params: FabushiEmptyParams()
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            integrations = fetched.integrations
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            captureError(error)
        }
    }

    public func refreshCredentials(integrationId: String? = nil) async {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration

        struct ListCredsParams: Encodable, Sendable {
            let integration_id: String?
        }

        do {
            let fetched: FabushiCredentialsListResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.credentials.method("list"),
                params: ListCredsParams(integration_id: integrationId)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            credentials = fetched.credentials
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return }
            captureError(error)
        }
    }

    @discardableResult
    public func startOAuth(
        integrationId: String,
        methodId: String? = nil,
        label: String? = nil,
        fields: [String: FabushiJSONValue] = [:],
        locale: FabushiLocale = .en
    ) async -> FabushiStartOAuthResponseDto? {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct StartOAuthParams: Encodable, Sendable {
            let integration_id: String
            let method_id: String?
            let label: String?
            let fields: [String: FabushiJSONValue]
            let start_loopback: Bool
        }

        do {
            let started: FabushiStartOAuthResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.integrations.method("startOAuth"),
                params: StartOAuthParams(
                    integration_id: integrationId,
                    method_id: methodId,
                    label: label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? label : nil,
                    fields: fields,
                    start_loopback: false
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            activeOAuthAttempt = started
            lastOAuthStatus = nil
            return started
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func startDeviceFlow(
        integrationId: String,
        methodId: String? = "device",
        label: String? = nil,
        locale: FabushiLocale = .en
    ) async -> FabushiStartOAuthResponseDto? {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct DeviceStartParams: Encodable, Sendable {
            let integration_id: String
            let method_id: String?
            let label: String?
        }

        do {
            let started: FabushiStartOAuthResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.integrations.method("deviceStart"),
                params: DeviceStartParams(
                    integration_id: integrationId,
                    method_id: methodId,
                    label: label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? label : nil
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            activeOAuthAttempt = started
            lastOAuthStatus = nil
            return started
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func pollOAuthAttempt(
        integrationId: String,
        attemptId: String,
        locale: FabushiLocale = .en
    ) async -> FabushiOAuthAttemptStatusDto? {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration

        struct PollParams: Encodable, Sendable {
            let integration_id: String
            let attempt_id: String
        }

        do {
            let status: FabushiOAuthAttemptStatusDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.integrations.method("oauthPoll"),
                params: PollParams(integration_id: integrationId, attempt_id: attemptId)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            lastOAuthStatus = status
            if status.status == .complete {
                activeOAuthAttempt = nil
                isPollingOAuth = false
                oauthPollTask?.cancel()
                await refreshIntegrationsAndCredentials()
                router.toastController.showNonChatToast(
                    locale == .zhHans ? "已成功连接账号" : "Account connected",
                    isError: false
                )
            } else if status.status.isTerminal {
                isPollingOAuth = false
                oauthPollTask?.cancel()
            }
            return status
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            return nil
        }
    }

    public func beginBackgroundDevicePolling(
        integrationId: String,
        attemptId: String,
        intervalSeconds: Double = 3.0,
        maxAttempts: Int = 40,
        locale: FabushiLocale = .en
    ) {
        oauthPollTask?.cancel()
        isPollingOAuth = true
        let capturedGen = coordinator.accountScopeGeneration
        oauthPollTask = Task { @MainActor [weak self] in
            defer { self?.isPollingOAuth = false }
            for _ in 0..<maxAttempts {
                guard !Task.isCancelled, let self, self.coordinator.accountScopeGeneration == capturedGen else {
                    return
                }
                if let status = await self.pollOAuthAttempt(
                    integrationId: integrationId,
                    attemptId: attemptId,
                    locale: locale
                ), status.status.isTerminal {
                    return
                }
                try? await Task.sleep(for: .seconds(max(1.0, intervalSeconds)))
            }
        }
    }

    public func stopBackgroundPolling() {
        oauthPollTask?.cancel()
        oauthPollTask = nil
        isPollingOAuth = false
    }

    /// Paste-Redirect Fallback (`POST /api/v1/integrations/{id}/connect/oauth/{attempt_id}/complete`).
    /// Crucial on iOS when a provider redirects to an unreachable localhost/loopback URI.
    @discardableResult
    public func completeOAuthWithPaste(
        integrationId: String,
        attemptId: String,
        redirectUrlOrCode: String,
        label: String? = nil,
        activate: Bool = true,
        locale: FabushiLocale = .en
    ) async -> FabushiOAuthAttemptStatusDto? {
        reconcileAccountScopeIfNeeded()
        let trimmed = redirectUrlOrCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        let looksLikeUrl = trimmed.contains("://")
        struct CompleteOAuthParams: Encodable, Sendable {
            let integration_id: String
            let attempt_id: String
            let redirect_url: String?
            let code: String?
            let label: String?
            let activate: Bool
        }

        do {
            let status: FabushiOAuthAttemptStatusDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.integrations.method("completeOAuth"),
                params: CompleteOAuthParams(
                    integration_id: integrationId,
                    attempt_id: attemptId,
                    redirect_url: looksLikeUrl ? trimmed : nil,
                    code: looksLikeUrl ? nil : trimmed,
                    label: label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? label : nil,
                    activate: activate
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            lastOAuthStatus = status
            if status.status == .complete {
                activeOAuthAttempt = nil
                stopBackgroundPolling()
                await refreshIntegrationsAndCredentials()
                router.toastController.showNonChatToast(
                    locale == .zhHans ? "OAuth 授权已完成并绑定账号" : "OAuth sign-in linked successfully",
                    isError: false
                )
            }
            return status
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    public func cancelOAuthAttempt(
        integrationId: String,
        attemptId: String,
        locale: FabushiLocale = .en
    ) async {
        reconcileAccountScopeIfNeeded()
        stopBackgroundPolling()
        let capturedGen = coordinator.accountScopeGeneration

        struct CancelParams: Encodable, Sendable {
            let integration_id: String
            let attempt_id: String
        }

        _ = try? await coordinator.dispatchFenced(
            method: FabushiRPCNamespace.integrations.method("oauthCancel"),
            params: CancelParams(integration_id: integrationId, attempt_id: attemptId)
        ) as FabushiJSONValue
        guard coordinator.accountScopeGeneration == capturedGen else { return }
        activeOAuthAttempt = nil
    }

    @discardableResult
    public func connectApiKey(
        integrationId: String,
        apiKey: String,
        label: String? = nil,
        methodId: String? = nil,
        activate: Bool = true,
        locale: FabushiLocale = .en
    ) async -> FabushiCredentialSummaryDto? {
        reconcileAccountScopeIfNeeded()
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return nil }
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct ConnectKeyParams: Encodable, Sendable {
            let integration_id: String
            let key: String
            let label: String?
            let method_id: String?
            let activate: Bool
        }

        do {
            let created: FabushiCredentialSummaryDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.integrations.method("connectKey"),
                params: ConnectKeyParams(
                    integration_id: integrationId,
                    key: trimmedKey,
                    label: label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? label : nil,
                    method_id: methodId,
                    activate: activate
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            await refreshIntegrationsAndCredentials()
            router.toastController.showNonChatToast(
                locale == .zhHans ? "已连接 API Key（\(created.label)）" : "Connected API Key (\(created.label))",
                isError: false
            )
            return created
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func connectExternal(
        integrationId: String,
        baseUrl: String?,
        label: String? = nil,
        methodId: String? = nil,
        fields: [String: FabushiJSONValue] = [:],
        activate: Bool = true,
        locale: FabushiLocale = .en
    ) async -> FabushiCredentialSummaryDto? {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct ConnectExternalParams: Encodable, Sendable {
            let integration_id: String
            let base_url: String?
            let label: String?
            let method_id: String?
            let fields: [String: FabushiJSONValue]
            let activate: Bool
        }

        do {
            let created: FabushiCredentialSummaryDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.integrations.method("connectExternal"),
                params: ConnectExternalParams(
                    integration_id: integrationId,
                    base_url: baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? baseUrl : nil,
                    label: label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? label : nil,
                    method_id: methodId,
                    fields: fields,
                    activate: activate
                )
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            await refreshIntegrationsAndCredentials()
            router.toastController.showNonChatToast(
                locale == .zhHans ? "已添加外部提供商连接" : "Connected external provider",
                isError: false
            )
            return created
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func registerWellKnown(origin: String, locale: FabushiLocale = .en) async -> Bool {
        reconcileAccountScopeIfNeeded()
        let trimmed = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct WellKnownParams: Encodable, Sendable { let origin: String }

        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.integrations.method("registerWellKnown"),
                params: WellKnownParams(origin: trimmed)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            await refreshIntegrations()
            router.toastController.showNonChatToast(
                locale == .zhHans ? "已注册组织发现域名" : "Organization discovery registered",
                isError: false
            )
            return true
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    public func activateCredential(
        credentialId: String,
        locale: FabushiLocale = .en
    ) async -> FabushiCredentialSummaryDto? {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct IdParam: Encodable, Sendable { let id: String }

        do {
            let activated: FabushiCredentialSummaryDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.credentials.method("activate"),
                params: IdParam(id: credentialId)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            await refreshIntegrationsAndCredentials()
            router.toastController.showNonChatToast(
                locale == .zhHans ? "已切换活跃账号：\(activated.label)" : "Switched active account: \(activated.label)",
                isError: false
            )
            return activated
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func renameCredential(
        credentialId: String,
        label: String,
        locale: FabushiLocale = .en
    ) async -> FabushiCredentialSummaryDto? {
        reconcileAccountScopeIfNeeded()
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct RenameParams: Encodable, Sendable {
            let id: String
            let label: String
        }

        do {
            let updated: FabushiCredentialSummaryDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.credentials.method("update"),
                params: RenameParams(id: credentialId, label: trimmed)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            await refreshIntegrationsAndCredentials()
            return updated
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    public func revokeCredential(credentialId: String, locale: FabushiLocale = .en) async -> Bool {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration
        isMutating = true
        lastErrorMessage = nil
        defer { isMutating = false }

        struct IdParam: Encodable, Sendable { let id: String }

        do {
            let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.credentials.method("revoke"),
                params: IdParam(id: credentialId)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            credentials.removeAll { $0.credentialId == credentialId }
            await refreshIntegrations()
            router.toastController.showNonChatToast(
                locale == .zhHans ? "已断开并吊销凭证" : "Credential revoked",
                isError: false
            )
            return true
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return false }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    public func testCredential(
        credentialId: String,
        locale: FabushiLocale = .en
    ) async -> FabushiCredentialTestResponseDto? {
        reconcileAccountScopeIfNeeded()
        let capturedGen = coordinator.accountScopeGeneration

        struct IdParam: Encodable, Sendable { let id: String }

        do {
            let res: FabushiCredentialTestResponseDto = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.credentials.method("test"),
                params: IdParam(id: credentialId)
            )
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            let msg = res.ok
                ? (locale == .zhHans ? "凭证有效且状态正常" : "Credential is healthy and active")
                : (locale == .zhHans ? "凭证已过期，请重新授权" : "Credential expired — re-authentication required")
            router.toastController.showNonChatToast(msg, isError: !res.ok)
            return res
        } catch {
            guard coordinator.accountScopeGeneration == capturedGen else { return nil }
            captureError(error)
            router.toastController.showNonChatToast(error.localizedDescription, isError: true)
            return nil
        }
    }
}
