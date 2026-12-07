import Foundation
import SwiftUI

/// Live execution timeline for a durable workflow run:
/// - Run status, `fabushi_internal` runtime badge, `0 LLM Tokens` telemetry, duration & step counters.
/// - Inline pending `HumanCheckpoint` CTA opening `FabushiHumanCheckpointSheet`.
/// - Vertical per-node `NodeExecutionTrace` timeline with stdout/stderr previews and error diagnostics.
/// - Step outputs JSON summary and Refresh / Cancel Run actions.
@MainActor
public struct FabushiWorkflowRunDetailView: View {
    public let run: FabushiWorkflowRunDTO
    public let viewModel: FabushiWorkflowsViewModel

    @State private var isCheckpointSheetPresented: Bool = false
    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    private var theme: FabushiTheme { injectedTheme ?? .default }

    public init(run: FabushiWorkflowRunDTO, viewModel: FabushiWorkflowsViewModel) {
        self.run = run
        self.viewModel = viewModel
    }

    private var currentRun: FabushiWorkflowRunDTO {
        viewModel.runs.first(where: { $0.runId == run.runId }) ?? run
    }

    public var body: some View {
        let locale = theme.locale
        let live = currentRun

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summaryCard(live: live, locale: locale)

                if live.status.needsHumanAttention {
                    checkpointCallout(live: live, locale: locale)
                }

                tracesSection(live: live, locale: locale)

                if !live.stepOutputs.isEmpty {
                    outputsSection(live: live, locale: locale)
                }
            }
            .padding(16)
        }
        .background(theme.surfacePrimary)
        .navigationTitle(FabushiWorkflowsStrings.text("wf.runDetail.title", locale: locale))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { @MainActor in
                        _ = await viewModel.refreshRun(runId: live.runId)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .fabushiMinimumTouchTarget()
                .accessibilityLabel(FabushiWorkflowsStrings.text("wf.action.refresh", locale: locale))
                .accessibilityIdentifier("fabushi.v271.workflows.runDetail.refreshButton")
            }
        }
        .sheet(isPresented: $isCheckpointSheetPresented) {
            FabushiHumanCheckpointSheet(run: live, viewModel: viewModel) {
                isCheckpointSheetPresented = false
            }
            .environment(theme)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.workflows.runDetail.root")
    }

    @ViewBuilder
    private func summaryCard(live: FabushiWorkflowRunDTO, locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: live.status.systemImage)
                    .foregroundStyle(statusColor(for: live.status))
                    .accessibilityHidden(true)
                Text(live.status.displayLabel(locale: locale))
                    .fabushiFont(.headline)
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 4)
                Text(live.llmTokensUsed == 0 ? FabushiWorkflowsStrings.text("wf.zeroTokenBadge", locale: locale) : "\(live.llmTokensUsed) tokens")
                    .fabushiFont(.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(live.llmTokensUsed == 0 ? theme.successColor : theme.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((live.llmTokensUsed == 0 ? theme.successColor : theme.accentColor).opacity(0.14), in: Capsule())
            }

            Text("\(live.workflowId) · \(live.runId)")
                .fabushiFont(.monospacedCaption)
                .foregroundStyle(theme.textSecondary)

            HStack(spacing: 12) {
                metricPill(label: "Steps", value: "\(live.stepsExecuted)")
                metricPill(label: "Replayed", value: "\(live.stepsReplayedFromCheckpoint)")
                metricPill(label: "Duration", value: "\(live.durationMs)ms")
                if live.dryRun {
                    metricPill(label: "Mode", value: "Dry-Run")
                }
            }

            if let error = live.error, !error.isEmpty {
                Text(error)
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.destructiveColor)
            }

            if !live.status.isTerminal {
                Button(role: .destructive) {
                    Task { @MainActor in
                        _ = await viewModel.cancelRun(runId: live.runId)
                    }
                } label: {
                    Label(
                        FabushiWorkflowsStrings.text("wf.action.cancelRun", locale: locale),
                        systemImage: "stop.circle.fill"
                    )
                    .fabushiFont(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.destructiveColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .fabushiMinimumTouchTarget()
                    .background(theme.destructiveColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("fabushi.v271.workflows.runDetail.cancelButton")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fabushiLiquidGlass(cornerRadius: FabushiLayoutMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func metricPill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .fabushiFont(.caption2)
                .foregroundStyle(theme.textSecondary)
            Text(value)
                .fabushiFont(.monospacedCaption)
                .fontWeight(.semibold)
                .foregroundStyle(theme.textPrimary)
        }
    }

    @ViewBuilder
    private func checkpointCallout(live: FabushiWorkflowRunDTO, locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme.warningColor)
                    .accessibilityHidden(true)
                Text(FabushiWorkflowsStrings.text("wf.checkpoint.bannerTitle", locale: locale))
                    .fabushiFont(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textPrimary)
            }
            Text(live.pendingTakeover?.reason ?? live.pendingApprovalReason ?? "")
                .fabushiFont(.caption)
                .foregroundStyle(theme.textSecondary)
            FabushiGlassPillButton(
                title: FabushiWorkflowsStrings.text("wf.action.reviewCheckpoint", locale: locale),
                systemImage: "hand.raised.fill",
                accessibilityID: "fabushi.v271.workflows.runDetail.reviewCheckpointButton",
                isProminent: true
            ) {
                isCheckpointSheetPresented = true
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.warningColor.opacity(0.12), in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
    }

    @ViewBuilder
    private func tracesSection(live: FabushiWorkflowRunDTO, locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            FabushiSectionHeader(FabushiWorkflowsStrings.text("wf.runDetail.tracesSection", locale: locale))
            if live.traces.isEmpty {
                Text(FabushiWorkflowsStrings.text("wf.runDetail.noTraces", locale: locale))
                    .fabushiFont(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
            } else {
                ForEach(live.traces) { trace in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(trace.nodeId)
                                .fabushiFont(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(theme.textPrimary)
                            Text(trace.nodeKind)
                                .fabushiFont(.caption2)
                                .foregroundStyle(theme.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(theme.accentColor.opacity(0.14), in: Capsule())
                            Spacer(minLength: 4)
                            Text("\(trace.status) · \(trace.durationMs)ms")
                                .fabushiFont(.monospacedCaption)
                                .foregroundStyle(theme.textSecondary)
                        }
                        if let stdout = trace.stdoutPreview, !stdout.isEmpty {
                            Text(stdout)
                                .fabushiFont(.monospacedCaption)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(5)
                        }
                        if let stderr = trace.stderrPreview, !stderr.isEmpty {
                            Text(stderr)
                                .fabushiFont(.monospacedCaption)
                                .foregroundStyle(theme.warningColor)
                                .lineLimit(4)
                        }
                        if let err = trace.error, !err.isEmpty {
                            Text(err)
                                .fabushiFont(.caption)
                                .foregroundStyle(theme.destructiveColor)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
                }
            }
        }
    }

    @ViewBuilder
    private func outputsSection(live: FabushiWorkflowRunDTO, locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FabushiSectionHeader(FabushiWorkflowsStrings.text("wf.runDetail.outputsSection", locale: locale))
            ForEach(live.stepOutputs.keys.sorted(), id: \.self) { key in
                if let value = live.stepOutputs[key] {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(key)
                            .fabushiFont(.monospacedCaption)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textPrimary)
                        Text(value.toJSONString())
                            .fabushiFont(.monospacedCaption)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(6)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }

    private func statusColor(for status: FabushiWorkflowRunStatus) -> Color {
        switch status {
        case .completed: return theme.successColor
        case .failed, .cancelled: return theme.destructiveColor
        case .pausedForApproval, .pausedForTakeover: return theme.warningColor
        default: return theme.accentColor
        }
    }
}
