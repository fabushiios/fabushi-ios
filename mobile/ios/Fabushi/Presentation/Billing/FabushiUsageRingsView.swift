import SwiftUI

// MARK: - Dual Concentric Usage Rings Variant

public enum FabushiUsageRingsVariant: Sendable, Equatable {
    /// 34pt dual concentric ring icon for iPad sidebar rail & compact buttons.
    case compact
    /// Toolbar pill with compact dual rings + remaining percentage + color-blind safe symbol.
    case pill
    /// Full Billing Center & Settings detail card with 92pt rings, pace ticks, and 3-window legend.
    case detail
}

// MARK: - Tone Color Resolver (Matches Desktop `page_rail.rs`)

public enum FabushiUsageRingColors: Sendable {
    public static func ringColor(for tone: FabushiUsageTone, isDark: Bool) -> Color {
        switch tone {
        case .neutral:
            return Color(fabushiHex: isDark ? 0x31CF76 : 0x1FA85A)
        case .warning:
            return Color(fabushiHex: isDark ? 0xFF9412 : 0xF08A00)
        case .critical:
            return Color(fabushiHex: isDark ? 0xFD2F3B : 0xE8222D)
        }
    }

    public static func trackColor(isDark: Bool) -> Color {
        Color(fabushiHex: isDark ? 0xFFFFFF : 0x1C1C1C, alpha: isDark ? 0.14 : 0.12)
    }

    public static func paceTickColor(isDark: Bool) -> Color {
        Color(fabushiHex: isDark ? 0xFFFFFF : 0x111111)
    }
}

// MARK: - Core Dual Concentric Rings Drawing View

/// Apple-native dual concentric `UsageRings`:
/// - Outer ring: Weekly allowance remaining % + radial pace tick mark.
/// - Inner ring: 5-hour rolling allowance remaining % + radial pace tick mark.
/// - Unavailable state: single outer dashed ring (`4 6`).
@MainActor
public struct FabushiUsageRingsView: View {
    public let windows: FabushiGoAllowanceWindowsDto?
    public let variant: FabushiUsageRingsVariant
    public let unavailable: Bool
    public let nowEpochSeconds: Int64?

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var locale: FabushiLocale { theme.locale }
    private var isDark: Bool {
        injectedTheme?.preset.isDark ?? (systemColorScheme == .dark)
    }

    private var effectiveNowSeconds: Int64 {
        nowEpochSeconds ?? Int64(Date().timeIntervalSince1970)
    }

    public init(
        windows: FabushiGoAllowanceWindowsDto?,
        variant: FabushiUsageRingsVariant = .detail,
        unavailable: Bool = false,
        nowEpochSeconds: Int64? = nil
    ) {
        self.windows = windows
        self.variant = variant
        self.unavailable = unavailable
        self.nowEpochSeconds = nowEpochSeconds
    }

