import Foundation
import SwiftUI

/// Native Apple HIG Zero-Token Durable Workflows & 5-Field Cron Scheduler Studio (`v2.7.0`).
///
/// Strictly ZERO nested root `NavigationStack` and ZERO conflicting `.topBarLeading` toolbar items
/// so it mounts cleanly inside both iPad split-view stage and iPhone modal sheet / push stacks.
@MainActor
public struct FabushiWorkflowsStudioView: View {
    public let initialWorkflowId: String?

    @State private var viewModel: FabushiWorkflowsViewModel
    @State private var isCreateWorkflowSheetPresented: Bool = false
    @State private var isCronEditorPresented: Bool = false
    @State private var cronEditingWorkflow: FabushiWorkflowRecordDTO?
    @State private var inspectedRun: FabushiWorkflowRunDTO?
    @State private var checkpointRun: FabushiWorkflowRunDTO?

    // Workflow creation draft fields
    @State private var draftWorkflowName: String = ""
    @State private var draftWorkflowDescription: String = ""
    @State private var draftInterpreter: String = "sh"
    @State private var draftInlineScript: String = "echo \"FABUSHI_ZERO_TOKEN_OK\""
    @State private var draftScheduleCron: String = ""
    @State private var draftTimezone: String = "UTC"
    @State private var draftMisfireWake: Bool = true

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    private var theme: FabushiTheme { injectedTheme ?? .default }

    public init(
        initialWorkflowId: String? = nil,
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        cleanupHub: FabushiAgentStudioLogoutCleanupHub = FabushiAgentStudioLogoutCleanupHub()
    ) {
        self.initialWorkflowId = initialWorkflowId
        self._viewModel = State(
            initialValue: FabushiWorkflowsViewModel(
                coordinator: coordinator,
                router: router,
                cleanupHub: cleanupHub,
                initialWorkflowId: initialWorkflowId
            )
        )
    }

    public var body: some View {
        let locale = theme.locale

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let errorText = viewModel.lastErrorMessage, !errorText.isEmpty {
                    errorBanner(text: errorText, locale: locale)
                }

                if case .unauthenticated = viewModel.coordinator.authState {
                    signInNoticeBanner(locale: locale)
                }

                if let pending = viewModel.pendingCheckpointRuns.first {
                    pendingCheckpointBanner(run: pending, locale: locale)
                }

                Picker(
                    FabushiWorkflowsStrings.text("wf.title", locale: locale),
                    selection: $viewModel.selectedTab
                ) {
                    ForEach(FabushiWorkflowsStudioTab.allCases) { tab in
                        Text(tab.title(locale: locale)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("fabushi.v271.workflows.tabPicker")

                switch viewModel.selectedTab {
                case .workflows:
                    workflowsTabContent(locale: locale)
                case .runs:
                    runsTabContent(locale: locale)
                case .schedules:
                    schedulesTabContent(locale: locale)
                }
            }
            .padding(16)
        }
        .background(theme.surfacePrimary)
        .navigationTitle(FabushiWorkflowsStrings.text("wf.title", locale: locale))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    if viewModel.selectedTab == .schedules {
                        cronEditingWorkflow = nil
                        isCronEditorPresented = true
                    } else {
                        resetCreateDraft()
                        isCreateWorkflowSheetPresented = true
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .fabushiMinimumTouchTarget()
                .accessibilityLabel(
                    FabushiWorkflowsStrings.text(
                        viewModel.selectedTab == .schedules ? "wf.action.newCron" : "wf.action.newWorkflow",
                        locale: locale
                    )
                )
                .accessibilityIdentifier("fabushi.v271.workflows.addButton")

                Button {
                    Task { @MainActor in
                        await viewModel.loadAll(initialWorkflowId: initialWorkflowId)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .fabushiMinimumTouchTarget()
                .accessibilityLabel(FabushiWorkflowsStrings.text("wf.action.refresh", locale: locale))
                .accessibilityIdentifier("fabushi.v271.workflows.refreshButton")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.workflows.root")
        .task(id: viewModel.coordinator.accountScopeGeneration) {
            viewModel.startEventObservation()
            await viewModel.loadAll(initialWorkflowId: initialWorkflowId)
        }
        .onDisappear {
            viewModel.stopEventObservation()
            viewModel.stopRunPolling()
        }
        .onChange(of: viewModel.coordinator.accountScopeGeneration) { _, _ in
            viewModel.syncAccountScopeIfNeeded()
        }
        .onChange(of: viewModel.coordinator.activeAccountId) { _, _ in
            viewModel.syncAccountScopeIfNeeded()
        }
        .sheet(isPresented: $isCreateWorkflowSheetPresented) {
            createWorkflowSheet(locale: locale)
                .environment(theme)
        }
        .sheet(isPresented: $isCronEditorPresented) {
            FabushiCronScheduleEditorSheet(
                viewModel: viewModel,
                editingWorkflowId: cronEditingWorkflow?.workflowId,
                initialName: cronEditingWorkflow?.name ?? "",
                initialExpression: cronEditingWorkflow?.schedule?.summaryExpression ?? "0 9 * * 1-5",
                initialTimezone: cronEditingWorkflow?.schedule?.timezoneName ?? "UTC"
            ) {
                isCronEditorPresented = false
                cronEditingWorkflow = nil
            }
            .environment(theme)
        }
        .sheet(item: $inspectedRun) { run in
            NavigationStack {
                FabushiWorkflowRunDetailView(run: run, viewModel: viewModel)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(FabushiWorkflowsStrings.text("wf.action.close", locale: locale)) {
                                inspectedRun = nil
                            }
                            .fabushiMinimumTouchTarget()
                        }
                    }
            }
            .environment(theme)
        }
        .sheet(item: $checkpointRun) { run in
            FabushiHumanCheckpointSheet(run: run, viewModel: viewModel) {
                checkpointRun = nil
            }
            .environment(theme)
        }
    }

    // MARK: - Banners

    @ViewBuilder
    private func errorBanner(text: String, locale: FabushiLocale) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.warningColor)
                .accessibilityHidden(true)
            Text(text)
                .fabushiFont(.caption)
                .foregroundStyle(theme.textPrimary)
            Spacer(minLength: 4)
            Button {
                viewModel.lastErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(theme.textSecondary)
                    .fabushiMinimumTouchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(FabushiWorkflowsStrings.text("wf.action.close", locale: locale))
        }
        .padding(12)
        .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
    }

