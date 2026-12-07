import Foundation
import Observation

@MainActor
@Observable
public final class FabushiWorkflowsViewModel {
    @ObservationIgnored public let coordinator: FabushiCoordinator
    @ObservationIgnored public let router: ShellNavigationRouter
    @ObservationIgnored public let cleanupHub: FabushiAgentStudioLogoutCleanupHub
    @ObservationIgnored private let taskBag = FabushiCancellableTaskBag()
    @ObservationIgnored private let cleanupRegistrationId: String
    @ObservationIgnored nonisolated(unsafe) private var eventStreamTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var activeRunPollTask: Task<Void, Never>?

    public private(set) var lastObservedGeneration: UInt64
    public private(set) var lastObservedAccountId: String?

    public var selectedTab: FabushiWorkflowsStudioTab = .workflows
    public var searchQuery: String = ""
    public var modeFilter: FabushiWorkflowModeFilter = .all

    public var isLoading: Bool = false
    public var isSubmitting: Bool = false
    public var workflows: [FabushiWorkflowRecordDTO] = []
    public var selectedWorkflow: FabushiWorkflowRecordDTO?
    public var runs: [FabushiWorkflowRunDTO] = []
    public var activeRun: FabushiWorkflowRunDTO?
    public var cronJobs: [FabushiCronJobDTO] = []
    public var schedulePreview: FabushiSchedulePreviewDTO?
    public var validationReport: FabushiWorkflowValidationReportDTO?
    public var lastErrorMessage: String?
    public var lastNoticeMessage: String?

