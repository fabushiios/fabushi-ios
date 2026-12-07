import Foundation

// MARK: - Paid Subscriptions, Usage & Quotas DTOs (`gpui_telegram_proto/src/billing.rs`)

public enum FabushiBillingPlanId: String, Codable, CaseIterable, Sendable, Equatable, Hashable, Identifiable {
    case free = "free"
    case go = "go"
    case goPlus = "go_plus"
    case goTeam = "go_team"
    case credits = "credits"

    public var id: String { rawValue }

    public var isGoPlan: Bool {
        switch self {
        case .go, .goPlus, .goTeam: return true
        case .free, .credits: return false
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "free"
        switch raw {
        case "free": self = .free
        case "go": self = .go
        case "go_plus", "go-plus": self = .goPlus
        case "go_team", "go-team": self = .goTeam
        case "credits": self = .credits
        default: self = .free
        }
    }

    public func displayName(locale: FabushiLocale) -> String {
        switch self {
        case .free: return locale == .zhHans ? "免费版" : "Free"
        case .go: return "Fabushi Go"
        case .goPlus: return "Fabushi Go Plus"
        case .goTeam: return "Fabushi Go Teams"
        case .credits: return locale == .zhHans ? "预付额度" : "Prepaid Credits"
        }
    }

    /// Canonical App Store StoreKit 2 SKU matching server `billing_cn.rs::map_iap_product_id`.
    public var storeKitProductId: String? {
        switch self {
        case .go: return "fabushi.go"
        case .goPlus: return "fabushi.go_plus"
        case .goTeam: return "fabushi.go_team"
        case .free, .credits: return nil
        }
    }
}

public enum FabushiBillingPaymentRail: String, Codable, CaseIterable, Sendable, Equatable, Hashable {
    case stripe = "stripe"
    case alipay = "alipay"
    case wechat = "wechat"
    case credit = "credit"
    case appleIap = "apple_iap"
    case googlePlay = "google_play"
    case redeem = "redeem"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "stripe"
        switch raw {
        case "stripe": self = .stripe
        case "alipay": self = .alipay
        case "wechat": self = .wechat
        case "credit": self = .credit
        case "apple_iap", "apple-iap", "apple": self = .appleIap
        case "google_play", "google-play", "google": self = .googlePlay
        case "redeem": self = .redeem
        default: self = .stripe
        }
    }
}

// MARK: - Dual Concentric Usage Rings Tone & Window Math (`openbot/shell_state.rs`)

public enum FabushiUsageTone: String, Sendable, Equatable, CaseIterable {
    /// >= 30% remaining (Green).
    case neutral
    /// 10%..29% remaining (Amber).
    case warning
    /// < 10% remaining (Red).
    case critical

    public static func from(remainingPercent: Double?) -> FabushiUsageTone {
        guard let rem = remainingPercent else { return .neutral }
        if rem < 10.0 { return .critical }
        if rem < 30.0 { return .warning }
        return .neutral
    }

    public var severityRank: Int {
        switch self {
        case .neutral: return 0
        case .warning: return 1
        case .critical: return 2
        }
    }

    /// Color-blind safe SF Symbol paired with ring tone.
    public var systemSymbolName: String {
        switch self {
        case .neutral: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "xmark.octagon.fill"
        }
    }

    public func accessibilityLabel(locale: FabushiLocale) -> String {
        switch self {
        case .neutral: return locale == .zhHans ? "充裕" : "Healthy"
        case .warning: return locale == .zhHans ? "偏低" : "Low"
        case .critical: return locale == .zhHans ? "告急" : "Critical"
        }
    }
}

public struct FabushiGoAllowanceWindowDto: Codable, Sendable, Equatable {
    public let status: String
    /// Used percentage in `0...100`.
    public let percent: Double
    public let usedPpm: Int64
    public let limitPpm: Int64
    public let resetsAt: String
    public let resetsAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case status
        case percent
        case usedPpm = "used_ppm"
        case limitPpm = "limit_ppm"
        case resetsAt = "resetsAt"
        case resetsAtSnake = "resets_at"
        case resetsAtMs = "resets_at_ms"
    }

    public init(
        status: String = "ok",
        percent: Double = 0,
        usedPpm: Int64 = 0,
        limitPpm: Int64 = 1_000_000,
        resetsAt: String = "",
        resetsAtMs: Int64 = 0
    ) {
        self.status = status
        self.percent = percent
        self.usedPpm = usedPpm
        self.limitPpm = limitPpm
        self.resetsAt = resetsAt
        self.resetsAtMs = resetsAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "ok"
        percent = try c.decodeIfPresent(Double.self, forKey: .percent) ?? 0
        usedPpm = try c.decodeIfPresent(Int64.self, forKey: .usedPpm) ?? 0
        limitPpm = try c.decodeIfPresent(Int64.self, forKey: .limitPpm) ?? 1_000_000
        if let camel = try c.decodeIfPresent(String.self, forKey: .resetsAt) {
            resetsAt = camel
        } else {
            resetsAt = try c.decodeIfPresent(String.self, forKey: .resetsAtSnake) ?? ""
        }
        resetsAtMs = try c.decodeIfPresent(Int64.self, forKey: .resetsAtMs) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        try c.encode(percent, forKey: .percent)
        try c.encode(usedPpm, forKey: .usedPpm)
        try c.encode(limitPpm, forKey: .limitPpm)
        try c.encode(resetsAt, forKey: .resetsAt)
        try c.encode(resetsAtMs, forKey: .resetsAtMs)
    }

    public var clampedUsedPercent: Double {
        min(max(percent, 0.0), 100.0)
    }

    public var remainingPercent: Double {
        min(max((100.0 - clampedUsedPercent).rounded(), 0.0), 100.0)
    }

    public var remainingRatio: Double {
        min(max(remainingPercent / 100.0, 0.0), 1.0)
    }

    public var tone: FabushiUsageTone {
        FabushiUsageTone.from(remainingPercent: remainingPercent)
    }

    public var resetsAtUnixSeconds: Int64? {
        resetsAtMs > 0 ? (resetsAtMs / 1_000) : nil
    }

    /// Radial pace tick ratio (`0...1`) indicating remaining time fraction before reset.
    public func paceRemainingRatio(
        durationMinutes: Double,
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> Double? {
        guard durationMinutes > 0, let resetSec = resetsAtUnixSeconds else { return nil }
        let leftMins = Double(resetSec - nowEpochSeconds) / 60.0
        guard leftMins > 0, leftMins <= durationMinutes * 1.05 else { return nil }
        return min(max(leftMins / durationMinutes, 0.0), 1.0)
    }

    public func formattedResetCountdown(
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970),
        locale: FabushiLocale = .en
    ) -> String? {
        guard let resetSec = resetsAtUnixSeconds else { return nil }
        return FabushiBillingFormatters.formatResetCountdown(
            resetsAtUnixSeconds: resetSec,
            nowEpochSeconds: nowEpochSeconds,
            locale: locale
        )
    }
}