    public var body: some View {
        switch variant {
        case .compact:
            ringsGraphic(diameter: 34, strokeWidth: 2.5, ringSpacing: 5.0, tickLength: 4.0)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(compactAccessibilityLabel)
                .accessibilityValue(accessibilityValueText)
                .accessibilityIdentifier("fabushi.v271.billing.usageRings.compact")

        case .pill:
            HStack(spacing: 8) {
                ringsGraphic(diameter: 28, strokeWidth: 2.25, ringSpacing: 4.5, tickLength: 3.5)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        if let w = windows {
                            Image(systemName: w.worstRingTone.systemSymbolName)
                                .fabushiFont(.caption2)
                                .foregroundStyle(FabushiUsageRingColors.ringColor(for: w.worstRingTone, isDark: isDark))
                                .accessibilityHidden(true)
                            Text("\(Int(w.rolling.remainingPercent))% · \(Int(w.weekly.remainingPercent))%")
                                .fabushiFont(.monospacedCaption)
                                .foregroundStyle(theme.textPrimary)
                        } else {
                            Text(locale == .zhHans ? "配额" : "Usage")
                                .fabushiFont(.caption)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    Text(locale == .zhHans ? "5h / 周剩余" : "5h / Weekly")
                        .fabushiFont(.caption2)
                        .foregroundStyle(theme.textSecondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(theme.surfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(theme.hairlineBorder, lineWidth: 0.75))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(compactAccessibilityLabel)
            .accessibilityValue(accessibilityValueText)
            .accessibilityIdentifier("fabushi.v271.billing.usageRings.pill")

        case .detail:
            detailCard
                .accessibilityIdentifier("fabushi.v271.billing.usageRings.detail")
        }
    }

    private var detailCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                ringsGraphic(diameter: 88, strokeWidth: 7.5, ringSpacing: 13.0, tickLength: 9.0)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    if let w = windows, !unavailable {
                        legendRow(
                            title: locale == .zhHans ? "每周配额（外环）" : "Weekly Quota (Outer)",
                            window: w.weekly,
                            durationMinutes: FabushiGoAllowanceWindowsDto.weeklyDurationMinutes
                        )
                        legendRow(
                            title: locale == .zhHans ? "5小时滚动（内环）" : "5-Hour Rolling (Inner)",
                            window: w.rolling,
                            durationMinutes: FabushiGoAllowanceWindowsDto.rollingDurationMinutes
                        )
                    } else {
                        Label(
                            locale == .zhHans ? "暂无实时 Go 配额窗口" : "No live Go allowance window",
                            systemImage: "circle.dashed"
                        )
                        .fabushiFont(.subheadline)
                        .foregroundStyle(theme.textSecondary)
                        Text(
                            locale == .zhHans
                                ? "升级至 Fabushi Go 或连接订阅后将实时展示 5 小时与每周双环配额。"
                                : "Upgrade to Fabushi Go or link a subscription to monitor live 5-hour and weekly rings."
                        )
                        .fabushiFont(.caption)
                        .foregroundStyle(theme.textMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let w = windows, !unavailable {
                Divider()
                    .overlay(theme.separatorHairline)

                monthlyBreakdownBar(window: w.monthly)

                // Color-blind safe legend strip explaining status symbols & radial pace ticks
                HStack(spacing: 12) {
                    toneBadge(tone: .neutral, threshold: "≥30%")
                    toneBadge(tone: .warning, threshold: "10–29%")
                    toneBadge(tone: .critical, threshold: "<10%")
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(compactAccessibilityLabel)
        .accessibilityValue(accessibilityValueText)
    }

    private func legendRow(
        title: String,
        window: FabushiGoAllowanceWindowDto,
        durationMinutes: Double
    ) -> some View {
        let toneColor = FabushiUsageRingColors.ringColor(for: window.tone, isDark: isDark)
        let resetText = window.formattedResetCountdown(
            nowEpochSeconds: effectiveNowSeconds,
            locale: locale
        )
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: window.tone.systemSymbolName)
                    .fabushiFont(.caption)
                    .foregroundStyle(toneColor)
                Text(title)
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.textSecondary)
                Spacer(minLength: 4)
                Text("\(Int(window.remainingPercent))%")
                    .fabushiFont(.monospacedCaption)
                    .foregroundStyle(differentiateWithoutColor ? theme.textPrimary : toneColor)
            }
            HStack(spacing: 6) {
                Text(window.tone.accessibilityLabel(locale: locale))
                    .fabushiFont(.caption2)
                    .foregroundStyle(toneColor)
                if let resetText {
                    Text("·")
                        .fabushiFont(.caption2)
                        .foregroundStyle(theme.textMuted)
                    Text(locale == .zhHans ? "重置于 \(resetText)" : "Resets in \(resetText)")
                        .fabushiFont(.caption2)
                        .foregroundStyle(theme.textMuted)
                }
                if window.paceRemainingRatio(
                    durationMinutes: durationMinutes,
                    nowEpochSeconds: effectiveNowSeconds
                ) != nil {
                    Text("·")
                        .fabushiFont(.caption2)
                        .foregroundStyle(theme.textMuted)
                    Text(locale == .zhHans ? "含时间刻度" : "Pace tick")
                        .fabushiFont(.caption2)
                        .foregroundStyle(theme.textMuted)
                }
            }
        }
    }

    private func monthlyBreakdownBar(window: FabushiGoAllowanceWindowDto) -> some View {
        let toneColor = FabushiUsageRingColors.ringColor(for: window.tone, isDark: isDark)
        let resetText = window.formattedResetCountdown(
            nowEpochSeconds: effectiveNowSeconds,
            locale: locale
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: window.tone.systemSymbolName)
                    .fabushiFont(.caption)
                    .foregroundStyle(toneColor)
                Text(locale == .zhHans ? "每月总配额" : "Monthly Allowance")
                    .fabushiFont(.subheadline)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text(
                    locale == .zhHans
                        ? "剩余 \(Int(window.remainingPercent))%"
                        : "\(Int(window.remainingPercent))% left"
                )
                .fabushiFont(.monospacedCaption)
                .foregroundStyle(toneColor)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(FabushiUsageRingColors.trackColor(isDark: isDark))
                    Capsule()
                        .fill(toneColor)
                        .frame(width: max(4, geo.size.width * window.remainingRatio))
                }
            }
            .frame(height: 8)

            if let resetText {
                Text(locale == .zhHans ? "下次重置：\(resetText)" : "Next monthly reset in \(resetText)")
                    .fabushiFont(.caption2)
                    .foregroundStyle(theme.textSecondary)
            }
        }
    }

    private func toneBadge(tone: FabushiUsageTone, threshold: String) -> some View {
        let color = FabushiUsageRingColors.ringColor(for: tone, isDark: isDark)
        return HStack(spacing: 4) {
            Image(systemName: tone.systemSymbolName)
                .fabushiFont(.caption2)
                .foregroundStyle(color)
            Text("\(tone.accessibilityLabel(locale: locale)) \(threshold)")
                .fabushiFont(.caption2)
                .foregroundStyle(theme.textSecondary)
        }
    }

    private func ringsGraphic(
        diameter: CGFloat,
        strokeWidth: CGFloat,
        ringSpacing: CGFloat,
        tickLength: CGFloat
    ) -> some View {
        let track = FabushiUsageRingColors.trackColor(isDark: isDark)
        let tickColor = FabushiUsageRingColors.paceTickColor(isDark: isDark)
        let nowSec = effectiveNowSeconds

        return Canvas { context, size in
            let side = min(size.width, size.height)
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let outerR = max(4.0, side * 0.5 - strokeWidth * 0.5 - 1.0)
            let innerR = max(2.0, outerR - ringSpacing)

            guard let w = windows, !unavailable else {
                // Single outer dashed ring (`4 6` pattern) when unavailable
                var circlePath = Path()
                circlePath.addArc(
                    center: center,
                    radius: outerR,
                    startAngle: .degrees(-90),
                    endAngle: .degrees(270),
                    clockwise: false
                )
                context.stroke(
                    circlePath,
                    with: .color(track),
                    style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, dash: [4, 6])
                )
                return
            }

            let rings: [(radius: CGFloat, window: FabushiGoAllowanceWindowDto, duration: Double)] = [
                (outerR, w.weekly, FabushiGoAllowanceWindowsDto.weeklyDurationMinutes),
                (innerR, w.rolling, FabushiGoAllowanceWindowsDto.rollingDurationMinutes),
            ]

            for ring in rings {
                // Track circle
                var trackPath = Path()
                trackPath.addArc(
                    center: center,
                    radius: ring.radius,
                    startAngle: .degrees(-90),
                    endAngle: .degrees(270),
                    clockwise: false
                )
                context.stroke(
                    trackPath,
                    with: .color(track),
                    style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                )

                // Active remaining arc
                let ratio = ring.window.remainingRatio
                if ratio > 0.002 {
                    var arcPath = Path()
                    arcPath.addArc(
                        center: center,
                        radius: ring.radius,
                        startAngle: .degrees(-90),
                        endAngle: .degrees(-90 + 360.0 * ratio),
                        clockwise: false
                    )
                    let arcColor = FabushiUsageRingColors.ringColor(for: ring.window.tone, isDark: isDark)
                    context.stroke(
                        arcPath,
                        with: .color(arcColor),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                    )
                }

                // Radial pace tick showing remaining time fraction in the window
                if let pace = ring.window.paceRemainingRatio(
                    durationMinutes: ring.duration,
                    nowEpochSeconds: nowSec
                ) {
                    let theta = -Double.pi * 0.5 + Double.pi * 2.0 * pace
                    let halfTick = tickLength * 0.5
                    let rIn = max(1.0, ring.radius - halfTick)
                    let rOut = ring.radius + halfTick
                    var tickPath = Path()
                    tickPath.move(to: CGPoint(
                        x: center.x + CGFloat(cos(theta)) * rIn,
                        y: center.y + CGFloat(sin(theta)) * rIn
                    ))
                    tickPath.addLine(to: CGPoint(
                        x: center.x + CGFloat(cos(theta)) * rOut,
                        y: center.y + CGFloat(sin(theta)) * rOut
                    ))
                    context.stroke(
                        tickPath,
                        with: .color(tickColor),
                        style: StrokeStyle(lineWidth: max(1.5, strokeWidth * 0.25), lineCap: .round)
                    )
                }
            }
        }
        .frame(width: diameter, height: diameter)
    }

    private var compactAccessibilityLabel: String {
        locale == .zhHans ? "AI 配额双环" : "AI Usage Quota Rings"
    }

    private var accessibilityValueText: String {
        guard let w = windows, !unavailable else {
            return locale == .zhHans ? "配额数据暂不可用" : "Usage quota unavailable"
        }
        return w.accessibilitySummary(locale: locale, nowEpochSeconds: effectiveNowSeconds)
    }
}

