import Foundation
import SwiftUI

/// Native Apple HIG 5-field Cron Schedule builder sheet with:
/// - Quick presets (`*/15 * * * *`, `0 * * * *`, `0 9 * * *`, `0 9 * * 1-5`, `0 9 * * 1`, `0 9 1 * *`)
/// - Individual 5-field editor (`minute`, `hour`, `day-of-month`, `month`, `day-of-week`) synced with raw expression
/// - IANA timezone selector & `RunOnceOnWake` / `Skip` misfire policy selector
/// - Live next-5-fire preview backed by `workflows.previewSchedule` (`/api/v1/fabushi/schedules/preview` + local fallback)
@MainActor
public struct FabushiCronScheduleEditorSheet: View {
    public let viewModel: FabushiWorkflowsViewModel
    public let editingWorkflowId: String?
    public let initialName: String
    public let initialExpression: String
    public let initialTimezone: String
    public let onDismiss: () -> Void

    @State private var name: String
    @State private var expression: String
    @State private var fieldMin: String = "0"
    @State private var fieldHour: String = "9"
    @State private var fieldDom: String = "*"
    @State private var fieldMonth: String = "*"
    @State private var fieldDow: String = "1-5"
    @State private var timezone: String
    @State private var misfireWake: Bool = true
    @State private var inlineScript: String = "echo \"FABUSHI_CRON_OK\""

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    private var theme: FabushiTheme { injectedTheme ?? .default }

    public init(
        viewModel: FabushiWorkflowsViewModel,
        editingWorkflowId: String? = nil,
        initialName: String = "",
        initialExpression: String = "0 9 * * 1-5",
        initialTimezone: String = "UTC",
        onDismiss: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.editingWorkflowId = editingWorkflowId
        self.initialName = initialName
        self.initialExpression = initialExpression
        self.initialTimezone = initialTimezone
        self.onDismiss = onDismiss
        self._name = State(initialValue: initialName)
        self._expression = State(initialValue: initialExpression)
        self._timezone = State(initialValue: initialTimezone.isEmpty ? "UTC" : initialTimezone)
    }