public struct FabushiGoAllowanceWindowsDto: Codable, Sendable, Equatable {
    public static let rollingDurationMinutes: Double = 300.0
    public static let weeklyDurationMinutes: Double = 10_080.0
    public static let monthlyDurationMinutes: Double = 43_200.0

    public let rolling: FabushiGoAllowanceWindowDto
    public let weekly: FabushiGoAllowanceWindowDto
    public let monthly: FabushiGoAllowanceWindowDto

    public init(
        rolling: FabushiGoAllowanceWindowDto = FabushiGoAllowanceWindowDto(),
        weekly: FabushiGoAllowanceWindowDto = FabushiGoAllowanceWindowDto(),
        monthly: FabushiGoAllowanceWindowDto = FabushiGoAllowanceWindowDto()
    ) {
        self.rolling = rolling
        self.weekly = weekly
        self.monthly = monthly
    }

    /// Most severe tone across the two concentric rings (outer weekly + inner 5-hour rolling).
    public var worstRingTone: FabushiUsageTone {
        rolling.tone.severityRank >= weekly.tone.severityRank ? rolling.tone : weekly.tone
    }

    public func accessibilitySummary(
        locale: FabushiLocale,
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> String {
        let weeklyRem = Int(weekly.remainingPercent)
        let rollingRem = Int(rolling.remainingPercent)
        let monthlyRem = Int(monthly.remainingPercent)
        let weeklyReset = weekly.formattedResetCountdown(nowEpochSeconds: nowEpochSeconds, locale: locale)
        let rollingReset = rolling.formattedResetCountdown(nowEpochSeconds: nowEpochSeconds, locale: locale)
        if locale == .zhHans {
            var parts = [
                "每周剩余 \(weeklyRem)%（\(weekly.tone.accessibilityLabel(locale: locale))）",
                "5小时滚动剩余 \(rollingRem)%（\(rolling.tone.accessibilityLabel(locale: locale))）",
                "每月剩余 \(monthlyRem)%",
            ]
            if let r = rollingReset {
                parts.append("5小时重置倒计时 \(r)")
            }
            if let w = weeklyReset {
                parts.append("每周重置倒计时 \(w)")
            }
            return parts.joined(separator: "，")
        } else {
            var parts = [
                "Weekly \(weeklyRem)% remaining (\(weekly.tone.accessibilityLabel(locale: locale)))",
                "5-hour rolling \(rollingRem)% remaining (\(rolling.tone.accessibilityLabel(locale: locale)))",
                "Monthly \(monthlyRem)% remaining",
            ]
            if let r = rollingReset {
                parts.append("5-hour resets in \(r)")
            }
            if let w = weeklyReset {
                parts.append("weekly resets in \(w)")
            }
            return parts.joined(separator: ", ")
        }
    }
}

// MARK: - Plan Catalog, Summary, Invoices, Auto-Recharge & Budgets

public struct FabushiPlanCatalogEntryDto: Codable, Identifiable, Sendable, Equatable {
    public let planId: FabushiBillingPlanId
    public let name: String
    public let monthlyUsdMicros: Int64
    public let monthlyCnyFen: Int64
    public let minSeats: UInt32
    public let perSeat: Bool
    public let extraUsageDefault: Bool
    public let features: [String]
    public let includedModels: [String]
    public let processingFeeBps: UInt32
    public let processingFeeFixedMicros: Int64

    public var id: String { planId.rawValue }

    enum CodingKeys: String, CodingKey {
        case planId = "plan_id"
        case name
        case monthlyUsdMicros = "monthly_usd_micros"
        case monthlyCnyFen = "monthly_cny_fen"
        case minSeats = "min_seats"
        case perSeat = "per_seat"
        case extraUsageDefault = "extra_usage_default"
        case features
        case includedModels = "included_models"
        case processingFeeBps = "processing_fee_bps"
        case processingFeeFixedMicros = "processing_fee_fixed_micros"
    }

    public init(
        planId: FabushiBillingPlanId,
        name: String,
        monthlyUsdMicros: Int64 = 0,
        monthlyCnyFen: Int64 = 0,
        minSeats: UInt32 = 1,
        perSeat: Bool = false,
        extraUsageDefault: Bool = false,
        features: [String] = [],
        includedModels: [String] = [],
        processingFeeBps: UInt32 = 0,
        processingFeeFixedMicros: Int64 = 0
    ) {
        self.planId = planId
        self.name = name
        self.monthlyUsdMicros = monthlyUsdMicros
        self.monthlyCnyFen = monthlyCnyFen
        self.minSeats = minSeats
        self.perSeat = perSeat
        self.extraUsageDefault = extraUsageDefault
        self.features = features
        self.includedModels = includedModels
        self.processingFeeBps = processingFeeBps
        self.processingFeeFixedMicros = processingFeeFixedMicros
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        planId = try c.decodeIfPresent(FabushiBillingPlanId.self, forKey: .planId) ?? .free
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? planId.rawValue
        monthlyUsdMicros = try c.decodeIfPresent(Int64.self, forKey: .monthlyUsdMicros) ?? 0
        monthlyCnyFen = try c.decodeIfPresent(Int64.self, forKey: .monthlyCnyFen) ?? 0
        minSeats = try c.decodeIfPresent(UInt32.self, forKey: .minSeats) ?? 1
        perSeat = try c.decodeIfPresent(Bool.self, forKey: .perSeat) ?? false
        extraUsageDefault = try c.decodeIfPresent(Bool.self, forKey: .extraUsageDefault) ?? false
        features = try c.decodeIfPresent([String].self, forKey: .features) ?? []
        includedModels = try c.decodeIfPresent([String].self, forKey: .includedModels) ?? []
        processingFeeBps = try c.decodeIfPresent(UInt32.self, forKey: .processingFeeBps) ?? 0
        processingFeeFixedMicros = try c.decodeIfPresent(Int64.self, forKey: .processingFeeFixedMicros) ?? 0
    }
}

public struct FabushiPlansCatalogResponseDto: Codable, Sendable, Equatable {
    public let plans: [FabushiPlanCatalogEntryDto]

    public init(plans: [FabushiPlanCatalogEntryDto] = []) {
        self.plans = plans
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plans = try c.decodeIfPresent([FabushiPlanCatalogEntryDto].self, forKey: .plans) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case plans
    }
}

public struct FabushiAutoRechargeRuleDto: Codable, Sendable, Equatable {
    public let enabled: Bool
    public let triggerUsdMicros: Int64
    public let topupUsdMicros: Int64
    public let disabledReason: String?

    enum CodingKeys: String, CodingKey {
        case enabled
        case triggerUsdMicros = "trigger_usd_micros"
        case topupUsdMicros = "topup_usd_micros"
        case disabledReason = "disabled_reason"
    }