// MARK: - Live Shell & Sidebar Widget (`PlatformModulesProviding.makeUsageRingsWidget`)

/// Self-contained interactive dual Usage Rings widget ready for iPad sidebar rail,
/// iPhone toolbar pill, and Settings summary. Tapping navigates to `.billing(section: "usage")`.
@MainActor
public struct FabushiUsageRingsWidget: View {
    @State private var viewModel: FabushiBillingViewModel
    private let variant: FabushiUsageRingsVariant
    private let router: ShellNavigationRouter

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    private var theme: FabushiTheme { injectedTheme ?? .default }

    public init(
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        variant: FabushiUsageRingsVariant = .compact
    ) {
        self.router = router
        self.variant = variant
        _viewModel = State(
            initialValue: FabushiBillingViewModel(
                coordinator: coordinator,
                router: router
            )
        )
    }

    public var body: some View {
        Button {
            router.navigate(to: .billing(section: "usage"), coordinator: viewModel.coordinator)
        } label: {
            FabushiUsageRingsView(
                windows: viewModel.activeGoWindows,
                variant: variant,
                unavailable: viewModel.activeGoWindows == nil
            )
            .fabushiMinimumTouchTarget()
        }
        .buttonStyle(.plain)
        .accessibilityHint(
            theme.locale == .zhHans ? "轻点查看订阅与配额详情" : "Tap to open Billing and Usage details"
        )
        .accessibilityIdentifier("fabushi.v271.billing.usageRingsWidget")
        .task(id: viewModel.coordinator.accountScopeGeneration) {
            await viewModel.refreshUsageLimits()
        }
        .onDisappear {
            viewModel.detachLifecycleHooks()
        }
    }
}