    public var body: some View {
        let locale = theme.locale

        NavigationStack {
            Form {
                if editingWorkflowId == nil {
                    Section {
                        TextField(
                            FabushiWorkflowsStrings.text("wf.cron.namePlaceholder", locale: locale),
                            text: $name
                        )
                        .accessibilityIdentifier("fabushi.v271.workflows.cron.nameField")

                        TextField(
                            FabushiWorkflowsStrings.text("wf.cron.scriptPlaceholder", locale: locale),
                            text: $inlineScript,
                            axis: .vertical
                        )
                        .fabushiFont(.monospacedCaption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(2...4)
                        .accessibilityIdentifier("fabushi.v271.workflows.cron.scriptField")
                    }
                }

                Section(FabushiWorkflowsStrings.text("wf.cron.presetsSection", locale: locale)) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(FabushiCronPreset.allPresets) { preset in
                                Button {
                                    applyExpression(preset.expression)
                                } label: {
                                    Text(preset.title(locale: locale))
                                        .fabushiFont(.caption)
                                        .fontWeight(.semibold)
                                        .foregroundStyle(expression == preset.expression ? theme.accentForegroundColor : theme.textPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(
                                            expression == preset.expression ? theme.accentColor : theme.surfaceElevated,
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section(FabushiWorkflowsStrings.text("wf.cron.fieldsSection", locale: locale)) {
                    TextField(
                        FabushiWorkflowsStrings.text("wf.cron.exprPlaceholder", locale: locale),
                        text: $expression
                    )
                    .fabushiFont(.monospacedCaption)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: expression) { _, newValue in
                        syncFieldsFromExpression(newValue)
                    }
                    .accessibilityIdentifier("fabushi.v271.workflows.cron.expressionField")

                    HStack(spacing: 6) {
                        cronFieldCell(title: FabushiWorkflowsStrings.text("wf.cron.fieldMinute", locale: locale), text: $fieldMin)
                        cronFieldCell(title: FabushiWorkflowsStrings.text("wf.cron.fieldHour", locale: locale), text: $fieldHour)
                        cronFieldCell(title: FabushiWorkflowsStrings.text("wf.cron.fieldDom", locale: locale), text: $fieldDom)
                        cronFieldCell(title: FabushiWorkflowsStrings.text("wf.cron.fieldMonth", locale: locale), text: $fieldMonth)
                        cronFieldCell(title: FabushiWorkflowsStrings.text("wf.cron.fieldDow", locale: locale), text: $fieldDow)
                    }

                    Picker(FabushiWorkflowsStrings.text("wf.cron.timezoneLabel", locale: locale), selection: $timezone) {
                        ForEach(FabushiCronPreset.commonTimezones, id: \.self) { tz in
                            Text(tz).tag(tz)
                        }
                    }

                    Toggle(
                        FabushiWorkflowsStrings.text(
                            misfireWake ? "wf.cron.misfireWake" : "wf.cron.misfireSkip",
                            locale: locale
                        ),
                        isOn: $misfireWake
                    )

                    Button {
                        Task { @MainActor in
                            _ = await viewModel.previewSchedule(
                                expression: expression,
                                timezone: timezone,
                                count: 5
                            )
                        }
                    } label: {
                        Label(
                            FabushiWorkflowsStrings.text("wf.cron.previewButton", locale: locale),
                            systemImage: "calendar.badge.clock"
                        )
                        .fabushiFont(.subheadline)
                        .fontWeight(.semibold)
                    }
                    .accessibilityIdentifier("fabushi.v271.workflows.cron.previewButton")
                }

                if let preview = viewModel.schedulePreview, !preview.runs.isEmpty {
                    Section(FabushiWorkflowsStrings.text("wf.cron.previewSection", locale: locale)) {
                        ForEach(preview.runs) { point in
                            HStack(spacing: 8) {
                                Image(systemName: "clock.fill")
                                    .foregroundStyle(theme.accentColor)
                                    .accessibilityHidden(true)
                                Text(point.rfc3339)
                                    .fabushiFont(.monospacedCaption)
                                    .foregroundStyle(theme.textPrimary)
                                Spacer(minLength: 4)
                                Text(point.timezone)
                                    .fabushiFont(.caption2)
                                    .foregroundStyle(theme.textSecondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(FabushiWorkflowsStrings.text("wf.cron.editorTitle", locale: locale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(FabushiWorkflowsStrings.text("wf.action.cancel", locale: locale)) {
                        onDismiss()
                    }
                    .fabushiMinimumTouchTarget()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(FabushiWorkflowsStrings.text("wf.action.save", locale: locale)) {
                        Task { @MainActor in
                            let policy: FabushiWorkflowMisfirePolicy = misfireWake
                                ? .runOnceOnWake(misfireGraceSecs: nil)
                                : .skip
                            if let wfId = editingWorkflowId {
                                let updated = await viewModel.updateWorkflow(
                                    workflowId: wfId,
                                    scheduleCron: expression,
                                    timezone: timezone,
                                    misfirePolicy: policy
                                )
                                if updated != nil {
                                    onDismiss()
                                }
                            } else {
                                let created = await viewModel.createCronJob(
                                    name: name,
                                    schedule: expression,
                                    timezone: timezone,
                                    executionMode: .zeroTokenScript,
                                    interpreter: "sh",
                                    inlineScript: inlineScript,
                                    misfirePolicy: policy,
                                    enabled: true
                                )
                                if created != nil {
                                    onDismiss()
                                }
                            }
                        }
                    }
                    .disabled(
                        viewModel.isSubmitting
                            || expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || (editingWorkflowId == nil && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    )
                    .fabushiMinimumTouchTarget()
                    .accessibilityIdentifier("fabushi.v271.workflows.cron.saveButton")
                }
            }
            .onAppear {
                syncFieldsFromExpression(expression)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.workflows.cron.editorSheet")
    }

    @ViewBuilder
    private func cronFieldCell(title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .fabushiFont(.caption2)
                .foregroundStyle(theme.textSecondary)
            TextField("*", text: text)
                .fabushiFont(.monospacedCaption)
                .multilineTextAlignment(.center)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onChange(of: text.wrappedValue) { _, _ in
                    rebuildExpressionFromFields()
                }
        }
    }

    private func applyExpression(_ expr: String) {
        expression = expr
        syncFieldsFromExpression(expr)
        Task { @MainActor in
            _ = await viewModel.previewSchedule(expression: expr, timezone: timezone, count: 5)
        }
    }

    private func syncFieldsFromExpression(_ raw: String) {
        let parts = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 5 else { return }
        if fieldMin != parts[0] { fieldMin = parts[0] }
        if fieldHour != parts[1] { fieldHour = parts[1] }
        if fieldDom != parts[2] { fieldDom = parts[2] }
        if fieldMonth != parts[3] { fieldMonth = parts[3] }
        if fieldDow != parts[4] { fieldDow = parts[4] }
    }

    private func rebuildExpressionFromFields() {
        let parts = [fieldMin, fieldHour, fieldDom, fieldMonth, fieldDow]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.allSatisfy({ !$0.isEmpty }) else { return }
        let joined = parts.joined(separator: " ")
        if joined != expression {
            expression = joined
        }
    }
}