    public init(
        enabled: Bool = false,
        triggerUsdMicros: Int64 = 5_000_000,
        topupUsdMicros: Int64 = 20_000_000,
        disabledReason: String? = nil
    ) {
        self.enabled = enabled
        self.triggerUsdMicros = triggerUsdMicros
        self.topupUsdMicros = topupUsdMicros
        self.disabledReason = disabledReason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        triggerUsdMicros = try c.decodeIfPresent(Int64.self, forKey: .triggerUsdMicros) ?? 0
        topupUsdMicros = try c.decodeIfPresent(Int64.self, forKey: .topupUsdMicros) ?? 0
        disabledReason = try c.decodeIfPresent(String.self, forKey: .disabledReason)
    }
}

public struct FabushiBillingSubscriptionInfoDto: Codable, Sendable, Equatable {
    public let subId: String
    public let workspaceId: String
    public let subscriberUserId: UInt64
    public let planId: FabushiBillingPlanId
    public let status: String
    public let seatCount: UInt32
    public let paymentRail: FabushiBillingPaymentRail
    public let externalSubId: String?
    public let currentPeriodStartMs: Int64
    public let currentPeriodEndMs: Int64
    public let cancelAtPeriodEnd: Bool
    public let retryAttempt: UInt32
    public let nextRetryAtMs: Int64?

    enum CodingKeys: String, CodingKey {
        case subId = "sub_id"
        case workspaceId = "workspace_id"
        case subscriberUserId = "subscriber_user_id"
        case planId = "plan_id"
        case status
        case seatCount = "seat_count"
        case paymentRail = "payment_rail"
        case externalSubId = "external_sub_id"
        case currentPeriodStartMs = "current_period_start_ms"
        case currentPeriodEndMs = "current_period_end_ms"
        case cancelAtPeriodEnd = "cancel_at_period_end"
        case retryAttempt = "retry_attempt"
        case nextRetryAtMs = "next_retry_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subId = try c.decodeIfPresent(String.self, forKey: .subId) ?? ""
        workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? ""
        subscriberUserId = try c.decodeIfPresent(UInt64.self, forKey: .subscriberUserId) ?? 0
        planId = try c.decodeIfPresent(FabushiBillingPlanId.self, forKey: .planId) ?? .free
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "inactive"
        seatCount = try c.decodeIfPresent(UInt32.self, forKey: .seatCount) ?? 1
        paymentRail = try c.decodeIfPresent(FabushiBillingPaymentRail.self, forKey: .paymentRail) ?? .stripe
        externalSubId = try c.decodeIfPresent(String.self, forKey: .externalSubId)
        currentPeriodStartMs = try c.decodeIfPresent(Int64.self, forKey: .currentPeriodStartMs) ?? 0
        currentPeriodEndMs = try c.decodeIfPresent(Int64.self, forKey: .currentPeriodEndMs) ?? 0
        cancelAtPeriodEnd = try c.decodeIfPresent(Bool.self, forKey: .cancelAtPeriodEnd) ?? false
        retryAttempt = try c.decodeIfPresent(UInt32.self, forKey: .retryAttempt) ?? 0
        nextRetryAtMs = try c.decodeIfPresent(Int64.self, forKey: .nextRetryAtMs)
    }
}

public struct FabushiBillingInvoiceDto: Codable, Identifiable, Sendable, Equatable {
    public let invoiceId: String
    public let workspaceId: String
    public let orderId: String?
    public let entryKind: String
    public let rail: FabushiBillingPaymentRail
    public let currency: String
    public let subtotalMicros: Int64
    public let feeMicros: Int64
    public let totalMicros: Int64
    public let status: String
    public let pdfUrl: String?
    public let receiptUrl: String?
    public let paidAtMs: Int64?
    public let createdAtMs: Int64

    public var id: String { invoiceId }

    enum CodingKeys: String, CodingKey {
        case invoiceId = "invoice_id"
        case workspaceId = "workspace_id"
        case orderId = "order_id"
        case entryKind = "entry_kind"
        case rail
        case currency
        case subtotalMicros = "subtotal_micros"
        case feeMicros = "fee_micros"
        case totalMicros = "total_micros"
        case status
        case pdfUrl = "pdf_url"
        case receiptUrl = "receipt_url"
        case paidAtMs = "paid_at_ms"
        case createdAtMs = "created_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        invoiceId = try c.decodeIfPresent(String.self, forKey: .invoiceId) ?? UUID().uuidString
        workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? ""
        orderId = try c.decodeIfPresent(String.self, forKey: .orderId)
        entryKind = try c.decodeIfPresent(String.self, forKey: .entryKind) ?? ""
        rail = try c.decodeIfPresent(FabushiBillingPaymentRail.self, forKey: .rail) ?? .stripe
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "USD"
        subtotalMicros = try c.decodeIfPresent(Int64.self, forKey: .subtotalMicros) ?? 0
        feeMicros = try c.decodeIfPresent(Int64.self, forKey: .feeMicros) ?? 0
        totalMicros = try c.decodeIfPresent(Int64.self, forKey: .totalMicros) ?? 0
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "open"
        pdfUrl = try c.decodeIfPresent(String.self, forKey: .pdfUrl)
        receiptUrl = try c.decodeIfPresent(String.self, forKey: .receiptUrl)
        paidAtMs = try c.decodeIfPresent(Int64.self, forKey: .paidAtMs)
        createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
    }
}

public struct FabushiBillingSummaryDto: Codable, Sendable, Equatable {
    public let workspaceId: String
    public let workspaceName: String?
    public let planTier: FabushiBillingPlanId
    public let currency: String
    public let creditBalanceMicros: Int64
    public let creditLimitMicros: Int64
    public let invoicedBilling: Bool
    public let extraUsageEnabled: Bool
    public let paySubWithCredit: Bool
    public let autoRecharge: FabushiAutoRechargeRuleDto?
    public let subscription: FabushiBillingSubscriptionInfoDto?
    public let goUsage: FabushiGoAllowanceWindowsDto?
    public let invoices: [FabushiBillingInvoiceDto]
    public let catalog: [FabushiPlanCatalogEntryDto]
    public let isCachedOffline: Bool
    public let cachedAtMs: Int64?

    enum CodingKeys: String, CodingKey {
        case workspaceId = "workspace_id"
        case workspaceName = "workspace_name"
        case planTier = "plan_tier"
        case currency
        case creditBalanceMicros = "credit_balance_micros"
        case creditLimitMicros = "credit_limit_micros"
        case invoicedBilling = "invoiced_billing"
        case extraUsageEnabled = "extra_usage_enabled"
        case paySubWithCredit = "pay_sub_with_credit"
        case autoRecharge = "auto_recharge"
        case subscription
        case goUsage = "go_usage"
        case invoices
        case catalog
        case isCachedOffline = "_cached"
        case cachedAtMs = "_cached_at_ms"
    }

