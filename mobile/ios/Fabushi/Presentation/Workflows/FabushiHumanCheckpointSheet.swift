import Foundation
import SwiftUI

/// Interactive modal sheet for resolving durable `HumanCheckpoint` gates:
/// - `pausedForTakeover`: shows `TakeoverRequest` (`reason`, `page_url`, `checkpoint_kind`, `step_index`),
///   offers one-tap "Open in Built-in Browser" via `router.navigate(to: .browser(url:), coordinator:)`,
///   optional operator note, and "Mark Takeover Completed" (`takeover_completed` with `resume_step_index`).
/// - `pausedForApproval`: shows `pendingApprovalReason`, optional operator note,
///   "Approve & Resume" (`approve`), and "Reject Run" (`reject`).
@MainActor
public struct FabushiHumanCheckpointSheet: View {
    public let run: FabushiWorkflowRunDTO
    public let viewModel: FabushiWorkflowsViewModel
    public let onDismiss: () -> Void

    @State private var operatorNote: String = ""
    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    private var theme: FabushiTheme { injectedTheme ?? .default }

    public init(
        run: FabushiWorkflowRunDTO,
        viewModel: FabushiWorkflowsViewModel,
        onDismiss: @escaping () -> Void
    ) {
        self.run = run
        self.viewModel = viewModel
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let locale = theme.locale
        let isTakeover = run.status == .pausedForTakeover || run.pendingTakeover != nil

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard(isTakeover: isTakeover, locale: locale)

                    if let takeover = run.pendingTakeover {
                        takeoverDetailsCard(takeover: takeover, locale: locale)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        FabushiSectionHeader(FabushiWorkflowsStrings.text("wf.checkpoint.notePlaceholder", locale: locale))
                        TextField(
                            FabushiWorkflowsStrings.text("wf.checkpoint.notePlaceholder", locale: locale),
                            text: $operatorNote,
                            axis: .vertical
                        )
                        .lineLimit(2...4)
                        .fabushiFont(.body)
                        .padding(10)
                        .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityIdentifier("fabushi.v271.workflows.checkpoint.noteField")
                    }

                    actionButtons(isTakeover: isTakeover, locale: locale)
                }
                .padding(16)
            }
            .background(theme.surfacePrimary)
            .navigationTitle(FabushiWorkflowsStrings.text("wf.checkpoint.sheetTitle", locale: locale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(FabushiWorkflowsStrings.text("wf.action.close", locale: locale)) {
                        onDismiss()
                    }
                    .fabushiMinimumTouchTarget()
                    .accessibilityIdentifier("fabushi.v271.workflows.checkpoint.closeButton")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.workflows.checkpoint.sheet")
    }

    @ViewBuilder
    private func headerCard(isTakeover: Bool, locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: isTakeover ? "person.crop.circle.badge.exclamationmark" : "hand.raised.circle.fill")
                    .foregroundStyle(theme.warningColor)
                    .fabushiFont(.title3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        FabushiWorkflowsStrings.text(
                            isTakeover ? "wf.checkpoint.takeoverTitle" : "wf.checkpoint.approvalTitle",
                            locale: locale
                        )
                    )
                    .fabushiFont(.headline)
                    .foregroundStyle(theme.textPrimary)
                    Text("\(run.workflowId) · \(run.runId)")
                        .fabushiFont(.monospacedCaption)
                        .foregroundStyle(theme.textSecondary)
                }
            }

            let reasonText = run.pendingTakeover?.reason
                ?? run.pendingApprovalReason
                ?? run.status.displayLabel(locale: locale)
            Text(reasonText)
                .fabushiFont(.body)
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fabushiLiquidGlass(cornerRadius: FabushiLayoutMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func takeoverDetailsCard(takeover: FabushiTakeoverRequestDTO, locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(takeover.nodeId)
                    .fabushiFont(.monospacedCaption)
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(theme.surfaceElevated, in: Capsule())

                if let kind = takeover.checkpointKind, !kind.isEmpty {
                    Text(kind)
                        .fabushiFont(.caption2)
                        .foregroundStyle(theme.warningColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(theme.warningColor.opacity(0.14), in: Capsule())
                }

                if let stepIndex = takeover.stepIndex {
                    Text("Step #\(stepIndex)")
                        .fabushiFont(.caption2)
                        .foregroundStyle(theme.textSecondary)
                }
            }

            if let pageUrl = takeover.pageUrl, !pageUrl.isEmpty {
                Text(pageUrl)
                    .fabushiFont(.monospacedCaption)
                    .foregroundStyle(theme.textLink)
                    .lineLimit(3)

                FabushiGlassPillButton(
                    title: FabushiWorkflowsStrings.text("wf.checkpoint.openBrowser", locale: locale),
                    systemImage: "safari.fill",
                    accessibilityID: "fabushi.v271.workflows.checkpoint.openBrowserButton",
                    isProminent: false
                ) {
                    onDismiss()
                    viewModel.router.navigate(
                        to: .browser(url: pageUrl),
                        coordinator: viewModel.coordinator
                    )
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
    }

    @ViewBuilder
    private func actionButtons(isTakeover: Bool, locale: FabushiLocale) -> some View {
        let noteTrimmed = operatorNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let notePayload: FabushiJSONValue? = noteTrimmed.isEmpty
            ? nil
            : .object(["note": .string(noteTrimmed)])

        VStack(alignment: .leading, spacing: 10) {
            if isTakeover {
                FabushiGlassPillButton(
                    title: FabushiWorkflowsStrings.text("wf.checkpoint.markTakeoverDone", locale: locale),
                    systemImage: "checkmark.seal.fill",
                    accessibilityID: "fabushi.v271.workflows.checkpoint.takeoverCompletedButton",
                    isProminent: true
                ) {
                    Task { @MainActor in
                        let resumed = await viewModel.resumeRun(
                            runId: run.runId,
                            workflowId: run.workflowId,
                            decision: .takeoverCompleted(
                                payload: notePayload,
                                resumeStepIndex: run.pendingTakeover?.stepIndex
                            ),
                            locale: locale
                        )
                        if resumed != nil {
                            onDismiss()
                        }
                    }
                }
                .disabled(viewModel.isSubmitting)
            } else {
                FabushiGlassPillButton(
                    title: FabushiWorkflowsStrings.text("wf.checkpoint.approve", locale: locale),
                    systemImage: "checkmark.circle.fill",
                    accessibilityID: "fabushi.v271.workflows.checkpoint.approveButton",
                    isProminent: true
                ) {
                    Task { @MainActor in
                        let resumed = await viewModel.resumeRun(
                            runId: run.runId,
                            workflowId: run.workflowId,
                            decision: .approve(payload: notePayload),
                            locale: locale
                        )
                        if resumed != nil {
                            onDismiss()
                        }
                    }
                }
                .disabled(viewModel.isSubmitting)
            }

            Button(role: .destructive) {
                Task { @MainActor in
                    let rejected = await viewModel.resumeRun(
                        runId: run.runId,
                        workflowId: run.workflowId,
                        decision: .reject(reason: noteTrimmed.isEmpty ? "rejected_by_operator" : noteTrimmed),
                        locale: locale
                    )
                    if rejected != nil {
                        onDismiss()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "xmark.octagon.fill")
                        .accessibilityHidden(true)
                    Text(FabushiWorkflowsStrings.text("wf.checkpoint.reject", locale: locale))
                        .fabushiFont(.subheadline)
                        .fontWeight(.semibold)
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .fabushiMinimumTouchTarget()
                .background(theme.destructiveColor, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.pillButtonCornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isSubmitting)
            .accessibilityIdentifier("fabushi.v271.workflows.checkpoint.rejectButton")
        }
    }
}