// MARK: - Composer HTTP 402/429 Limit Banner (`SessionGoLimitTray` / `SessionFreeLimitPanel`)

@MainActor
public struct FabushiSessionLimitBannerView: View {
    public let notice: FabushiSessionLimitNotice
    public let onEnableExtraUsage: (() -> Void)?
    public let onOpenBilling: () -> Void
    public let onConnectProvider: () -> Void
    public let onDismiss: (() -> Void)?

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var locale: FabushiLocale { theme.locale }

    public init(
        notice: FabushiSessionLimitNotice,
        onEnableExtraUsage: (() -> Void)? = nil,
        onOpenBilling: @escaping () -> Void,
        onConnectProvider: @escaping () -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        self.notice = notice
        self.onEnableExtraUsage = onEnableExtraUsage
        self.onOpenBilling = onOpenBilling
        self.onConnectProvider = onConnectProvider
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: notice.kind == .goLimit ? "gauge.with.dots.needle.100percent" : "exclamationmark.triangle.fill")
                    .fabushiFont(.headline)
                    .foregroundStyle(theme.warningColor)
                Text(titleText)
                    .fabushiFont(.subheadline)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                if let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.textSecondary)
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(locale == .zhHans ? "关闭" : "Dismiss")
                }
            }

            if let retrySec = notice.retryAfterSeconds, retrySec > 0 {
                let mins = max(1, (retrySec + 59) / 60)
                Text(
                    locale == .zhHans
                        ? "预计约 \(mins) 分钟后恢复配额。"
                        : "Quota resets in approximately \(mins)m."
                )
                .fabushiFont(.caption)
                .foregroundStyle(theme.textSecondary)
            }

            HStack(spacing: 8) {
                if notice.kind == .goLimit, let onEnableExtraUsage {
                    Button(action: onEnableExtraUsage) {
                        Text(locale == .zhHans ? "开启超额续用" : "Enable Extra Usage")
                            .fabushiFont(.footnote)
                            .foregroundStyle(theme.accentForegroundColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(theme.accentColor, in: Capsule())
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: onOpenBilling) {
                        Text(locale == .zhHans ? "升级 Fabushi Go" : "Upgrade to Go")
                            .fabushiFont(.footnote)
                            .foregroundStyle(theme.accentForegroundColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(theme.accentColor, in: Capsule())
                            .fabushiMinimumTouchTarget()
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onConnectProvider) {
                    Text(locale == .zhHans ? "关联已有订阅" : "Link Subscription")
                        .fabushiFont(.footnote)
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.surfaceElevated, in: Capsule())
                        .fabushiMinimumTouchTarget()
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius)
                .strokeBorder(theme.warningColor.opacity(0.5), lineWidth: 1)
        )
        .accessibilityIdentifier("fabushi.v271.billing.sessionLimitBanner")
    }

    private var titleText: String {
        switch notice.kind {
        case .goLimit:
            return locale == .zhHans
                ? "当前 Go 周期配额已用尽"
                : "Go allowance window reached 100%"
        case .freeLimit:
            return locale == .zhHans
                ? "免费推理额度已达上限"
                : "Free inference tier limit reached"
        }
    }
}