    public init(
        workspaceId: String = "",
        workspaceName: String? = nil,
        planTier: FabushiBillingPlanId = .free,
        currency: String = "USD",
        creditBalanceMicros: Int64 = 0,
        creditLimitMicros: Int64 = 0,
        invoicedBilling: Bool = false,
        extraUsageEnabled: Bool = false,
        paySubWithCredit: Bool = false,
        autoRecharge: FabushiAutoRechargeRuleDto? = nil,
        subscription: FabushiBillingSubscriptionInfoDto? = nil,
        goUsage: FabushiGoAllowanceWindowsDto? = nil,
        invoices: [FabushiBillingInvoiceDto] = [],
        catalog: [FabushiPlanCatalogEntryDto] = [],
        isCachedOffline: Bool = false,
        cachedAtMs: Int64? = nil
    ) {
        self.workspaceId = workspaceId
        self.workspaceName = workspaceName
        self.planTier = planTier
        self.currency = currency
        self.creditBalanceMicros = creditBalanceMicros
        self.creditLimitMicros = creditLimitMicros
        self.invoicedBilling = invoicedBilling
        self.extraUsageEnabled = extraUsageEnabled
        self.paySubWithCredit = paySubWithCredit
        self.autoRecharge = autoRecharge
        self.subscription = subscription
        self.goUsage = goUsage
        self.invoices = invoices
        self.catalog = catalog
        self.isCachedOffline = isCachedOffline
        self.cachedAtMs = cachedAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? ""
        workspaceName = try c.decodeIfPresent(String.self, forKey: .workspaceName)
        planTier = try c.decodeIfPresent(FabushiBillingPlanId.self, forKey: .planTier) ?? .free
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "USD"
        creditBalanceMicros = try c.decodeIfPresent(Int64.self, forKey: .creditBalanceMicros) ?? 0
        creditLimitMicros = try c.decodeIfPresent(Int64.self, forKey: .creditLimitMicros) ?? 0
        invoicedBilling = try c.decodeIfPresent(Bool.self, forKey: .invoicedBilling) ?? false
        extraUsageEnabled = try c.decodeIfPresent(Bool.self, forKey: .extraUsageEnabled) ?? false
        paySubWithCredit = try c.decodeIfPresent(Bool.self, forKey: .paySubWithCredit) ?? false
        autoRecharge = try c.decodeIfPresent(FabushiAutoRechargeRuleDto.self, forKey: .autoRecharge)
        subscription = try c.decodeIfPresent(FabushiBillingSubscriptionInfoDto.self, forKey: .subscription)
        goUsage = try c.decodeIfPresent(FabushiGoAllowanceWindowsDto.self, forKey: .goUsage)
        invoices = try c.decodeIfPresent([FabushiBillingInvoiceDto].self, forKey: .invoices) ?? []
        catalog = try c.decodeIfPresent([FabushiPlanCatalogEntryDto].self, forKey: .catalog) ?? []
        isCachedOffline = try c.decodeIfPresent(Bool.self, forKey: .isCachedOffline) ?? false
        cachedAtMs = try c.decodeIfPresent(Int64.self, forKey: .cachedAtMs)
    }
}

public struct FabushiUsageWorkspaceInfoDto: Codable, Sendable, Equatable {
    public let id: String
    public let name: String?
    public let usageUrl: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case usageUrl = "usageURL"
        case usageUrlSnake = "usage_url"
    }

    public init(id: String = "", name: String? = nil, usageUrl: String = "") {
        self.id = id
        self.name = name
        self.usageUrl = usageUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name)
        if let camel = try c.decodeIfPresent(String.self, forKey: .usageUrl) {
            usageUrl = camel
        } else {
            usageUrl = try c.decodeIfPresent(String.self, forKey: .usageUrlSnake) ?? ""
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(usageUrl, forKey: .usageUrl)
    }
}

public struct FabushiBudgetUsageSummaryDto: Codable, Identifiable, Sendable, Equatable {
    public let policyId: String
    public let name: String?
    public let audienceType: String
    public let monthlyLimitMicros: Int64
    public let spentMicros: Int64
    public let percent: Double
    public let resetsAt: String

    public var id: String { policyId }

    enum CodingKeys: String, CodingKey {
        case policyId = "policy_id"
        case name
        case audienceType = "audience_type"
        case monthlyLimitMicros = "monthly_limit_micros"
        case spentMicros = "spent_micros"
        case percent
        case resetsAt = "resets_at"
        case resetsAtCamel = "resetsAt"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        policyId = try c.decodeIfPresent(String.self, forKey: .policyId) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name)
        audienceType = try c.decodeIfPresent(String.self, forKey: .audienceType) ?? "workspace"
        monthlyLimitMicros = try c.decodeIfPresent(Int64.self, forKey: .monthlyLimitMicros) ?? 0
        spentMicros = try c.decodeIfPresent(Int64.self, forKey: .spentMicros) ?? 0
        percent = try c.decodeIfPresent(Double.self, forKey: .percent) ?? 0
        if let snake = try c.decodeIfPresent(String.self, forKey: .resetsAt) {
            resetsAt = snake
        } else {
            resetsAt = try c.decodeIfPresent(String.self, forKey: .resetsAtCamel) ?? ""
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(policyId, forKey: .policyId)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(audienceType, forKey: .audienceType)
        try c.encode(monthlyLimitMicros, forKey: .monthlyLimitMicros)
        try c.encode(spentMicros, forKey: .spentMicros)
        try c.encode(percent, forKey: .percent)
        try c.encode(resetsAt, forKey: .resetsAt)
    }
}

public struct FabushiUsageLimitsInfoDto: Codable, Sendable, Equatable {
    public let workspace: FabushiUsageWorkspaceInfoDto
    public let go: FabushiGoAllowanceWindowsDto?
    public let budgets: [FabushiBudgetUsageSummaryDto]
    public let creditBalanceMicros: Int64
    public let extraUsageEnabled: Bool
    public let isCachedOffline: Bool

    enum CodingKeys: String, CodingKey {
        case workspace
        case go
        case budgets
        case creditBalanceMicros = "credit_balance_micros"
        case extraUsageEnabled = "extra_usage_enabled"
        case isCachedOffline = "_cached"
    }

    public init(
        workspace: FabushiUsageWorkspaceInfoDto = FabushiUsageWorkspaceInfoDto(),
        go: FabushiGoAllowanceWindowsDto? = nil,
        budgets: [FabushiBudgetUsageSummaryDto] = [],
        creditBalanceMicros: Int64 = 0,
        extraUsageEnabled: Bool = false,
        isCachedOffline: Bool = false
    ) {
        self.workspace = workspace
        self.go = go
        self.budgets = budgets
        self.creditBalanceMicros = creditBalanceMicros
        self.extraUsageEnabled = extraUsageEnabled
        self.isCachedOffline = isCachedOffline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try c.decodeIfPresent(FabushiUsageWorkspaceInfoDto.self, forKey: .workspace)
            ?? FabushiUsageWorkspaceInfoDto()
        go = try c.decodeIfPresent(FabushiGoAllowanceWindowsDto.self, forKey: .go)
        budgets = try c.decodeIfPresent([FabushiBudgetUsageSummaryDto].self, forKey: .budgets) ?? []
        creditBalanceMicros = try c.decodeIfPresent(Int64.self, forKey: .creditBalanceMicros) ?? 0
        extraUsageEnabled = try c.decodeIfPresent(Bool.self, forKey: .extraUsageEnabled) ?? false
        isCachedOffline = try c.decodeIfPresent(Bool.self, forKey: .isCachedOffline) ?? false
    }
}