    @ViewBuilder
    private func signInNoticeBanner(locale: FabushiLocale) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .foregroundStyle(theme.accentColor)
                .accessibilityHidden(true)
            Text(FabushiWorkflowsStrings.text("wf.signInRequired", locale: locale))
                .fabushiFont(.caption)
                .foregroundStyle(theme.textSecondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
    }

    @ViewBuilder
    private func pendingCheckpointBanner(run: FabushiWorkflowRunDTO, locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.circle.fill")
                    .foregroundStyle(theme.warningColor)
                    .accessibilityHidden(true)
                Text(FabushiWorkflowsStrings.text("wf.checkpoint.bannerTitle", locale: locale))
                    .fabushiFont(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 4)
                Text(run.status.displayLabel(locale: locale))
                    .fabushiFont(.caption2)
                    .foregroundStyle(theme.warningColor)
            }
            Text(run.pendingTakeover?.reason ?? run.pendingApprovalReason ?? run.workflowId)
                .fabushiFont(.caption)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
            FabushiGlassPillButton(
                title: FabushiWorkflowsStrings.text("wf.action.reviewCheckpoint", locale: locale),
                systemImage: "checkmark.shield.fill",
                accessibilityID: "fabushi.v271.workflows.pendingCheckpointButton",
                isProminent: true
            ) {
                checkpointRun = run
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fabushiLiquidGlass(cornerRadius: FabushiLayoutMetrics.cardCornerRadius)
    }

    // MARK: - Tab 1: Durable Workflows

