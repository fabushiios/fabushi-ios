import Foundation
import os
import XCTest
@testable import Fabushi

@MainActor
final class FabushiWorkflowsAndMcpGatewayTests: XCTestCase, @unchecked Sendable {
    private func makeTempDir(_ suffix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fabushi_v271_wf_mcp_\(suffix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedKeychain(_ suffix: String) -> FabushiKeychainStore {
        FabushiKeychainStore(
            service: "com.ombhrum.fabushi.tests.v271.wfmcp.\(suffix).\(UUID().uuidString)",
            account: "v271-wfmcp-\(suffix)"
        )
    }

    private func makeRouter() -> ShellNavigationRouter {
        ShellNavigationRouter(toastController: FabushiToastController(autoDismissEnabled: false))
    }

    // MARK: - 1. DTO Codable Round-Trips (4 Node Types + All 11 Zero-Token RunOps + HumanCheckpoint + Cron)

    func testWorkflowModelsCodableRoundTripFourNodeTypesAndAllZeroTokenRunOps() throws {
        let ops: [FabushiWorkflowRunOp] = [
            .toolCall(toolName: "github_list_issues", args: .object(["state": .string("open")]), outputKey: "issues"),
            .httpFetch(method: "GET", url: "https://api.example.com/status", headers: ["Accept": "application/json"], body: nil, outputKey: "status"),
            .transform(value: .object(["ok": .bool(true)]), outputKey: "summary"),
            .kvGet(key: "cursor", defaultValue: .int(0), outputKey: "last_cursor"),
            .kvSet(key: "cursor", value: .int(42)),
            .kvDedupe(itemsExpr: "${issues}", idPath: "id", stateKey: "seen_issues", maxSeen: 500, outputKey: "new_issues"),
            .forEach(itemsExpr: "${new_issues}", body: [.sleep(durationMs: 250)], outputKey: "loop_out"),
            .browserScript(
                app: .object(["slug": .string("portal_check")]),
                params: ["region": "us"],
                route: .mobileWebview,
                hasHttpFallback: true,
                sessionNamespace: "wf:portal",
                autoCheckpointOnProtectedPage: true,
                outputKey: "browser"
            ),
            .sleep(durationMs: 1_000),
            .shellScript(
                program: "sh",
                args: ["-c", "echo ok"],
                interpreter: "sh",
                inlineScript: "echo ok",
                cwd: nil,
                env: ["MODE": "zero_token"],
                timeoutSecs: 30,
                allowWorkspaceWrite: false,
                outputKey: "script_out"
            ),
            .waitEvent(eventKey: "webhook_ack"),
        ]

        let definition = WorkflowDefinition(
            workflowId: "wf_all_primitives",
            name: "All Primitives Durable Flow",
            version: 1,
            description: "Covers trigger, run, ai_step, and approval nodes",
            nodes: [
                FabushiWorkflowNode(id: "n_trig", title: "Cron Trigger", kind: .trigger(source: "schedule")),
                FabushiWorkflowNode(id: "n_run", title: "Zero-Token Ops", kind: .run(ops: ops, maxLoopItems: 128), dependsOn: ["n_trig"]),
                FabushiWorkflowNode(id: "n_ai", title: "Summarize", kind: .aiStep(promptTemplate: "Summarize {{summary}}", model: "gpt-4o-mini", maxTokens: 256), dependsOn: ["n_run"]),
                FabushiWorkflowNode(id: "n_gate", title: "Confirm", kind: .approval(reasonTemplate: "Approve release"), dependsOn: ["n_ai"], onError: .pauseForHuman),
            ],
            selfHeal: FabushiWorkflowSelfHealPolicy(enabled: true, requireApproval: true, maxAttempts: 2)
        )

        let encoded = try JSONEncoder().encode(definition)
        let decoded = try JSONDecoder().decode(WorkflowDefinition.self, from: encoded)
        XCTAssertEqual(decoded, definition)
        XCTAssertEqual(decoded.nodes.count, 4)
        XCTAssertFalse(decoded.isZeroToken)

        if case .run(let decodedOps, let maxLoop) = decoded.nodes[1].kind {
            XCTAssertEqual(decodedOps.count, 11)
            XCTAssertEqual(maxLoop, 128)
            XCTAssertEqual(
                Set(decodedOps.map(\.opName)),
                Set([
                    "tool_call", "http_fetch", "transform", "kv_get", "kv_set",
                    "kv_dedupe", "for_each", "browser_script", "sleep", "shell_script", "wait_event",
                ])
            )
        } else {
            XCTFail("Expected .run node at index 1")
        }

        let checkpoint = HumanCheckpoint(
            runId: "run_cp_1",
            nodeId: "n_browser",
            reason: "Complete MFA check",
            pageUrl: "https://portal.example.com/login",
            checkpointKind: "login_wall",
            stepIndex: 3
        )
        let cpData = try JSONEncoder().encode(checkpoint)
        let cpDecoded = try JSONDecoder().decode(TakeoverRequest.self, from: cpData)
        XCTAssertEqual(cpDecoded, checkpoint)
    }

    // MARK: - 2. FabushiWorkflowsViewModel CRUD, Run, HumanCheckpoint Resume, Cron & Logout Cleanup via Loopback

    func testWorkflowsViewModelCrudRunHumanCheckpointResumeCronAndLogoutCleanup() async throws {
        struct ServerState: Sendable {
            var workflows: [String: String] = [:]
            var cronJobs: [String: Bool] = [:]
            var previewHits: Int = 0
            var resumeActions: [String] = []
        }
        let state = OSAllocatedUnfairLock<ServerState>(initialState: ServerState())

        let server = try M2bLoopbackHTTPTestServer { req in
            if req.method == "POST", req.path == "/api/v1/fabushi/workflows" {
                state.withLock { $0.workflows["wf_ios_1"] = "Monthly Report" }
                return .json(
                    201,
                    """
                    {
                      "workflow_id": "wf_ios_1",
                      "name": "Monthly Report",
                      "description": "Zero-token monthly script",
                      "mode": "zero_token_script",
                      "schedule": { "kind": "cron", "expression": "0 9 1 * *", "timezone": "Asia/Shanghai" },
                      "misfire_policy": { "kind": "run_once_on_wake" },
                      "enabled": true,
                      "version": 1,
                      "created_at_ms": 1765000000000,
                      "updated_at_ms": 1765000000000,
                      "next_run_formatted": "2026-01-01T09:00:00+08:00",
                      "runtime": "fabushi_internal"
                    }
                    """
                )
            }
            if req.method == "GET", req.path == "/api/v1/fabushi/workflows" {
                let items = state.withLock { st -> String in
                    if let name = st.workflows["wf_ios_1"] {
                        return """
                        {
                          "workflow_id": "wf_ios_1",
                          "name": "\(name)",
                          "description": "Zero-token monthly script",
                          "mode": "zero_token_script",
                          "schedule": { "kind": "cron", "expression": "0 9 1 * *", "timezone": "Asia/Shanghai" },
                          "enabled": true,
                          "version": 1,
                          "created_at_ms": 1765000000000,
                          "updated_at_ms": 1765000000000,
                          "runtime": "fabushi_internal"
                        }
                        """
                    }
                    return ""
                }
                let arr = items.isEmpty ? "[]" : "[\(items)]"
                return .json(200, "{\"workflows\":\(arr),\"total\":\(items.isEmpty ? 0 : 1),\"runtime\":\"fabushi_internal\"}")
            }
            if req.method == "GET", req.path == "/api/v1/fabushi/workflows/wf_ios_1" {
                let name = state.withLock { $0.workflows["wf_ios_1"] ?? "Monthly Report" }
                return .json(
                    200,
                    """
                    {
                      "workflow_id": "wf_ios_1",
                      "name": "\(name)",
                      "description": "Zero-token monthly script",
                      "mode": "zero_token_script",
                      "enabled": true,
                      "version": 2,
                      "created_at_ms": 1765000000000,
                      "updated_at_ms": 1765000001000,
                      "runtime": "fabushi_internal",
                      "runs": [],
                      "next_runs": [
                        { "timestamp_ms": 1767229200000, "rfc3339": "2026-01-01T09:00:00+08:00", "timezone": "Asia/Shanghai" }
                      ]
                    }
                    """
                )
            }
            if req.method == "PUT", req.path == "/api/v1/fabushi/workflows/wf_ios_1" {
                state.withLock { $0.workflows["wf_ios_1"] = "Monthly Report v2" }
                return .json(
                    200,
                    """
                    {
                      "workflow_id": "wf_ios_1",
                      "name": "Monthly Report v2",
                      "mode": "zero_token_script",
                      "enabled": true,
                      "version": 2,
                      "created_at_ms": 1765000000000,
                      "updated_at_ms": 1765000002000,
                      "runtime": "fabushi_internal"
                    }
                    """
                )
            }
            if req.method == "POST", req.path == "/api/v1/fabushi/workflows/wf_ios_1/pause" {
                return .json(
                    200,
                    #"{"workflow_id":"wf_ios_1","name":"Monthly Report v2","mode":"zero_token_script","enabled":false,"version":2,"runtime":"fabushi_internal"}"#
                )
            }
            if req.method == "POST", req.path == "/api/v1/fabushi/workflows/wf_ios_1/resume" {
                return .json(
                    200,
                    #"{"workflow_id":"wf_ios_1","name":"Monthly Report v2","mode":"zero_token_script","enabled":true,"version":2,"runtime":"fabushi_internal"}"#
                )
            }
            if req.method == "DELETE", req.path == "/api/v1/fabushi/workflows/wf_ios_1" {
                state.withLock { $0.workflows.removeValue(forKey: "wf_ios_1") }
                return .json(200, #"{"deleted":true,"workflow_id":"wf_ios_1"}"#)
            }
            if req.method == "POST", req.path == "/api/v1/fabushi/workflows/wf_ios_1/run" {
                if req.bodyString.contains("takeover") {
                    return .json(
                        200,
                        """
                        {
                          "run_id": "run_tk_1",
                          "workflow_id": "wf_ios_1",
                          "runtime": "fabushi_internal",
                          "status": "paused_for_takeover",
                          "dry_run": false,
                          "trigger_source": "manual",
                          "llm_tokens_used": 0,
                          "steps_executed": 2,
                          "steps_skipped": 0,
                          "steps_replayed_from_checkpoint": 0,
                          "started_at_ms": 1765000020000,
                          "duration_ms": 22,
                          "step_outputs": {},
                          "traces": [],
                          "pending_takeover": {
                            "run_id": "run_tk_1",
                            "node_id": "browser_step",
                            "reason": "Complete portal sign-in",
                            "page_url": "https://portal.example.com/signin",
                            "checkpoint_kind": "login_wall",
                            "step_index": 2
                          }
                        }
                        """
                    )
                }
                return .json(
                    200,
                    """
                    {
                      "run_id": "run_ap_1",
                      "workflow_id": "wf_ios_1",
                      "runtime": "fabushi_internal",
                      "status": "paused_for_approval",
                      "dry_run": false,
                      "trigger_source": "manual",
                      "llm_tokens_used": 0,
                      "steps_executed": 1,
                      "steps_skipped": 0,
                      "steps_replayed_from_checkpoint": 0,
                      "started_at_ms": 1765000010000,
                      "duration_ms": 14,
                      "step_outputs": {},
                      "traces": [],
                      "pending_approval_reason": "Approve invoice filing"
                    }
                    """
                )
            }
            if req.method == "POST", req.path.hasPrefix("/api/v1/fabushi/workflows/runs/"), req.path.hasSuffix("/resume") {
                let runId = req.path
                    .replacingOccurrences(of: "/api/v1/fabushi/workflows/runs/", with: "")
                    .replacingOccurrences(of: "/resume", with: "")
                state.withLock { $0.resumeActions.append(req.bodyString) }
                let status = req.bodyString.contains("\"reject\"") ? "cancelled" : "completed"
                return .json(
                    200,
                    """
                    {
                      "run_id": "\(runId)",
                      "workflow_id": "wf_ios_1",
                      "runtime": "fabushi_internal",
                      "status": "\(status)",
                      "dry_run": false,
                      "trigger_source": "manual",
                      "llm_tokens_used": 0,
                      "steps_executed": 3,
                      "steps_skipped": 0,
                      "steps_replayed_from_checkpoint": 1,
                      "started_at_ms": 1765000010000,
                      "finished_at_ms": 1765000030000,
                      "duration_ms": 20000,
                      "step_outputs": { "receipt": { "submitted": true } },
                      "traces": []
                    }
                    """
                )
            }
            if req.method == "POST", req.path == "/api/v1/fabushi/schedules/preview" {
                state.withLock { $0.previewHits += 1 }
                return .json(
                    200,
                    """
                    {
                      "schedule": { "kind": "cron", "expression": "0 9 1 * *", "timezone": "Asia/Shanghai" },
                      "count": 3,
                      "runs": [
                        { "timestamp_ms": 1767229200000, "rfc3339": "2026-01-01T09:00:00+08:00", "timezone": "Asia/Shanghai" },
                        { "timestamp_ms": 1769907600000, "rfc3339": "2026-02-01T09:00:00+08:00", "timezone": "Asia/Shanghai" },
                        { "timestamp_ms": 1772326800000, "rfc3339": "2026-03-01T09:00:00+08:00", "timezone": "Asia/Shanghai" }
                      ]
                    }
                    """
                )
            }
            if req.method == "POST", req.path == "/api/v1/fabushi/cron" {
                state.withLock { $0.cronJobs["cron_ios_1"] = true }
                return .json(
                    201,
                    #"{"job_id":"cron_ios_1","workflow_id":"cron_ios_1","name":"Weekday Script","schedule":"0 9 * * 1-5","timezone":"Asia/Shanghai","execution_mode":"zero_token_script","runtime":"fabushi_internal","enabled":true,"version":1}"#
                )
            }
            if req.method == "GET", req.path == "/api/v1/fabushi/cron" {
                let enabled = state.withLock { $0.cronJobs["cron_ios_1"] }
                if let isOn = enabled {
                    return .json(
                        200,
                        "{\"jobs\":[{\"job_id\":\"cron_ios_1\",\"workflow_id\":\"cron_ios_1\",\"name\":\"Weekday Script\",\"schedule\":\"0 9 * * 1-5\",\"timezone\":\"Asia/Shanghai\",\"execution_mode\":\"zero_token_script\",\"runtime\":\"fabushi_internal\",\"enabled\":\(isOn),\"version\":1}],\"total\":1}"
                    )
                }
                return .json(200, #"{"jobs":[],"total":0}"#)
            }
            if req.method == "PUT", req.path == "/api/v1/fabushi/cron/cron_ios_1" {
                let enabled = !req.bodyString.contains("\"enabled\":false")
                state.withLock { $0.cronJobs["cron_ios_1"] = enabled }
                return .json(
                    200,
                    "{\"job_id\":\"cron_ios_1\",\"workflow_id\":\"cron_ios_1\",\"name\":\"Weekday Script\",\"schedule\":\"0 9 * * 1-5\",\"timezone\":\"Asia/Shanghai\",\"execution_mode\":\"zero_token_script\",\"runtime\":\"fabushi_internal\",\"enabled\":\(enabled),\"version\":1}"
                )
            }
            if req.method == "DELETE", req.path == "/api/v1/fabushi/cron/cron_ios_1" {
                state.withLock { $0.cronJobs.removeValue(forKey: "cron_ios_1") }
                return .json(200, #"{"deleted":true,"job_id":"cron_ios_1"}"#)
            }
            return .json(404, #"{"error":"not_found"}"#)
        }
        defer { server.stop() }

        let dir = try makeTempDir("workflows")
        let kc = makeIsolatedKeychain("workflows")
        defer {
            try? kc.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: kc)
        try await coordinator.start(
            appDataDirectory: dir,
            serverURL: server.baseURLString,
            testMode: true,
            startNetworkMonitor: false
        )

        do {
            _ = try await coordinator.setAuthSession(
                FabushiSessionAuthParams(
                    userId: 801,
                    username: "wf_swift_user",
                    sessionId: "sess-wf-801",
                    token: "tok-wf-801",
                    firstName: "Swift"
                )
            )

            let hub = FabushiAgentStudioLogoutCleanupHub()
            let vm = FabushiWorkflowsViewModel(coordinator: coordinator, router: makeRouter(), cleanupHub: hub)

            // 1. Create, list, detail, update, pause/resume schedule
            let created = await vm.createQuickScriptWorkflow(
                workflowId: "wf_ios_1",
                name: "Monthly Report",
                inlineScript: "echo ok",
                scheduleCron: "0 9 1 * *",
                timezone: "Asia/Shanghai"
            )
            XCTAssertEqual(created?.workflowId, "wf_ios_1")
            XCTAssertEqual(vm.workflows.count, 1)

            await vm.loadWorkflows()
            XCTAssertEqual(vm.workflows.first?.name, "Monthly Report")

            let updated = await vm.updateWorkflow(workflowId: "wf_ios_1", name: "Monthly Report v2")
            XCTAssertEqual(updated?.name, "Monthly Report v2")

            let detail = await vm.loadWorkflowDetail(workflowId: "wf_ios_1")
            XCTAssertEqual(detail?.nextRuns.count, 1)

            if let wf = detail {
                let paused = await vm.toggleWorkflowEnabled(wf)
                XCTAssertEqual(paused?.enabled, false)
                if let p = paused {
                    let resumed = await vm.toggleWorkflowEnabled(p)
                    XCTAssertEqual(resumed?.enabled, true)
                }
            }

            // 2. Trigger run (Approval) -> resumeRun(approve)
            let apRun = await vm.triggerRun(workflowId: "wf_ios_1", dryRun: false, autoPollWhenRunning: false)
            XCTAssertEqual(apRun?.status, .pausedForApproval)
            XCTAssertEqual(vm.pendingCheckpointRuns.count, 1)

            let apResumed = await vm.resumeRun(
                runId: "run_ap_1",
                workflowId: "wf_ios_1",
                decision: .approve(payload: .object(["note": .string("Approved from iOS")]))
            )
            XCTAssertEqual(apResumed?.status, .completed)
            XCTAssertEqual(apResumed?.llmTokensUsed, 0)

            // 3. Trigger run (HumanCheckpoint Takeover) -> resumeRun(takeoverCompleted)
            let tkRun = await vm.triggerRun(
                workflowId: "wf_ios_1",
                dryRun: false,
                inputs: .object(["scenario": .string("takeover")]),
                autoPollWhenRunning: false
            )
            XCTAssertEqual(tkRun?.status, .pausedForTakeover)
            XCTAssertEqual(tkRun?.pendingTakeover?.pageUrl, "https://portal.example.com/signin")

            let tkResumed = await vm.resumeRun(
                runId: "run_tk_1",
                workflowId: "wf_ios_1",
                decision: .takeoverCompleted(payload: .object(["done": .bool(true)]), resumeStepIndex: 2)
            )
            XCTAssertEqual(tkResumed?.status, .completed)
            XCTAssertTrue(state.withLock { $0.resumeActions.contains { $0.contains("takeover_completed") } })

            // 4. 5-field cron preview: invalid rejected locally BEFORE hitting server, valid succeeds
            let invalidPreview = await vm.previewSchedule(expression: "60 25 * * *", timezone: "UTC", count: 3)
            XCTAssertNil(invalidPreview)
            XCTAssertNotNil(vm.lastErrorMessage)
            XCTAssertEqual(state.withLock { $0.previewHits }, 0)

            let validPreview = await vm.previewSchedule(expression: "0 9 1 * *", timezone: "Asia/Shanghai", count: 3)
            XCTAssertEqual(validPreview?.count, 3)
            XCTAssertEqual(state.withLock { $0.previewHits }, 1)

            // 5. Unified Cron CRUD
            let createdCron = await vm.createCronJob(
                jobId: "cron_ios_1",
                name: "Weekday Script",
                schedule: "0 9 * * 1-5",
                timezone: "Asia/Shanghai",
                inlineScript: "echo weekday"
            )
            XCTAssertEqual(createdCron?.jobId, "cron_ios_1")
            await vm.loadCronJobs()
            XCTAssertEqual(vm.cronJobs.count, 1)

            if let job = vm.cronJobs.first {
                let toggled = await vm.toggleCronJob(job, enabled: false)
                XCTAssertEqual(toggled?.enabled, false)
            }

            // 6. Generation-fenced domain event handling (`workflowRunUpdated`)
            let currentGen = coordinator.accountScopeGeneration
            let liveEvent = FabushiDomainEvent.parse(
                seq: 10,
                generation: currentGen,
                timestampMs: 1765000099000,
                type: "workflowRunUpdated",
                rawPayloadJSON: #"{"run_id":"run_ev_1","workflow_id":"wf_ios_1","status":"completed","llm_tokens_used":0}"#
            )
            vm.handleDomainEvent(liveEvent)
            XCTAssertTrue(vm.runs.contains { $0.runId == "run_ev_1" && $0.status == .completed })

            // Stale generation event is ignored fail-closed
            let staleEvent = FabushiDomainEvent.parse(
                seq: 11,
                generation: 0,
                timestampMs: 1765000100000,
                type: "workflowRunUpdated",
                rawPayloadJSON: #"{"run_id":"run_stale","workflow_id":"wf_ios_1","status":"failed"}"#
            )
            vm.handleDomainEvent(staleEvent)
            XCTAssertFalse(vm.runs.contains { $0.runId == "run_stale" })

            // 7. Delete cron & workflow, then verify logout cleanup wipes state
            let deletedCron = await vm.deleteCronJob(jobId: "cron_ios_1")
            XCTAssertTrue(deletedCron)
            let deletedWf = await vm.deleteWorkflow(workflowId: "wf_ios_1")
            XCTAssertTrue(deletedWf)

            hub.resetForDepartingAccount("801")
            XCTAssertTrue(vm.workflows.isEmpty)
            XCTAssertTrue(vm.runs.isEmpty)
            XCTAssertTrue(vm.cronJobs.isEmpty)
            XCTAssertNil(vm.activeRun)
            XCTAssertNil(vm.schedulePreview)

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }

    // MARK: - 3. MCP v2.7.1 16 OAuth Scopes, allowed_connector_ids, Live mcp.listAudit & /mcp Connectors Gateway

    func testMcpV271Catalog16ScopesAuditLogAndConnectorsGatewayViaLoopback() async throws {
        // Verify full v2.7.1 16-scope / 33-tool / 4-resource catalog while preserving legacy M4 14/31 constants!
        XCTAssertEqual(FabushiMcpOfficialCatalog.supportedScopes.count, 14)
        XCTAssertEqual(FabushiMcpOfficialCatalog.officialTools.count, 31)
        XCTAssertEqual(FabushiMcpOfficialCatalog.v271SupportedScopes.count, 16)
        XCTAssertEqual(Set(FabushiMcpOfficialCatalog.v271SupportedScopes).count, 16)
        XCTAssertTrue(FabushiMcpOfficialCatalog.v271SupportedScopes.contains("connectors:read"))
        XCTAssertTrue(FabushiMcpOfficialCatalog.v271SupportedScopes.contains("connectors:use"))
        XCTAssertEqual(FabushiMcpOfficialCatalog.v271OfficialTools.count, 33)
        XCTAssertEqual(FabushiMcpOfficialCatalog.requiredScope(for: "list_connectors"), "connectors:read")
        XCTAssertEqual(FabushiMcpOfficialCatalog.requiredScope(for: "call_connector_tool"), "connectors:use")
        XCTAssertEqual(FabushiMcpOfficialCatalog.requiredScope(for: "linear__create_issue"), "connectors:use")
        XCTAssertTrue(FabushiMcpOfficialCatalog.supportedResources.contains("fabushi://connectors"))

        let server = try M2bLoopbackHTTPTestServer { req in
            if req.method == "GET", req.path == "/api/v1/mcp/grants" {
                return .json(
                    200,
                    """
                    {
                      "grants": [
                        {
                          "family_id": "fam_v271",
                          "client_id": "cli_agent_1",
                          "client_name": "Fabushi AI Client",
                          "scopes": ["devices:read", "connectors:read", "connectors:use"],
                          "allowed_node_ids": ["*"],
                          "allowed_connector_ids": ["connector:github"],
                          "created_at_ms": 1765000000000,
                          "expires_at_ms": 1767592000000
                        }
                      ]
                    }
                    """
                )
            }
            if req.method == "GET", req.path == "/api/v1/mcp/audit" {
                return .json(
                    200,
                    """
                    {
                      "entries": [
                        {
                          "audit_id": "aud_v271_1",
                          "user_id": 802,
                          "client_id": "cli_agent_1",
                          "family_id": "fam_v271",
                          "session_id": "mcp_sess_802",
                          "tool_name": "call_connector_tool",
                          "target_node_id": null,
                          "args_summary": "{\\"connector\\":\\"connector:github\\",\\"password\\":\\"topsecret!\\"}",
                          "ok": true,
                          "error_code": null,
                          "duration_ms": 37,
                          "created_at_ms": 1765000100000
                        },
                        {
                          "audit_id": "aud_v271_2",
                          "user_id": 802,
                          "client_id": "cli_agent_1",
                          "family_id": "fam_v271",
                          "session_id": "mcp_sess_802",
                          "tool_name": "list_connectors",
                          "target_node_id": null,
                          "args_summary": "{}",
                          "ok": true,
                          "error_code": null,
                          "duration_ms": 11,
                          "created_at_ms": 1765000090000
                        }
                      ],
                      "total": 2
                    }
                    """
                )
            }
            if req.method == "POST", req.path == "/mcp" {
                if req.bodyString.contains("\"list_connectors\"") {
                    let invJson = """
                    {"connectors":[{"app_id":"connector:github","slug":"github","name":"GitHub","kind":"connector","status":"connected","health_state":"healthy","requires_reauth":false,"account_label":"@octocat","transport":"http","remote_executable":true,"tool_count":2,"tools":[{"name":"github_list_issues","upstream_name":"list_issues","description":"[GitHub] List issues"},{"name":"github_get_pr","upstream_name":"get_pr","description":"[GitHub] Get PR"}]},{"app_id":"plugin:linear","slug":"linear","name":"Linear","kind":"plugin","status":"connected","health_state":"healthy","requires_reauth":false,"transport":"streamable_http","remote_executable":true,"tool_count":1,"tools":[{"name":"linear__create_issue","upstream_name":"create_issue","description":"[Linear] Create issue"}]}],"total":2,"connected_remote_count":2,"exposed_tool_count":3}
                    """
                    let escaped = invJson
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "\"", with: "\\\"")
                    return .json(
                        200,
                        "{\"jsonrpc\":\"2.0\",\"id\":\"1\",\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"\(escaped)\"}],\"isError\":false}}"
                    )
                }
                if req.bodyString.contains("\"call_connector_tool\"") {
                    return .json(
                        200,
                        """
                        {
                          "jsonrpc": "2.0",
                          "id": "2",
                          "result": {
                            "content": [{ "type": "text", "text": "Found 1 open issue in fabushi-ios" }],
                            "structuredContent": { "count": 1, "repo": "fabushi-ios" },
                            "isError": false
                          }
                        }
                        """
                    )
                }
            }
            return .json(404, #"{"error":"not_found"}"#)
        }
        defer { server.stop() }

        let dir = try makeTempDir("mcp_gateway")
        let kc = makeIsolatedKeychain("mcp_gateway")
        defer {
            try? kc.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: kc)
        try await coordinator.start(
            appDataDirectory: dir,
            serverURL: server.baseURLString,
            testMode: true,
            startNetworkMonitor: false
        )

        do {
            _ = try await coordinator.setAuthSession(
                FabushiSessionAuthParams(
                    userId: 802,
                    username: "mcp_v271_owner",
                    sessionId: "sess-802",
                    token: "tok-802",
                    firstName: "Owner"
                )
            )

            let hub = FabushiAgentStudioLogoutCleanupHub()
            let vm = FabushiMcpViewModel(coordinator: coordinator, router: makeRouter(), cleanupHub: hub)

            // 1. OAuth grant includes allowed_connector_ids
            await vm.loadGrants()
            XCTAssertEqual(vm.grants.count, 1)
            let grant: McpOAuthGrantSummary? = vm.grants.first
            XCTAssertEqual(grant?.allowedConnectorIds, ["connector:github"])
            XCTAssertEqual(grant?.allowsAllConnectors, false)

            // 2. Real mcp.listAudit returns { entries, total } -> live sync active + secret redaction
            await vm.loadAuditLog(limit: 25)
            XCTAssertFalse(vm.isServerAuditPendingM6)
            XCTAssertEqual(vm.serverAuditTotal, 2)
            XCTAssertEqual(vm.auditRecords.count, 2)
            XCTAssertEqual(vm.auditRecords.first?.toolName, "call_connector_tool")
            XCTAssertEqual(vm.auditRecords.first?.inferredScope, "connectors:use")
            XCTAssertFalse(vm.auditRecords.first?.argsSummary.contains("topsecret!") ?? true)
            XCTAssertTrue(vm.auditRecords.first?.argsSummary.contains("<10 chars>") == true)

            // 3. mcp.listConnectors lists unified Device + Marketplace connectors
            await vm.loadConnectors()
            XCTAssertEqual(vm.connectors.count, 2)
            XCTAssertEqual(vm.connectedRemoteConnectorCount, 2)
            XCTAssertEqual(vm.exposedConnectorToolCount, 3)
            XCTAssertEqual(vm.connectors.first?.appId, "connector:github")
            XCTAssertEqual(vm.connectors.first?.tools.count, 2)

            // 4. mcp.callConnectorTool executes tool through /mcp gateway
            let result = await vm.callConnectorTool(
                connector: "connector:github",
                toolName: "github_list_issues",
                arguments: .object(["repo": .string("fabushi-ios")])
            )
            XCTAssertNotNil(result)
            XCTAssertEqual(result?.isError, false)
            XCTAssertEqual(result?.textPreview, "Found 1 open issue in fabushi-ios")
            XCTAssertEqual(result?.structuredContent?["repo"]?.stringValue, "fabushi-ios")

            // 5. Logout cleanup wipes connectors, tool result, and audit state
            hub.resetForDepartingAccount("802")
            XCTAssertTrue(vm.connectors.isEmpty)
            XCTAssertEqual(vm.exposedConnectorToolCount, 0)
            XCTAssertNil(vm.lastConnectorCallResult)
            XCTAssertTrue(vm.auditRecords.isEmpty)
            XCTAssertEqual(vm.serverAuditTotal, 0)

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }
}