public struct FabushiCheckoutResponseDto: Codable, Sendable, Equatable {
    public let checkoutId: String
    public let orderId: String
    public let rail: FabushiBillingPaymentRail
    public let status: String
    public let currency: String
    public let subtotalMicros: Int64
    public let feeMicros: Int64
    public let totalMicros: Int64
    public let checkoutUrl: String?
    public let clientSecret: String?
    public let qrCodeUrl: String?
    public let orderString: String?
    public let expiresAtMs: Int64?

    enum CodingKeys: String, CodingKey {
        case checkoutId = "checkout_id"
        case orderId = "order_id"
        case rail
        case status
        case currency
        case subtotalMicros = "subtotal_micros"
        case feeMicros = "fee_micros"
        case totalMicros = "total_micros"
        case checkoutUrl = "checkout_url"
        case clientSecret = "client_secret"
        case qrCodeUrl = "qr_code_url"
        case orderString = "order_string"
        case expiresAtMs = "expires_at_ms"
    }
}

public struct FabushiBillingPortalResponseDto: Codable, Sendable, Equatable {
    public let url: String
    public let expiresAtMs: Int64?

    enum CodingKeys: String, CodingKey {
        case url
        case expiresAtMs = "expires_at_ms"
    }
}

public struct FabushiIapVerifyResponseDto: Codable, Sendable, Equatable {
    public let ok: Bool
    public let deduplicated: Bool
    public let provider: String
    public let transactionId: String
    public let productId: String
    public let invoice: FabushiBillingInvoiceDto?

    enum CodingKeys: String, CodingKey {
        case ok
        case deduplicated
        case provider
        case transactionId = "transaction_id"
        case productId = "product_id"
        case invoice
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        deduplicated = try c.decodeIfPresent(Bool.self, forKey: .deduplicated) ?? false
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? "apple_iap"
        transactionId = try c.decodeIfPresent(String.self, forKey: .transactionId) ?? ""
        productId = try c.decodeIfPresent(String.self, forKey: .productId) ?? ""
        invoice = try c.decodeIfPresent(FabushiBillingInvoiceDto.self, forKey: .invoice)
    }
}

public struct FabushiRedeemBillingCodeResponseDto: Codable, Sendable, Equatable {
    public let ok: Bool
    public let code: String
    public let grantedPlan: FabushiBillingPlanId?
    public let grantedDays: UInt32
    public let grantedCreditMicros: Int64
    public let expiresAtMs: Int64?
    public let newCreditBalanceMicros: Int64

    enum CodingKeys: String, CodingKey {
        case ok
        case code
        case grantedPlan = "granted_plan"
        case grantedDays = "granted_days"
        case grantedCreditMicros = "granted_credit_micros"
        case expiresAtMs = "expires_at_ms"
        case newCreditBalanceMicros = "new_credit_balance_micros"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        grantedPlan = try c.decodeIfPresent(FabushiBillingPlanId.self, forKey: .grantedPlan)
        grantedDays = try c.decodeIfPresent(UInt32.self, forKey: .grantedDays) ?? 0
        grantedCreditMicros = try c.decodeIfPresent(Int64.self, forKey: .grantedCreditMicros) ?? 0
        expiresAtMs = try c.decodeIfPresent(Int64.self, forKey: .expiresAtMs)
        newCreditBalanceMicros = try c.decodeIfPresent(Int64.self, forKey: .newCreditBalanceMicros) ?? 0
    }
}

// MARK: - Budgets, Scoped `fb_sk_*` API Keys, BYOK Providers & Inference Models

public struct FabushiBudgetPolicyDto: Codable, Identifiable, Sendable, Equatable {
    public let policyId: String
    public let workspaceId: String
    public let name: String?
    public let audienceType: String
    public let audienceTargets: [String]
    public let scope: String
    public let per: String
    public let coverage: String
    public let models: [String]
    public let vendors: [String]
    public let inputPriceFloorMicros: Int64?
    public let monthlyLimitMicros: Int64
    public let enabled: Bool
    public let createdAtMs: Int64
    public let updatedAtMs: Int64

    public var id: String { policyId }

    enum CodingKeys: String, CodingKey {
        case policyId = "policy_id"
        case workspaceId = "workspace_id"
        case name
        case audienceType = "audience_type"
        case audienceTargets = "audience_targets"
        case scope
        case per
        case coverage
        case models
        case vendors
        case inputPriceFloorMicros = "input_price_floor_micros"
        case monthlyLimitMicros = "monthly_limit_micros"
        case enabled
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        policyId = try c.decodeIfPresent(String.self, forKey: .policyId) ?? UUID().uuidString
        workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name)
        audienceType = try c.decodeIfPresent(String.self, forKey: .audienceType) ?? "workspace"
        audienceTargets = try c.decodeIfPresent([String].self, forKey: .audienceTargets) ?? []
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "combined"
        per = try c.decodeIfPresent(String.self, forKey: .per) ?? "set"
        coverage = try c.decodeIfPresent(String.self, forKey: .coverage) ?? "all"
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        vendors = try c.decodeIfPresent([String].self, forKey: .vendors) ?? []
        inputPriceFloorMicros = try c.decodeIfPresent(Int64.self, forKey: .inputPriceFloorMicros)
        monthlyLimitMicros = try c.decodeIfPresent(Int64.self, forKey: .monthlyLimitMicros) ?? 0
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
        updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0
    }
}

public struct FabushiBudgetsListResponseDto: Codable, Sendable, Equatable {
    public let workspaceId: String
    public let budgets: [FabushiBudgetPolicyDto]

    enum CodingKeys: String, CodingKey {
        case workspaceId = "workspace_id"
        case budgets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? ""
        budgets = try c.decodeIfPresent([FabushiBudgetPolicyDto].self, forKey: .budgets) ?? []
    }
}

public enum FabushiApiKeyPermissionLevel: String, Codable, CaseIterable, Sendable, Equatable {
    case all = "all"
    case restricted = "restricted"
    case readOnly = "read_only"
}

public struct FabushiScopedApiKeyDto: Codable, Identifiable, Sendable, Equatable {
    public let keyId: String
    public let workspaceId: String
    public let ownerUserId: UInt64
    public let accountKind: String
    public let name: String
    public let keyPrefix: String
    public let permissionLevel: FabushiApiKeyPermissionLevel
    public let scopes: [String]
    public let expiresAtMs: Int64?
    public let revokedAtMs: Int64?
    public let lastUsedAtMs: Int64?
    public let createdAtMs: Int64
    public let secretOnce: String?

    public var id: String { keyId }
    public var isRevoked: Bool { revokedAtMs != nil }