    public var filteredWorkflows: [FabushiWorkflowRecordDTO] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return workflows.filter { wf in
            switch modeFilter {
            case .all:
                break
            case .zeroToken:
                if !wf.mode.isZeroToken { return false }
            case .hybrid:
                if wf.mode.isZeroToken { return false }
            }
            if query.isEmpty { return true }
            return wf.name.lowercased().contains(query)
                || wf.description.lowercased().contains(query)
                || wf.workflowId.lowercased().contains(query)
                || (wf.schedule?.summaryExpression.lowercased().contains(query) ?? false)
        }
    }

    public var pendingCheckpointRuns: [FabushiWorkflowRunDTO] {
        var seen = Set<String>()
        var result: [FabushiWorkflowRunDTO] = []
        if let active = activeRun, active.status.needsHumanAttention {
            seen.insert(active.runId)
            result.append(active)
        }
        for run in runs where run.status.needsHumanAttention && !seen.contains(run.runId) {
            seen.insert(run.runId)
            result.append(run)
        }
        return result
    }

    public init(
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        cleanupHub: FabushiAgentStudioLogoutCleanupHub = FabushiAgentStudioLogoutCleanupHub(),
        initialWorkflowId: String? = nil
    ) {
        self.coordinator = coordinator
        self.router = router
        self.cleanupHub = cleanupHub
        self.lastObservedGeneration = coordinator.accountScopeGeneration
        self.lastObservedAccountId = coordinator.activeAccountId
        self.cleanupRegistrationId = "workflows.\(UUID().uuidString)"
        if let wfId = initialWorkflowId?.trimmingCharacters(in: .whitespacesAndNewlines), !wfId.isEmpty {
            self.selectedWorkflow = FabushiWorkflowRecordDTO(workflowId: wfId, name: wfId)
        }

        cleanupHub.registerResetHandler(id: cleanupRegistrationId) { [weak self] reason in
            self?.resetOnLogout(reason: reason)
        }
    }

    deinit {
        eventStreamTask?.cancel()
        activeRunPollTask?.cancel()
        taskBag.cancelAll()
    }

    // MARK: - Account Scope Fencing & Logout Reset

    public func syncAccountScopeIfNeeded() {
        let currentGen = coordinator.accountScopeGeneration
        let currentAcct = coordinator.activeAccountId
        if currentGen != lastObservedGeneration || currentAcct != lastObservedAccountId {
            lastObservedGeneration = currentGen
            lastObservedAccountId = currentAcct
            resetOnLogout(reason: .generationAdvance(currentGen))
        }
    }

    public func resetOnLogout(reason: FabushiAgentStudioLogoutCleanupHub.ResetReason) {
        stopEventObservation()
        stopRunPolling()
        taskBag.cancelAll()
        isLoading = false
        isSubmitting = false
        workflows = []
        selectedWorkflow = nil
        runs = []
        activeRun = nil
        cronJobs = []
        schedulePreview = nil
        validationReport = nil
        searchQuery = ""
        modeFilter = .all
        lastErrorMessage = nil
        lastNoticeMessage = nil
        lastObservedGeneration = coordinator.accountScopeGeneration
        lastObservedAccountId = coordinator.activeAccountId
    }

    // MARK: - Live Event Observation (`workflowRunUpdated`) & Run Polling

    public func startEventObservation() {
        guard coordinator.isStarted else { return }
        eventStreamTask?.cancel()
        let stream = coordinator.host.makeEventStream()
        eventStreamTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                self.handleDomainEvent(event)
            }
        }
    }

    public func stopEventObservation() {
        eventStreamTask?.cancel()
        eventStreamTask = nil
    }

    public func handleDomainEvent(_ event: FabushiDomainEvent) {
        guard event.generation >= coordinator.accountScopeGeneration else { return }
        guard case .workflowRunUpdated(let runId, let workflowId, let statusRaw, _) = event.kind else {
            return
        }
        guard !runId.isEmpty else { return }

        if let data = event.rawPayloadJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(FabushiWorkflowRunDTO.self, from: data)
        {
            upsertRun(decoded)
            return
        }

        let parsedStatus = FabushiWorkflowRunStatus(rawValue: statusRaw) ?? .running
        let synthetic = FabushiWorkflowRunDTO(
            runId: runId,
            workflowId: workflowId,
            status: parsedStatus,
            startedAtMs: event.timestampMs
        )
        upsertRun(synthetic)
    }

    public func startRunPolling(runId: String, intervalSeconds: TimeInterval = 2.5) {
        stopRunPolling()
        let trimmed = runId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, coordinator.isStarted else { return }
        let clampedInterval = max(0.5, min(intervalSeconds, 30.0))
        activeRunPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(clampedInterval * 1_000_000_000))
                guard !Task.isCancelled, let self, self.coordinator.isStarted else { break }
                guard let latest = await self.refreshRun(runId: trimmed) else { break }
                if latest.status.isTerminal || latest.status.needsHumanAttention {
                    break
                }
            }
        }
    }

    public func stopRunPolling() {
        activeRunPollTask?.cancel()
        activeRunPollTask = nil
    }

    // MARK: - Refresh All

    public func loadAll(initialWorkflowId: String? = nil) async {
        syncAccountScopeIfNeeded()
        guard coordinator.isStarted else { return }
        isLoading = true
        defer { isLoading = false }

        await loadWorkflows()
        await loadCronJobs()

        let targetId = initialWorkflowId?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? selectedWorkflow?.workflowId
            ?? workflows.first?.workflowId
        if let targetId, !targetId.isEmpty {
            await loadWorkflowDetail(workflowId: targetId)
        }
    }

    // MARK: - Workflow CRUD (`workflows.{list,get,create,update,delete,pause,resumeSchedule}`)

    private struct ListWorkflowsParams: Encodable, Sendable {
        let botId: String?
        let enabledOnly: Bool?

        enum CodingKeys: String, CodingKey {
            case botId = "bot_id"
            case enabledOnly = "enabled_only"
        }
    }

    private struct WorkflowIdParams: Encodable, Sendable {
        let workflowId: String

        enum CodingKeys: String, CodingKey {
            case workflowId = "workflow_id"
        }
    }

    private struct CreateQuickScriptParams: Encodable, Sendable {
        let workflowId: String?
        let name: String
        let description: String
        let mode: String
        let interpreter: String
        let inlineScript: String
        let scheduleCron: String?
        let timezone: String?
        let misfirePolicy: String
        let enabled: Bool

        enum CodingKeys: String, CodingKey {
            case workflowId = "workflow_id"
            case name
            case description
            case mode
            case interpreter
            case inlineScript = "inline_script"
            case scheduleCron = "schedule_cron"
            case timezone
            case misfirePolicy = "misfire_policy"
            case enabled
        }
    }

    private struct CreateDefinitionParams: Encodable, Sendable {
        let mode: String
        let workflow: FabushiWorkflowDefinition
        let schedule: FabushiWorkflowScheduleSpec?
        let misfirePolicy: String
        let enabled: Bool

        enum CodingKeys: String, CodingKey {
            case mode
            case workflow
            case schedule
            case misfirePolicy = "misfire_policy"
            case enabled
        }
    }

    private struct UpdateWorkflowParams: Encodable, Sendable {
        let workflowId: String
        let name: String?
        let description: String?
        let scheduleCron: String?
        let timezone: String?
        let misfirePolicy: String?
        let enabled: Bool?

        enum CodingKeys: String, CodingKey {
            case workflowId = "workflow_id"
            case name
            case description
            case scheduleCron = "schedule_cron"
            case timezone
            case misfirePolicy = "misfire_policy"
            case enabled
        }
    }

    public func loadWorkflows(botId: String? = nil, enabledOnly: Bool? = nil) async {
        guard coordinator.isStarted else { return }
        guard case .authenticated = coordinator.authState else {
            workflows = []
            return
        }
        do {
            let response: FabushiWorkflowListResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("list"),
                params: ListWorkflowsParams(botId: botId, enabledOnly: enabledOnly)
            )
            workflows = response.workflows
        } catch {
            handleError(error, silentOffline: true)
        }
    }

    @discardableResult
    public func loadWorkflowDetail(workflowId: String) async -> FabushiWorkflowRecordDTO? {
        guard coordinator.isStarted else { return nil }
        let trimmed = workflowId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let record: FabushiWorkflowRecordDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("get"),
                params: WorkflowIdParams(workflowId: trimmed)
            )
            selectedWorkflow = record
            if let idx = workflows.firstIndex(where: { $0.workflowId == record.workflowId }) {
                workflows[idx] = record
            }
            if !record.runs.isEmpty {
                for run in record.runs {
                    upsertRun(run)
                }
            }
            return record
        } catch {
            handleError(error, silentOffline: true)
            return nil
        }
    }

    @discardableResult
    public func createQuickScriptWorkflow(
        workflowId: String? = nil,
        name: String,
        description: String = "",
        interpreter: String = "sh",
        inlineScript: String,
        scheduleCron: String? = nil,
        timezone: String? = nil,
        misfirePolicy: FabushiWorkflowMisfirePolicy = .runOnceOnWake(misfireGraceSecs: nil),
        enabled: Bool = true
    ) async -> FabushiWorkflowRecordDTO? {
        guard coordinator.isStarted else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedScript = inlineScript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedScript.isEmpty else {
            lastErrorMessage = "Workflow name and script cannot be empty."
            return nil
        }
        isSubmitting = true
        defer { isSubmitting = false }
        let cleanSchedule = scheduleCron?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTz = timezone?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let created: FabushiWorkflowRecordDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("create"),
                params: CreateQuickScriptParams(
                    workflowId: workflowId,
                    name: trimmedName,
                    description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                    mode: FabushiWorkflowExecutionMode.zeroTokenScript.rawValue,
                    interpreter: interpreter,
                    inlineScript: trimmedScript,
                    scheduleCron: (cleanSchedule?.isEmpty == false) ? cleanSchedule : nil,
                    timezone: (cleanTz?.isEmpty == false) ? cleanTz : nil,
                    misfirePolicy: misfirePolicy.wirePolicyString,
                    enabled: enabled
                )
            )
            workflows.removeAll { $0.workflowId == created.workflowId }
            workflows.insert(created, at: 0)
            selectedWorkflow = created
            lastErrorMessage = nil
            return created
        } catch {
            handleError(error)
            return nil
        }
    }

    @discardableResult
    public func createWorkflow(
        definition: FabushiWorkflowDefinition,
        mode: FabushiWorkflowExecutionMode = .zeroTokenWorkflow,
        schedule: FabushiWorkflowScheduleSpec? = nil,
        misfirePolicy: FabushiWorkflowMisfirePolicy = .runOnceOnWake(misfireGraceSecs: nil),
        enabled: Bool = true
    ) async -> FabushiWorkflowRecordDTO? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let created: FabushiWorkflowRecordDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("create"),
                params: CreateDefinitionParams(
                    mode: mode.rawValue,
                    workflow: definition,
                    schedule: schedule,
                    misfirePolicy: misfirePolicy.wirePolicyString,
                    enabled: enabled
                )
            )
            workflows.removeAll { $0.workflowId == created.workflowId }
            workflows.insert(created, at: 0)
            selectedWorkflow = created
            lastErrorMessage = nil
            return created
        } catch {
            handleError(error)
            return nil
        }
    }

    @discardableResult
    public func updateWorkflow(
        workflowId: String,
        name: String? = nil,
        description: String? = nil,
        scheduleCron: String? = nil,
        timezone: String? = nil,
        misfirePolicy: FabushiWorkflowMisfirePolicy? = nil,
        enabled: Bool? = nil
    ) async -> FabushiWorkflowRecordDTO? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let updated: FabushiWorkflowRecordDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("update"),
                params: UpdateWorkflowParams(
                    workflowId: workflowId,
                    name: name,
                    description: description,
                    scheduleCron: scheduleCron,
                    timezone: timezone,
                    misfirePolicy: misfirePolicy?.wirePolicyString,
                    enabled: enabled
                )
            )
            if let idx = workflows.firstIndex(where: { $0.workflowId == updated.workflowId }) {
                workflows[idx] = updated
            }
            if selectedWorkflow?.workflowId == updated.workflowId {
                selectedWorkflow = updated
            }
            lastErrorMessage = nil
            return updated
        } catch {
            handleError(error)
            return nil
        }
    }

    @discardableResult
    public func toggleWorkflowEnabled(_ workflow: FabushiWorkflowRecordDTO) async -> FabushiWorkflowRecordDTO? {
        guard coordinator.isStarted else { return nil }
        let action = workflow.enabled ? "pause" : "resumeSchedule"
        do {
            let updated: FabushiWorkflowRecordDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method(action),
                params: WorkflowIdParams(workflowId: workflow.workflowId)
            )
            if let idx = workflows.firstIndex(where: { $0.workflowId == updated.workflowId }) {
                workflows[idx] = updated
            }
            if selectedWorkflow?.workflowId == updated.workflowId {
                selectedWorkflow = updated
            }
            return updated
        } catch {
            handleError(error)
            return nil
        }
    }

    @discardableResult
    public func deleteWorkflow(workflowId: String) async -> Bool {
        guard coordinator.isStarted else { return false }
        do {
            let res: FabushiWorkflowDeleteResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("delete"),
                params: WorkflowIdParams(workflowId: workflowId)
            )
            if res.deleted {
                workflows.removeAll { $0.workflowId == workflowId }
                if selectedWorkflow?.workflowId == workflowId {
                    selectedWorkflow = workflows.first
                }
            }
            return res.deleted
        } catch {
            handleError(error)
            return false
        }
    }

    // MARK: - Durable Execution, Runs & HumanCheckpoint Resume (`workflows.{run,listRuns,getRun,cancelRun,resumeRun}`)

    private struct TriggerRunParams: Encodable, Sendable {
        let workflowId: String
        let dryRun: Bool
        let inputs: FabushiJSONValue?
        let strictZeroToken: Bool
        let surface: String

        enum CodingKeys: String, CodingKey {
            case workflowId = "workflow_id"
            case dryRun = "dry_run"
            case inputs
            case strictZeroToken = "strict_zero_token"
            case surface
        }
    }

    private struct ListRunsParams: Encodable, Sendable {
        let workflowId: String
        let limit: Int

        enum CodingKeys: String, CodingKey {
            case workflowId = "workflow_id"
            case limit
        }
    }

    private struct RunIdParams: Encodable, Sendable {
        let runId: String

        enum CodingKeys: String, CodingKey {
            case runId = "run_id"
        }
    }

    private struct CancelRunParams: Encodable, Sendable {
        let runId: String
        let reason: String?

        enum CodingKeys: String, CodingKey {
            case runId = "run_id"
            case reason
        }
    }

    private struct ResumeRunParams: Encodable, Sendable {
        let runId: String
        let workflowId: String?
        let action: String
        let payload: FabushiJSONValue?
        let reason: String?
        let resumeStepIndex: Int?

        enum CodingKeys: String, CodingKey {
            case runId = "run_id"
            case workflowId = "workflow_id"
            case action
            case payload
            case reason
            case resumeStepIndex = "resume_step_index"
        }
    }

    @discardableResult
    public func triggerRun(
        workflowId: String,
        dryRun: Bool = false,
        inputs: FabushiJSONValue? = nil,
        strictZeroToken: Bool = false,
        autoPollWhenRunning: Bool = true
    ) async -> FabushiWorkflowRunDTO? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let report: FabushiWorkflowRunDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("run"),
                params: TriggerRunParams(
                    workflowId: workflowId,
                    dryRun: dryRun,
                    inputs: inputs,
                    strictZeroToken: strictZeroToken,
                    surface: "mobile"
                )
            )
            upsertRun(report)
            activeRun = report
            if autoPollWhenRunning && report.status == .running {
                startRunPolling(runId: report.runId)
            }
            lastErrorMessage = nil
            return report
        } catch {
            handleError(error)
            return nil
        }
    }

    public func loadRuns(workflowId: String, limit: Int = 20) async {
        guard coordinator.isStarted else { return }
        do {
            let response: FabushiWorkflowRunsListResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("listRuns"),
                params: ListRunsParams(workflowId: workflowId, limit: limit)
            )
            for run in response.runs {
                upsertRun(run)
            }
        } catch {
            handleError(error, silentOffline: true)
        }
    }

    @discardableResult
    public func refreshRun(runId: String) async -> FabushiWorkflowRunDTO? {
        guard coordinator.isStarted else { return nil }
        do {
            let run: FabushiWorkflowRunDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("getRun"),
                params: RunIdParams(runId: runId)
            )
            upsertRun(run)
            if activeRun?.runId == run.runId {
                activeRun = run
            }
            return run
        } catch {
            handleError(error, silentOffline: true)
            return nil
        }
    }

    @discardableResult
    public func cancelRun(runId: String, reason: String? = nil) async -> FabushiWorkflowRunDTO? {
        guard coordinator.isStarted else { return nil }
        stopRunPolling()
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let updated: FabushiWorkflowRunDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("cancelRun"),
                params: CancelRunParams(runId: runId, reason: reason)
            )
            upsertRun(updated)
            if activeRun?.runId == updated.runId {
                activeRun = updated
            }
            return updated
        } catch {
            handleError(error)
            return nil
        }
    }

    @discardableResult
    public func resumeRun(
        runId: String,
        workflowId: String? = nil,
        decision: FabushiWorkflowResumeDecision,
        locale: FabushiLocale = .en
    ) async -> FabushiWorkflowRunDTO? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        defer { isSubmitting = false }

        let payload: FabushiJSONValue?
        let reason: String?
        let stepIndex: Int?
        switch decision {
        case .approve(let p):
            payload = p
            reason = nil
            stepIndex = nil
        case .reject(let r):
            payload = nil
            reason = r
            stepIndex = nil
        case .takeoverCompleted(let p, let idx):
            payload = p
            reason = nil
            stepIndex = idx
        case .eventReceived(let p):
            payload = p
            reason = nil
            stepIndex = nil
        case .sleepElapsed:
            payload = nil
            reason = nil
            stepIndex = nil
        }

        do {
            let report: FabushiWorkflowRunDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("resumeRun"),
                params: ResumeRunParams(
                    runId: runId,
                    workflowId: workflowId,
                    action: decision.actionTag,
                    payload: payload,
                    reason: reason,
                    resumeStepIndex: stepIndex
                )
            )
            upsertRun(report)
            activeRun = report
            lastErrorMessage = nil
            router.toastController.showNonChatToast(
                FabushiWorkflowsStrings.text("wf.checkpoint.resumedToast", locale: locale),
                isError: false
            )
            return report
        } catch {
            handleError(error)
            return nil
        }
    }

    // MARK: - Schedule Preview & Validation (`workflows.previewSchedule`, `workflows.validate`)

    private struct PreviewScheduleParams: Encodable, Sendable {
        let expression: String
        let timezone: String?
        let count: Int
    }

    @discardableResult
    public func previewSchedule(
        expression: String,
        timezone: String? = "UTC",
        count: Int = 5
    ) async -> FabushiSchedulePreviewDTO? {
        guard coordinator.isStarted else { return nil }
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastErrorMessage = "Cron expression cannot be empty."
            schedulePreview = nil
            return nil
        }
        let cleanTz = timezone?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let preview: FabushiSchedulePreviewDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("previewSchedule"),
                params: PreviewScheduleParams(
                    expression: trimmed,
                    timezone: (cleanTz?.isEmpty == false) ? cleanTz : nil,
                    count: max(1, min(count, 50))
                )
            )
            schedulePreview = preview
            lastErrorMessage = nil
            return preview
        } catch {
            schedulePreview = nil
            handleError(error)
            return nil
        }
    }

    @discardableResult
    public func validateWorkflow(payload: FabushiJSONValue) async -> FabushiWorkflowValidationReportDTO? {
        guard coordinator.isStarted else { return nil }
        do {
            let report: FabushiWorkflowValidationReportDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("validate"),
                params: payload
            )
            validationReport = report
            return report
        } catch {
            handleError(error)
            return nil
        }
    }

    // MARK: - Unified Cron Scheduler (`workflows.{listCron,createCron,toggleCron,deleteCron,cronRun}`)

    private struct ListCronParams: Encodable, Sendable {
        let botId: String?

        enum CodingKeys: String, CodingKey {
            case botId = "bot_id"
        }
    }

    private struct CreateCronParams: Encodable, Sendable {
        let jobId: String?
        let name: String
        let schedule: String
        let timezone: String?
        let executionMode: String
        let interpreter: String?
        let inlineScript: String?
        let prompt: String?
        let misfirePolicy: String
        let enabled: Bool

        enum CodingKeys: String, CodingKey {
            case jobId = "job_id"
            case name
            case schedule
            case timezone
            case executionMode = "execution_mode"
            case interpreter
            case inlineScript = "inline_script"
            case prompt
            case misfirePolicy = "misfire_policy"
            case enabled
        }
    }

    private struct ToggleCronParams: Encodable, Sendable {
        let jobId: String
        let enabled: Bool

        enum CodingKeys: String, CodingKey {
            case jobId = "job_id"
            case enabled
        }
    }

    private struct CronIdParams: Encodable, Sendable {
        let jobId: String

        enum CodingKeys: String, CodingKey {
            case jobId = "job_id"
        }
    }

    public func loadCronJobs(botId: String? = nil) async {
        guard coordinator.isStarted else { return }
        guard case .authenticated = coordinator.authState else {
            cronJobs = []
            return
        }
        do {
            let response: FabushiCronListResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("listCron"),
                params: ListCronParams(botId: botId)
            )
            cronJobs = response.jobs
        } catch {
            handleError(error, silentOffline: true)
        }
    }

    @discardableResult
    public func createCronJob(
        jobId: String? = nil,
        name: String,
        schedule: String,
        timezone: String? = "UTC",
        executionMode: FabushiWorkflowExecutionMode = .zeroTokenScript,
        interpreter: String? = "sh",
        inlineScript: String? = nil,
        prompt: String? = nil,
        misfirePolicy: FabushiWorkflowMisfirePolicy = .runOnceOnWake(misfireGraceSecs: nil),
        enabled: Bool = true
    ) async -> FabushiCronJobDTO? {
        guard coordinator.isStarted else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSchedule = schedule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedSchedule.isEmpty else {
            lastErrorMessage = "Cron schedule name and 5-field expression are required."
            return nil
        }
        isSubmitting = true
        defer { isSubmitting = false }
        let cleanTz = timezone?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanScript = inlineScript?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let created: FabushiCronJobDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("createCron"),
                params: CreateCronParams(
                    jobId: jobId,
                    name: trimmedName,
                    schedule: trimmedSchedule,
                    timezone: (cleanTz?.isEmpty == false) ? cleanTz : nil,
                    executionMode: executionMode.rawValue,
                    interpreter: (cleanScript?.isEmpty == false) ? interpreter : nil,
                    inlineScript: (cleanScript?.isEmpty == false) ? cleanScript : nil,
                    prompt: (cleanPrompt?.isEmpty == false) ? cleanPrompt : nil,
                    misfirePolicy: misfirePolicy.wirePolicyString,
                    enabled: enabled
                )
            )
            cronJobs.removeAll { $0.jobId == created.jobId }
            cronJobs.insert(created, at: 0)
            lastErrorMessage = nil
            return created
        } catch {
            handleError(error)
            return nil
        }
    }

    @discardableResult
    public func toggleCronJob(_ job: FabushiCronJobDTO, enabled: Bool? = nil) async -> FabushiCronJobDTO? {
        guard coordinator.isStarted else { return nil }
        let nextState = enabled ?? !job.enabled
        do {
            let updated: FabushiCronJobDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("toggleCron"),
                params: ToggleCronParams(jobId: job.jobId, enabled: nextState)
            )
            if let idx = cronJobs.firstIndex(where: { $0.jobId == updated.jobId }) {
                cronJobs[idx] = updated
            }
            return updated
        } catch {
            handleError(error)
            return nil
        }
    }

    @discardableResult
    public func deleteCronJob(jobId: String) async -> Bool {
        guard coordinator.isStarted else { return false }
        do {
            let res: FabushiWorkflowDeleteResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("deleteCron"),
                params: CronIdParams(jobId: jobId)
            )
            if res.deleted {
                cronJobs.removeAll { $0.jobId == jobId }
            }
            return res.deleted
        } catch {
            handleError(error)
            return false
        }
    }

    @discardableResult
    public func runCronJob(jobId: String) async -> FabushiJSONValue? {
        guard coordinator.isStarted else { return nil }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result: FabushiJSONValue = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.workflows.method("cronRun"),
                params: CronIdParams(jobId: jobId)
            )
            await loadCronJobs()
            return result
        } catch {
            handleError(error)
            return nil
        }
    }

    // MARK: - Internal Helpers

    private func upsertRun(_ run: FabushiWorkflowRunDTO) {
        if let idx = runs.firstIndex(where: { $0.runId == run.runId }) {
            runs[idx] = run
        } else {
            runs.insert(run, at: 0)
        }
        runs.sort { $0.startedAtMs > $1.startedAtMs }
        if activeRun?.runId == run.runId {
            activeRun = run
        }
    }

    private func handleError(_ error: Error, silentOffline: Bool = false) {
        if let coordError = error as? FabushiCoordinatorError,
           case .staleGeneration = coordError
        {
            return
        }
        if let hostError = error as? FabushiHostError {
            if hostError.isCancelled { return }
            if case .staleGeneration = hostError { return }
            if silentOffline {
                if case .networkError = hostError { return }
                if case .unauthorized = hostError { return }
            }
        }
        lastErrorMessage = error.localizedDescription
    }
}