    @ViewBuilder
    private func workflowsTabContent(locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(
                FabushiWorkflowsStrings.text("wf.searchPlaceholder", locale: locale),
                text: $viewModel.searchQuery
            )
            .fabushiFont(.body)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(10)
            .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityIdentifier("fabushi.v271.workflows.searchField")

            HStack(spacing: 8) {
                ForEach(FabushiWorkflowModeFilter.allCases) { filter in
                    Button {
                        viewModel.modeFilter = filter
                    } label: {
                        Text(filter.title(locale: locale))
                            .fabushiFont(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(viewModel.modeFilter == filter ? theme.accentForegroundColor : theme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                viewModel.modeFilter == filter ? theme.accentColor : theme.surfaceSecondary,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            let items = viewModel.filteredWorkflows
            if items.isEmpty {
                FabushiEmptyStateView(
                    title: FabushiWorkflowsStrings.text("wf.empty.workflowsTitle", locale: locale),
                    systemImage: "flowchart.fill",
                    descriptionText: FabushiWorkflowsStrings.text("wf.empty.workflowsDesc", locale: locale),
                    accessibilityID: "fabushi.v271.workflows.emptyState"
                )
            } else {
                ForEach(items) { workflow in
                    workflowCard(workflow: workflow, locale: locale)
                }
            }
        }
    }

    @ViewBuilder
    private func workflowCard(workflow: FabushiWorkflowRecordDTO, locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(workflow.name)
                        .fabushiFont(.headline)
                        .foregroundStyle(theme.textPrimary)
                    if !workflow.description.isEmpty {
                        Text(workflow.description)
                            .fabushiFont(.caption)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                Text(workflow.mode.displayLabel(locale: locale))
                    .fabushiFont(.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(workflow.mode.isZeroToken ? theme.successColor : theme.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        (workflow.mode.isZeroToken ? theme.successColor : theme.accentColor).opacity(0.14),
                        in: Capsule()
                    )
            }

            HStack(spacing: 10) {
                if let sched = workflow.schedule {
                    Label(sched.summaryExpression, systemImage: "clock.fill")
                        .fabushiFont(.monospacedCaption)
                        .foregroundStyle(theme.textSecondary)
                }
                if let next = workflow.nextRunFormatted, !next.isEmpty {
                    Text(next)
                        .fabushiFont(.caption2)
                        .foregroundStyle(theme.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("v\(workflow.version)")
                    .fabushiFont(.monospacedCaption)
                    .foregroundStyle(theme.textSecondary)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    runWorkflowButtons(workflow: workflow, locale: locale)
                }
                VStack(alignment: .leading, spacing: 8) {
                    runWorkflowButtons(workflow: workflow, locale: locale)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.workflows.card.\(workflow.workflowId)")
    }

    @ViewBuilder
    private func runWorkflowButtons(workflow: FabushiWorkflowRecordDTO, locale: FabushiLocale) -> some View {
        FabushiGlassPillButton(
            title: FabushiWorkflowsStrings.text("wf.action.run", locale: locale),
            systemImage: "play.fill",
            accessibilityID: "fabushi.v271.workflows.run.\(workflow.workflowId)",
            isProminent: true
        ) {
            Task { @MainActor in
                if let report = await viewModel.triggerRun(workflowId: workflow.workflowId, dryRun: false) {
                    if report.status.needsHumanAttention {
                        checkpointRun = report
                    } else {
                        inspectedRun = report
                    }
                }
            }
        }
        .disabled(viewModel.isSubmitting)

        FabushiGlassPillButton(
            title: FabushiWorkflowsStrings.text("wf.action.dryRun", locale: locale),
            systemImage: "checkmark.seal",
            accessibilityID: "fabushi.v271.workflows.dryRun.\(workflow.workflowId)",
            isProminent: false
        ) {
            Task { @MainActor in
                if let report = await viewModel.triggerRun(workflowId: workflow.workflowId, dryRun: true) {
                    inspectedRun = report
                }
            }
        }
        .disabled(viewModel.isSubmitting)

        FabushiGlassPillButton(
            title: FabushiWorkflowsStrings.text(workflow.enabled ? "wf.action.pause" : "wf.action.resume", locale: locale),
            systemImage: workflow.enabled ? "pause.fill" : "play.circle",
            accessibilityID: "fabushi.v271.workflows.toggle.\(workflow.workflowId)",
            isProminent: false
        ) {
            Task { @MainActor in
                _ = await viewModel.toggleWorkflowEnabled(workflow)
            }
        }

        Button {
            cronEditingWorkflow = workflow
            isCronEditorPresented = true
        } label: {
            Image(systemName: "calendar.badge.clock")
                .foregroundStyle(theme.accentColor)
                .fabushiMinimumTouchTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(FabushiWorkflowsStrings.text("wf.action.editSchedule", locale: locale))

        Button(role: .destructive) {
            Task { @MainActor in
                _ = await viewModel.deleteWorkflow(workflowId: workflow.workflowId)
            }
        } label: {
            Image(systemName: "trash")
                .foregroundStyle(theme.destructiveColor)
                .fabushiMinimumTouchTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(FabushiWorkflowsStrings.text("wf.action.delete", locale: locale))
    }

    // MARK: - Tab 2: Execution Runs

    @ViewBuilder
    private func runsTabContent(locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if viewModel.runs.isEmpty {
                FabushiEmptyStateView(
                    title: FabushiWorkflowsStrings.text("wf.empty.runsTitle", locale: locale),
                    systemImage: "list.bullet.rectangle.portrait",
                    descriptionText: FabushiWorkflowsStrings.text("wf.empty.runsDesc", locale: locale),
                    accessibilityID: "fabushi.v271.workflows.runsEmptyState"
                )
            } else {
                ForEach(viewModel.runs) { run in
                    Button {
                        if run.status.needsHumanAttention {
                            checkpointRun = run
                        } else {
                            inspectedRun = run
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: run.status.systemImage)
                                    .foregroundStyle(runStatusColor(run.status))
                                    .accessibilityHidden(true)
                                Text(run.workflowId)
                                    .fabushiFont(.subheadline)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(theme.textPrimary)
                                Spacer(minLength: 4)
                                Text(run.status.displayLabel(locale: locale))
                                    .fabushiFont(.caption2)
                                    .foregroundStyle(runStatusColor(run.status))
                            }
                            HStack(spacing: 10) {
                                Text(run.runId)
                                    .fabushiFont(.monospacedCaption)
                                    .foregroundStyle(theme.textSecondary)
                                Spacer(minLength: 4)
                                Text(run.llmTokensUsed == 0 ? FabushiWorkflowsStrings.text("wf.zeroTokenBadge", locale: locale) : "\(run.llmTokensUsed) tok")
                                    .fabushiFont(.caption2)
                                    .foregroundStyle(theme.successColor)
                                Text("\(run.durationMs)ms")
                                    .fabushiFont(.monospacedCaption)
                                    .foregroundStyle(theme.textSecondary)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Tab 3: Unified 5-Field Cron Schedules

    @ViewBuilder
    private func schedulesTabContent(locale: FabushiLocale) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            FabushiGlassPillButton(
                title: FabushiWorkflowsStrings.text("wf.action.newCron", locale: locale),
                systemImage: "calendar.badge.plus",
                accessibilityID: "fabushi.v271.workflows.newCronButton",
                isProminent: true
            ) {
                cronEditingWorkflow = nil
                isCronEditorPresented = true
            }

            if viewModel.cronJobs.isEmpty {
                FabushiEmptyStateView(
                    title: FabushiWorkflowsStrings.text("wf.empty.cronTitle", locale: locale),
                    systemImage: "clock.arrow.2.circlepath",
                    descriptionText: FabushiWorkflowsStrings.text("wf.empty.cronDesc", locale: locale),
                    accessibilityID: "fabushi.v271.workflows.cronEmptyState"
                )
            } else {
                ForEach(viewModel.cronJobs) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(job.name)
                                    .fabushiFont(.headline)
                                    .foregroundStyle(theme.textPrimary)
                                Text("\(job.schedule) · \(job.timezone ?? "UTC")")
                                    .fabushiFont(.monospacedCaption)
                                    .foregroundStyle(theme.textSecondary)
                            }
                            Spacer(minLength: 4)
                            Toggle("", isOn: Binding(
                                get: { job.enabled },
                                set: { newVal in
                                    Task { @MainActor in
                                        _ = await viewModel.toggleCronJob(job, enabled: newVal)
                                    }
                                }
                            ))
                            .labelsHidden()
                            .accessibilityLabel(job.name)
                        }

                        if let next = job.nextRunFormatted, !next.isEmpty {
                            Text(next)
                                .fabushiFont(.caption2)
                                .foregroundStyle(theme.textMuted)
                        }

                        HStack(spacing: 10) {
                            Text(job.executionMode.displayLabel(locale: locale))
                                .fabushiFont(.caption2)
                                .foregroundStyle(job.executionMode.isZeroToken ? theme.successColor : theme.accentColor)
                            Spacer(minLength: 4)
                            Button {
                                Task { @MainActor in
                                    _ = await viewModel.runCronJob(jobId: job.jobId)
                                }
                            } label: {
                                Label(FabushiWorkflowsStrings.text("wf.action.run", locale: locale), systemImage: "play.fill")
                                    .fabushiFont(.caption)
                                    .foregroundStyle(theme.accentColor)
                                    .fabushiMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                Task { @MainActor in
                                    _ = await viewModel.deleteCronJob(jobId: job.jobId)
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(theme.destructiveColor)
                                    .fabushiMinimumTouchTarget()
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(FabushiWorkflowsStrings.text("wf.action.delete", locale: locale))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.surfaceSecondary, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
                }
            }
        }
    }

    // MARK: - Create Workflow Sheet

    @ViewBuilder
    private func createWorkflowSheet(locale: FabushiLocale) -> some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        FabushiWorkflowsStrings.text("wf.create.namePlaceholder", locale: locale),
                        text: $draftWorkflowName
                    )
                    .accessibilityIdentifier("fabushi.v271.workflows.create.nameField")

                    TextField(
                        FabushiWorkflowsStrings.text("wf.create.descPlaceholder", locale: locale),
                        text: $draftWorkflowDescription
                    )
                }

                Section(FabushiWorkflowsStrings.text("wf.create.scriptSection", locale: locale)) {
                    Picker(FabushiWorkflowsStrings.text("wf.create.interpreterLabel", locale: locale), selection: $draftInterpreter) {
                        Text("sh").tag("sh")
                        Text("bash").tag("bash")
                        Text("python3").tag("python3")
                        Text("node").tag("node")
                    }
                    TextField(
                        FabushiWorkflowsStrings.text("wf.cron.scriptPlaceholder", locale: locale),
                        text: $draftInlineScript,
                        axis: .vertical
                    )
                    .fabushiFont(.monospacedCaption)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(3...6)
                    .accessibilityIdentifier("fabushi.v271.workflows.create.scriptField")
                }

                Section(FabushiWorkflowsStrings.text("wf.create.scheduleSection", locale: locale)) {
                    TextField(
                        FabushiWorkflowsStrings.text("wf.cron.exprPlaceholder", locale: locale),
                        text: $draftScheduleCron
                    )
                    .fabushiFont(.monospacedCaption)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                    Picker(FabushiWorkflowsStrings.text("wf.cron.timezoneLabel", locale: locale), selection: $draftTimezone) {
                        ForEach(FabushiCronPreset.commonTimezones, id: \.self) { tz in
                            Text(tz).tag(tz)
                        }
                    }

                    Toggle(
                        FabushiWorkflowsStrings.text(
                            draftMisfireWake ? "wf.cron.misfireWake" : "wf.cron.misfireSkip",
                            locale: locale
                        ),
                        isOn: $draftMisfireWake
                    )
                }
            }
            .navigationTitle(FabushiWorkflowsStrings.text("wf.create.title", locale: locale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(FabushiWorkflowsStrings.text("wf.action.cancel", locale: locale)) {
                        isCreateWorkflowSheetPresented = false
                    }
                    .fabushiMinimumTouchTarget()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(FabushiWorkflowsStrings.text("wf.action.create", locale: locale)) {
                        Task { @MainActor in
                            let policy: FabushiWorkflowMisfirePolicy = draftMisfireWake
                                ? .runOnceOnWake(misfireGraceSecs: nil)
                                : .skip
                            let created = await viewModel.createQuickScriptWorkflow(
                                name: draftWorkflowName,
                                description: draftWorkflowDescription,
                                interpreter: draftInterpreter,
                                inlineScript: draftInlineScript,
                                scheduleCron: draftScheduleCron.isEmpty ? nil : draftScheduleCron,
                                timezone: draftTimezone,
                                misfirePolicy: policy,
                                enabled: true
                            )
                            if created != nil {
                                isCreateWorkflowSheetPresented = false
                            }
                        }
                    }
                    .disabled(
                        viewModel.isSubmitting
                            || draftWorkflowName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || draftInlineScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                    .fabushiMinimumTouchTarget()
                    .accessibilityIdentifier("fabushi.v271.workflows.create.submitButton")
                }
            }
        }
    }

    private func resetCreateDraft() {
        draftWorkflowName = ""
        draftWorkflowDescription = ""
        draftInterpreter = "sh"
        draftInlineScript = "echo \"FABUSHI_ZERO_TOKEN_OK\""
        draftScheduleCron = ""
        draftTimezone = "UTC"
        draftMisfireWake = true
    }

    private func runStatusColor(_ status: FabushiWorkflowRunStatus) -> Color {
        switch status {
        case .completed: return theme.successColor
        case .failed, .cancelled: return theme.destructiveColor
        case .pausedForApproval, .pausedForTakeover: return theme.warningColor
        default: return theme.accentColor
        }
    }
}