    enum CodingKeys: String, CodingKey {
        case keyId = "key_id"
        case workspaceId = "workspace_id"
        case ownerUserId = "owner_user_id"
        case accountKind = "account_kind"
        case name
        case keyPrefix = "key_prefix"
        case permissionLevel = "permission_level"
        case scopes
        case expiresAtMs = "expires_at_ms"
        case revokedAtMs = "revoked_at_ms"
        case lastUsedAtMs = "last_used_at_ms"
        case createdAtMs = "created_at_ms"
        case secretOnce = "secret_once"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyId = try c.decodeIfPresent(String.self, forKey: .keyId) ?? UUID().uuidString
        workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? ""
        ownerUserId = try c.decodeIfPresent(UInt64.self, forKey: .ownerUserId) ?? 0
        accountKind = try c.decodeIfPresent(String.self, forKey: .accountKind) ?? "personal"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        keyPrefix = try c.decodeIfPresent(String.self, forKey: .keyPrefix) ?? "fb_sk_"
        permissionLevel = try c.decodeIfPresent(FabushiApiKeyPermissionLevel.self, forKey: .permissionLevel) ?? .all
        scopes = try c.decodeIfPresent([String].self, forKey: .scopes) ?? []
        expiresAtMs = try c.decodeIfPresent(Int64.self, forKey: .expiresAtMs)
        revokedAtMs = try c.decodeIfPresent(Int64.self, forKey: .revokedAtMs)
        lastUsedAtMs = try c.decodeIfPresent(Int64.self, forKey: .lastUsedAtMs)
        createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
        secretOnce = try c.decodeIfPresent(String.self, forKey: .secretOnce)
    }
}

public struct FabushiApiKeysListResponseDto: Codable, Sendable, Equatable {
    public let workspaceId: String
    public let apiKeys: [FabushiScopedApiKeyDto]

    enum CodingKeys: String, CodingKey {
        case workspaceId = "workspace_id"
        case apiKeys = "api_keys"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? ""
        apiKeys = try c.decodeIfPresent([FabushiScopedApiKeyDto].self, forKey: .apiKeys) ?? []
    }
}

public struct FabushiWorkspaceByokProviderDto: Codable, Identifiable, Sendable, Equatable {
    public let slug: String
    public let workspaceId: String
    public let providerKind: String
    public let displayName: String
    public let baseUrl: String?
    public let sendIdentity: Bool
    public let enabled: Bool
    public let models: [String]
    public let createdAtMs: Int64
    public let updatedAtMs: Int64

    public var id: String { slug }

    enum CodingKeys: String, CodingKey {
        case slug
        case workspaceId = "workspace_id"
        case providerKind = "provider_kind"
        case displayName = "display_name"
        case baseUrl = "base_url"
        case sendIdentity = "send_identity"
        case enabled
        case models
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? UUID().uuidString
        workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? ""
        providerKind = try c.decodeIfPresent(String.self, forKey: .providerKind) ?? "openai_compatible"
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? slug
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl)
        sendIdentity = try c.decodeIfPresent(Bool.self, forKey: .sendIdentity) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
        updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0
    }
}

public struct FabushiByokProvidersListResponseDto: Codable, Sendable, Equatable {
    public let workspaceId: String
    public let providers: [FabushiWorkspaceByokProviderDto]

    enum CodingKeys: String, CodingKey {
        case workspaceId = "workspace_id"
        case providers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? ""
        providers = try c.decodeIfPresent([FabushiWorkspaceByokProviderDto].self, forKey: .providers) ?? []
    }
}

public struct FabushiInferenceModelDto: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let ownedBy: String?

    enum CodingKeys: String, CodingKey {
        case id
        case ownedBy = "owned_by"
    }
}

public struct FabushiInferenceModelsResponseDto: Codable, Sendable, Equatable {
    public let data: [FabushiInferenceModelDto]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        data = try c.decodeIfPresent([FabushiInferenceModelDto].self, forKey: .data) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case data
    }
}

// MARK: - Link-Subscription Integrations & Multi-Account Credentials DTOs

public enum FabushiConnectMethodKind: String, Codable, Sendable, Equatable {
    case oauth = "oauth"
    case key = "key"
    case external = "external"
    case command = "command"
    case env = "env"
}

public enum FabushiOAuthMode: String, Codable, Sendable, Equatable {
    case auto = "auto"
    case code = "code"
}

public enum FabushiFormFieldType: String, Codable, Sendable, Equatable {
    case text = "text"
    case secret = "secret"
    case select = "select"
    case boolean = "boolean"
}

public struct FabushiFormOptionDto: Codable, Identifiable, Sendable, Equatable {
    public let value: String
    public let label: String
    public var id: String { value }
}

public struct FabushiFormFieldDto: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let description: String?
    public let fieldType: FabushiFormFieldType
    public let required: Bool
    public let hidden: Bool
    public let placeholder: String?
    public let options: [FabushiFormOptionDto]

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case description
        case fieldType = "field_type"
        case required
        case hidden
        case placeholder
        case options
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? id
        description = try c.decodeIfPresent(String.self, forKey: .description)
        fieldType = try c.decodeIfPresent(FabushiFormFieldType.self, forKey: .fieldType) ?? .text
        required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? false
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        placeholder = try c.decodeIfPresent(String.self, forKey: .placeholder)
        options = try c.decodeIfPresent([FabushiFormOptionDto].self, forKey: .options) ?? []
    }
}

public struct FabushiConnectMethodDto: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let kind: FabushiConnectMethodKind
    public let label: String
    public let description: String?
    public let mode: FabushiOAuthMode?
    public let paste: Bool
    public let fields: [FabushiFormFieldDto]

    public var isDeviceFlow: Bool {
        kind == .oauth && (id.lowercased() == "device" || id.lowercased() == "chatgpt-headless")
    }

    public init(
        id: String,
        kind: FabushiConnectMethodKind,
        label: String,
        description: String? = nil,
        mode: FabushiOAuthMode? = nil,
        paste: Bool = false,
        fields: [FabushiFormFieldDto] = []
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.description = description
        self.mode = mode
        self.paste = paste
        self.fields = fields
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "default"
        kind = try c.decodeIfPresent(FabushiConnectMethodKind.self, forKey: .kind) ?? .key
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? id
        description = try c.decodeIfPresent(String.self, forKey: .description)
        mode = try c.decodeIfPresent(FabushiOAuthMode.self, forKey: .mode)
        paste = try c.decodeIfPresent(Bool.self, forKey: .paste) ?? false
        fields = try c.decodeIfPresent([FabushiFormFieldDto].self, forKey: .fields) ?? []
    }
}

public struct FabushiIntegrationConnectionDto: Codable, Identifiable, Sendable, Equatable {
    public let kind: String
    public let credentialId: String?
    public let label: String
    public let methodId: String?
    public let active: Bool
    public let needsAuth: Bool
    public let envVar: String?
    public let createdAtMs: Int64?
    public let updatedAtMs: Int64?

    public var id: String { credentialId ?? "\(kind):\(label)" }

    enum CodingKeys: String, CodingKey {
        case kind
        case credentialId = "credential_id"
        case label
        case methodId = "method_id"
        case active
        case needsAuth = "needs_auth"
        case envVar = "env_var"
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "credential"
        credentialId = try c.decodeIfPresent(String.self, forKey: .credentialId)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        methodId = try c.decodeIfPresent(String.self, forKey: .methodId)
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        needsAuth = try c.decodeIfPresent(Bool.self, forKey: .needsAuth) ?? false
        envVar = try c.decodeIfPresent(String.self, forKey: .envVar)
        createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs)
        updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs)
    }
}

public struct FabushiIntegrationViewDto: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let description: String?
    public let popular: Bool
    public let methods: [FabushiConnectMethodDto]
    public let connections: [FabushiIntegrationConnectionDto]
    public let connectedCount: Int
    public let activeCredentialId: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case popular
        case methods
        case connections
        case connectedCount = "connected_count"
        case activeCredentialId = "active_credential_id"
    }

    public init(
        id: String,
        name: String,
        description: String? = nil,
        popular: Bool = false,
        methods: [FabushiConnectMethodDto] = [],
        connections: [FabushiIntegrationConnectionDto] = [],
        connectedCount: Int = 0,
        activeCredentialId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.popular = popular
        self.methods = methods
        self.connections = connections
        self.connectedCount = connectedCount
        self.activeCredentialId = activeCredentialId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        description = try c.decodeIfPresent(String.self, forKey: .description)
        popular = try c.decodeIfPresent(Bool.self, forKey: .popular) ?? false
        methods = try c.decodeIfPresent([FabushiConnectMethodDto].self, forKey: .methods) ?? []
        connections = try c.decodeIfPresent([FabushiIntegrationConnectionDto].self, forKey: .connections) ?? []
        connectedCount = try c.decodeIfPresent(Int.self, forKey: .connectedCount) ?? connections.count
        activeCredentialId = try c.decodeIfPresent(String.self, forKey: .activeCredentialId)
    }
}

public struct FabushiIntegrationsListResponseDto: Codable, Sendable, Equatable {
    public let integrations: [FabushiIntegrationViewDto]
    public let total: Int

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        integrations = try c.decodeIfPresent([FabushiIntegrationViewDto].self, forKey: .integrations) ?? []
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? integrations.count
    }

    enum CodingKeys: String, CodingKey {
        case integrations
        case total
    }
}

public struct FabushiAttemptTimeDto: Codable, Sendable, Equatable {
    public let created: Int64
    public let expires: Int64

    public init(created: Int64 = 0, expires: Int64 = 0) {
        self.created = created
        self.expires = expires
    }
}

public enum FabushiAttemptState: String, Codable, Sendable, Equatable {
    case pending = "pending"
    case complete = "complete"
    case failed = "failed"
    case expired = "expired"

    public var isTerminal: Bool {
        self != .pending
    }
}

public struct FabushiStartOAuthResponseDto: Codable, Sendable, Equatable {
    public let attemptId: String
    public let integrationId: String
    public let methodId: String
    public let mode: FabushiOAuthMode
    public let authorizeUrl: String
    public let verificationUri: String?
    public let userCode: String?
    public let instructions: String
    public let pasteSupported: Bool
    public let state: String
    public let redirectUri: String?
    public let dpopThumbprint: String?
    public let time: FabushiAttemptTimeDto

    public var isDeviceFlow: Bool {
        userCode != nil || methodId.lowercased() == "device" || methodId.lowercased() == "chatgpt-headless"
    }

    enum CodingKeys: String, CodingKey {
        case attemptId = "attempt_id"
        case attemptIdCamel = "attemptID"
        case integrationId = "integration_id"
        case methodId = "method_id"
        case mode
        case authorizeUrl = "authorize_url"
        case url
        case verificationUri = "verification_uri"
        case userCode = "user_code"
        case instructions
        case pasteSupported = "paste_supported"
        case paste
        case state
        case redirectUri = "redirect_uri"
        case dpopThumbprint = "dpop_thumbprint"
        case time
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try c.decodeIfPresent(String.self, forKey: .attemptId) {
            attemptId = id
        } else {
            attemptId = try c.decodeIfPresent(String.self, forKey: .attemptIdCamel) ?? ""
        }
        integrationId = try c.decodeIfPresent(String.self, forKey: .integrationId) ?? ""
        methodId = try c.decodeIfPresent(String.self, forKey: .methodId) ?? "oauth"
        mode = try c.decodeIfPresent(FabushiOAuthMode.self, forKey: .mode) ?? .auto
        if let authUrl = try c.decodeIfPresent(String.self, forKey: .authorizeUrl) {
            authorizeUrl = authUrl
        } else {
            authorizeUrl = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        }
        verificationUri = try c.decodeIfPresent(String.self, forKey: .verificationUri)
        userCode = try c.decodeIfPresent(String.self, forKey: .userCode)
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        if let ps = try c.decodeIfPresent(Bool.self, forKey: .pasteSupported) {
            pasteSupported = ps
        } else {
            pasteSupported = try c.decodeIfPresent(Bool.self, forKey: .paste) ?? true
        }
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? ""
        redirectUri = try c.decodeIfPresent(String.self, forKey: .redirectUri)
        dpopThumbprint = try c.decodeIfPresent(String.self, forKey: .dpopThumbprint)
        time = try c.decodeIfPresent(FabushiAttemptTimeDto.self, forKey: .time) ?? FabushiAttemptTimeDto()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(attemptId, forKey: .attemptId)
        try c.encode(integrationId, forKey: .integrationId)
        try c.encode(methodId, forKey: .methodId)
        try c.encode(mode, forKey: .mode)
        try c.encode(authorizeUrl, forKey: .authorizeUrl)
        try c.encodeIfPresent(verificationUri, forKey: .verificationUri)
        try c.encodeIfPresent(userCode, forKey: .userCode)
        try c.encode(instructions, forKey: .instructions)
        try c.encode(pasteSupported, forKey: .pasteSupported)
        try c.encode(state, forKey: .state)
        try c.encodeIfPresent(redirectUri, forKey: .redirectUri)
        try c.encodeIfPresent(dpopThumbprint, forKey: .dpopThumbprint)
        try c.encode(time, forKey: .time)
    }
}

public struct FabushiCredentialSummaryDto: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let credentialId: String
    public let integrationId: String
    public let label: String
    public let valueKind: String
    public let methodId: String
    public let active: Bool
    public let email: String?
    public let accountId: String?
    public let expiresAtMs: Int64?
    public let hasRefreshToken: Bool
    public let hasDpopKey: Bool
    public let createdAtMs: Int64
    public let updatedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case credentialId = "credential_id"
        case integrationId = "integration_id"
        case label
        case valueKind = "value_kind"
        case methodId = "method_id"
        case active
        case email
        case accountId = "account_id"
        case expiresAtMs = "expires_at_ms"
        case hasRefreshToken = "has_refresh_token"
        case hasDpopKey = "has_dpop_key"
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawCredId = try c.decodeIfPresent(String.self, forKey: .credentialId)
        let rawId = try c.decodeIfPresent(String.self, forKey: .id)
        let resolved = rawCredId ?? rawId ?? UUID().uuidString
        id = resolved
        credentialId = resolved
        integrationId = try c.decodeIfPresent(String.self, forKey: .integrationId) ?? ""
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? resolved
        valueKind = try c.decodeIfPresent(String.self, forKey: .valueKind) ?? "key"
        methodId = try c.decodeIfPresent(String.self, forKey: .methodId) ?? valueKind
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        email = try c.decodeIfPresent(String.self, forKey: .email)
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId)
        expiresAtMs = try c.decodeIfPresent(Int64.self, forKey: .expiresAtMs)
        hasRefreshToken = try c.decodeIfPresent(Bool.self, forKey: .hasRefreshToken) ?? false
        hasDpopKey = try c.decodeIfPresent(Bool.self, forKey: .hasDpopKey) ?? false
        createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
        updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0
    }
}

public struct FabushiCredentialsListResponseDto: Codable, Sendable, Equatable {
    public let credentials: [FabushiCredentialSummaryDto]
    public let total: Int

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        credentials = try c.decodeIfPresent([FabushiCredentialSummaryDto].self, forKey: .credentials) ?? []
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? credentials.count
    }

    enum CodingKeys: String, CodingKey {
        case credentials
        case total
    }
}

public struct FabushiOAuthAttemptStatusDto: Codable, Sendable, Equatable {
    public let attemptId: String
    public let integrationId: String
    public let methodId: String
    public let status: FabushiAttemptState
    public let message: String?
    public let credentialId: String?
    public let userCode: String?
    public let verificationUri: String?
    public let dpopThumbprint: String?
    public let credential: FabushiCredentialSummaryDto?

    enum CodingKeys: String, CodingKey {
        case attemptId = "attempt_id"
        case attemptIdCamel = "attemptID"
        case integrationId = "integration_id"
        case methodId = "method_id"
        case status
        case message
        case credentialId = "credential_id"
        case userCode = "user_code"
        case verificationUri = "verification_uri"
        case dpopThumbprint = "dpop_thumbprint"
        case credential
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try c.decodeIfPresent(String.self, forKey: .attemptId) {
            attemptId = id
        } else {
            attemptId = try c.decodeIfPresent(String.self, forKey: .attemptIdCamel) ?? ""
        }
        integrationId = try c.decodeIfPresent(String.self, forKey: .integrationId) ?? ""
        methodId = try c.decodeIfPresent(String.self, forKey: .methodId) ?? "oauth"
        status = try c.decodeIfPresent(FabushiAttemptState.self, forKey: .status) ?? .pending
        message = try c.decodeIfPresent(String.self, forKey: .message)
        credentialId = try c.decodeIfPresent(String.self, forKey: .credentialId)
        userCode = try c.decodeIfPresent(String.self, forKey: .userCode)
        verificationUri = try c.decodeIfPresent(String.self, forKey: .verificationUri)
        dpopThumbprint = try c.decodeIfPresent(String.self, forKey: .dpopThumbprint)
        credential = try c.decodeIfPresent(FabushiCredentialSummaryDto.self, forKey: .credential)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(attemptId, forKey: .attemptId)
        try c.encode(integrationId, forKey: .integrationId)
        try c.encode(methodId, forKey: .methodId)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(message, forKey: .message)
        try c.encodeIfPresent(credentialId, forKey: .credentialId)
        try c.encodeIfPresent(userCode, forKey: .userCode)
        try c.encodeIfPresent(verificationUri, forKey: .verificationUri)
        try c.encodeIfPresent(dpopThumbprint, forKey: .dpopThumbprint)
        try c.encodeIfPresent(credential, forKey: .credential)
    }
}

public struct FabushiCredentialTestResponseDto: Codable, Sendable, Equatable {
    public let ok: Bool
    public let credentialId: String
    public let active: Bool
    public let expired: Bool
    public let needsReauth: Bool
    public let verifiedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case ok
        case credentialId = "credential_id"
        case active
        case expired
        case needsReauth = "needs_reauth"
        case verifiedAtMs = "verified_at_ms"
    }
}

// MARK: - Composer Limit Error Model (`SessionGoLimitTray` / `SessionFreeLimitPanel`)

public enum FabushiSessionLimitKind: Sendable, Equatable {
    case goLimit
    case freeLimit
}

public struct FabushiSessionLimitNotice: Sendable, Equatable {
    public let kind: FabushiSessionLimitKind
    public let limitName: String?
    public let retryAfterSeconds: Int?
    public let message: String

    public init(
        kind: FabushiSessionLimitKind,
        limitName: String? = nil,
        retryAfterSeconds: Int? = nil,
        message: String
    ) {
        self.kind = kind
        self.limitName = limitName
        self.retryAfterSeconds = retryAfterSeconds
        self.message = message
    }

    /// Parses structured HTTP 402/429 server errors (`provider.go-limit` / `provider.free-limit`).
    public static func parse(from errorMessage: String) -> FabushiSessionLimitNotice? {
        let lower = errorMessage.lowercased()
        let kind: FabushiSessionLimitKind
        if lower.contains("provider.go-limit") || lower.contains("go_limit") {
            kind = .goLimit
        } else if lower.contains("provider.free-limit") || lower.contains("free_limit") {
            kind = .freeLimit
        } else {
            return nil
        }

        var limitName: String?
        var retryAfter: Int?
        if let jsonStart = errorMessage.firstIndex(of: "{"),
           let data = errorMessage[jsonStart...].data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            limitName = obj["limitName"] as? String ?? obj["limit_name"] as? String
            if let ra = obj["retry_after"] as? Int {
                retryAfter = ra
            } else if let raStr = obj["retry_after"] as? String, let parsed = Int(raStr) {
                retryAfter = parsed
            } else if let raSec = obj["retry_after_seconds"] as? Int {
                retryAfter = raSec
            }
        }
        return FabushiSessionLimitNotice(
            kind: kind,
            limitName: limitName,
            retryAfterSeconds: retryAfter,
            message: errorMessage
        )
    }
}

// MARK: - Formatting Helpers

public enum FabushiBillingFormatters: Sendable {
    public static let microsPerUsd: Double = 1_000_000.0

    public static func formatUsdMicros(_ micros: Int64) -> String {
        let dollars = Double(micros) / microsPerUsd
        return String(format: "$%.2f", dollars)
    }

    public static func formatCnyFen(_ fen: Int64) -> String {
        let yuan = Double(fen) / 100.0
        return String(format: "¥%.2f", yuan)
    }

    public static func formatResetCountdown(
        resetsAtUnixSeconds: Int64,
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970),
        locale: FabushiLocale = .en
    ) -> String? {
        let diff = resetsAtUnixSeconds - nowEpochSeconds
        guard diff > 0 else { return nil }
        let totalMins = max(1, Int64(ceil(Double(diff) / 60.0)))
        let days = totalMins / (24 * 60)
        let remHours = (totalMins % (24 * 60)) / 60
        let remMins = totalMins % 60
        if days >= 1 {
            return locale == .zhHans ? "\(days) 天 \(remHours) 小时" : "\(days)d \(remHours)h"
        } else if remHours >= 1 {
            return locale == .zhHans ? "\(remHours) 小时 \(remMins) 分" : "\(remHours)h \(remMins)m"
        } else {
            return locale == .zhHans ? "\(remMins) 分钟" : "\(remMins)m"
        }
    }
}
