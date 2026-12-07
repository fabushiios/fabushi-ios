import Foundation

// MARK: - Bilingual Strings (Module-Local `en` + `zh-Hans`, Zero Brand Leaks)

public enum FabushiWorkflowsStrings: Sendable {
    public struct Entry: Sendable, Equatable {
        public let en: String
        public let zhHans: String

        public init(en: String, zhHans: String) {
            self.en = en
            self.zhHans = zhHans
        }
    }

    public static let table: [String: Entry] = [
        "wf.title": Entry(en: "Workflows Studio", zhHans: "工作流工作室"),
        "wf.tab.workflows": Entry(en: "Workflows", zhHans: "工作流"),
        "wf.tab.runs": Entry(en: "Runs", zhHans: "运行记录"),
        "wf.tab.schedules": Entry(en: "Schedules", zhHans: "定时调度"),
        "wf.filter.all": Entry(en: "All", zhHans: "全部"),
        "wf.filter.zeroToken": Entry(en: "0-Token", zhHans: "零 Token"),
        "wf.filter.hybrid": Entry(en: "Hybrid / AI", zhHans: "混合 / AI"),
        "wf.searchPlaceholder": Entry(en: "Search workflows or schedules", zhHans: "搜索工作流或定时任务"),
        "wf.mode.zeroTokenScript": Entry(en: "0-Token Script", zhHans: "零 Token 脚本"),
        "wf.mode.zeroTokenWorkflow": Entry(en: "0-Token Workflow", zhHans: "零 Token 工作流"),
        "wf.mode.hybridWorkflow": Entry(en: "Hybrid Workflow", zhHans: "混合工作流"),
        "wf.mode.aiPrompt": Entry(en: "AI Prompt", zhHans: "AI 提示词"),
        "wf.status.running": Entry(en: "Running", zhHans: "运行中"),
        "wf.status.pausedApproval": Entry(en: "Awaiting Approval", zhHans: "等待人工审批"),
        "wf.status.pausedTakeover": Entry(en: "Takeover Required", zhHans: "需要人工接管"),
        "wf.status.pausedSleep": Entry(en: "Sleeping", zhHans: "休眠等待"),
        "wf.status.pausedEvent": Entry(en: "Waiting Event", zhHans: "等待外部事件"),
        "wf.status.completed": Entry(en: "Completed", zhHans: "已完成"),
        "wf.status.failed": Entry(en: "Failed", zhHans: "已失败"),
        "wf.status.recovered": Entry(en: "Recovered", zhHans: "已恢复"),
        "wf.status.cancelled": Entry(en: "Cancelled", zhHans: "已取消"),
        "wf.action.newWorkflow": Entry(en: "New Workflow", zhHans: "新建工作流"),
        "wf.action.newCron": Entry(en: "New Schedule", zhHans: "新建定时任务"),
        "wf.action.run": Entry(en: "Run", zhHans: "立即运行"),
        "wf.action.dryRun": Entry(en: "Dry-Run", zhHans: "试运行"),
        "wf.action.pause": Entry(en: "Pause", zhHans: "暂停"),
        "wf.action.resume": Entry(en: "Resume", zhHans: "恢复"),
        "wf.action.delete": Entry(en: "Delete", zhHans: "删除"),
        "wf.action.cancelRun": Entry(en: "Cancel Run", zhHans: "取消运行"),
        "wf.action.editSchedule": Entry(en: "Schedule", zhHans: "编辑调度"),
        "wf.action.reviewCheckpoint": Entry(en: "Review Checkpoint", zhHans: "处理检查点"),
        "wf.action.refresh": Entry(en: "Refresh", zhHans: "刷新"),
        "wf.action.create": Entry(en: "Create", zhHans: "创建"),
        "wf.action.save": Entry(en: "Save", zhHans: "保存"),
        "wf.action.cancel": Entry(en: "Cancel", zhHans: "取消"),
        "wf.action.close": Entry(en: "Close", zhHans: "关闭"),
        "wf.empty.workflowsTitle": Entry(en: "No Durable Workflows", zhHans: "暂无持久化工作流"),
        "wf.empty.workflowsDesc": Entry(
            en: "Create zero-token script or browser workflows with durable checkpoints and 5-field cron schedules.",
            zhHans: "创建零 Token 脚本或浏览器自动化工作流，支持持久化检查点与 5 字段 Cron 调度。"
        ),
        "wf.empty.runsTitle": Entry(en: "No Execution Runs", zhHans: "暂无运行记录"),
        "wf.empty.runsDesc": Entry(
            en: "Trigger a live run or dry-run to inspect step traces, zero-token telemetry, and checkpoints.",
            zhHans: "触发试运行或正式运行，即可查看节点轨迹、零 Token 统计与人工检查点。"
        ),
        "wf.empty.cronTitle": Entry(en: "No Cron Schedules", zhHans: "暂无定时调度"),
        "wf.empty.cronDesc": Entry(
            en: "Configure 5-field cron schedules with IANA timezones and misfire wake policies.",
            zhHans: "使用标准 5 字段 Cron 表达式、IANA 时区与唤醒补跑策略编排定时任务。"
        ),
        "wf.checkpoint.bannerTitle": Entry(en: "Human Checkpoint Required", zhHans: "需要人工检查点确认"),
        "wf.checkpoint.sheetTitle": Entry(en: "Human Checkpoint", zhHans: "人工检查点"),
        "wf.checkpoint.takeoverTitle": Entry(en: "Interactive Browser Takeover", zhHans: "浏览器人工接管"),
        "wf.checkpoint.approvalTitle": Entry(en: "Durable Approval Gate", zhHans: "持久化审批门控"),
        "wf.checkpoint.openBrowser": Entry(en: "Open in Built-in Browser", zhHans: "在内置浏览器打开"),
        "wf.checkpoint.notePlaceholder": Entry(en: "Optional operator note", zhHans: "可选操作备注"),
        "wf.checkpoint.markTakeoverDone": Entry(en: "Mark Takeover Completed", zhHans: "已完成人工接管并继续"),
        "wf.checkpoint.approve": Entry(en: "Approve & Resume", zhHans: "批准并继续"),
        "wf.checkpoint.reject": Entry(en: "Reject Run", zhHans: "拒绝并中止"),
        "wf.checkpoint.resumedToast": Entry(en: "Workflow checkpoint resumed", zhHans: "已恢复工作流检查点"),
        "wf.runDetail.title": Entry(en: "Run Timeline", zhHans: "运行时间线"),
        "wf.runDetail.tracesSection": Entry(en: "Node Execution Traces", zhHans: "节点执行轨迹"),
        "wf.runDetail.outputsSection": Entry(en: "Step Outputs", zhHans: "步骤输出"),
        "wf.runDetail.noTraces": Entry(en: "No node traces recorded yet", zhHans: "暂无节点执行轨迹"),
        "wf.cron.editorTitle": Entry(en: "5-Field Cron Schedule", zhHans: "5 字段 Cron 调度编辑器"),
        "wf.cron.namePlaceholder": Entry(en: "Schedule name", zhHans: "定时任务名称"),
        "wf.cron.exprPlaceholder": Entry(en: "0 9 * * 1-5", zhHans: "0 9 * * 1-5"),
        "wf.cron.presetsSection": Entry(en: "Quick Presets", zhHans: "快捷预设"),
        "wf.cron.fieldsSection": Entry(en: "5-Field Builder", zhHans: "5 字段构建器"),
        "wf.cron.fieldMinute": Entry(en: "Min", zhHans: "分"),
        "wf.cron.fieldHour": Entry(en: "Hour", zhHans: "时"),
        "wf.cron.fieldDom": Entry(en: "Day", zhHans: "日"),
        "wf.cron.fieldMonth": Entry(en: "Mon", zhHans: "月"),
        "wf.cron.fieldDow": Entry(en: "Wk", zhHans: "周"),
        "wf.cron.timezoneLabel": Entry(en: "IANA Timezone", zhHans: "IANA 时区"),
        "wf.cron.misfireLabel": Entry(en: "Misfire Policy", zhHans: "错过补跑策略"),
        "wf.cron.misfireWake": Entry(en: "Run Once on Wake", zhHans: "唤醒后补跑一次"),
        "wf.cron.misfireSkip": Entry(en: "Skip Missed Runs", zhHans: "跳过已错过触发"),
        "wf.cron.previewButton": Entry(en: "Preview Next 5 Fires", zhHans: "预览未来 5 次触发"),
        "wf.cron.previewSection": Entry(en: "Upcoming Fire Times", zhHans: "即将触发时间"),
        "wf.cron.scriptPlaceholder": Entry(en: "Zero-token inline script (e.g. echo ok)", zhHans: "零 Token 内联脚本（如 echo ok）"),
        "wf.create.title": Entry(en: "Create Workflow", zhHans: "创建持久化工作流"),
        "wf.create.namePlaceholder": Entry(en: "Workflow name", zhHans: "工作流名称"),
        "wf.create.descPlaceholder": Entry(en: "Description (optional)", zhHans: "描述（可选）"),
        "wf.create.interpreterLabel": Entry(en: "Interpreter", zhHans: "解释器"),
        "wf.create.scriptSection": Entry(en: "Zero-Token Script", zhHans: "零 Token 脚本"),
        "wf.create.scheduleSection": Entry(en: "Optional Cron Schedule", zhHans: "可选 Cron 调度"),
        "wf.signInRequired": Entry(en: "Sign in to sync and run durable workflows.", zhHans: "登录后可同步并运行持久化工作流。"),
        "wf.zeroTokenBadge": Entry(en: "0 LLM Tokens", zhHans: "0 LLM Token"),
    ]

    public static func text(_ key: String, locale: FabushiLocale) -> String {
        guard let entry = table[key] else { return key }
        switch locale {
        case .en: return entry.en
        case .zhHans: return entry.zhHans
        }
    }
}

// MARK: - Execution Mode, Misfire Policy & Schedule Spec (`workflows/model.rs`, `scheduler/types.rs`)

public enum FabushiWorkflowExecutionMode: String, CaseIterable, Codable, Sendable, Equatable, Identifiable {
    case zeroTokenScript = "zero_token_script"
    case zeroTokenWorkflow = "zero_token_workflow"
    case hybridWorkflow = "hybrid_workflow"
    case aiPrompt = "ai_prompt"

    public var id: String { rawValue }

    public var isZeroToken: Bool {
        self == .zeroTokenScript || self == .zeroTokenWorkflow
    }

    public func displayLabel(locale: FabushiLocale) -> String {
        switch self {
        case .zeroTokenScript: return FabushiWorkflowsStrings.text("wf.mode.zeroTokenScript", locale: locale)
        case .zeroTokenWorkflow: return FabushiWorkflowsStrings.text("wf.mode.zeroTokenWorkflow", locale: locale)
        case .hybridWorkflow: return FabushiWorkflowsStrings.text("wf.mode.hybridWorkflow", locale: locale)
        case .aiPrompt: return FabushiWorkflowsStrings.text("wf.mode.aiPrompt", locale: locale)
        }
    }
}

public enum FabushiWorkflowNodeErrorPolicy: String, CaseIterable, Codable, Sendable, Equatable {
    case fail = "fail"
    case `continue` = "continue"
    case pauseForHuman = "pause_for_human"
}

public enum FabushiWorkflowBrowserRoute: String, CaseIterable, Codable, Sendable, Equatable {
    case auto = "auto"
    case desktopLocal = "desktop_local"
    case remoteDesktop = "remote_desktop"
    case mobileWebview = "mobile_webview"
    case httpDistilled = "http_distilled"
}

public enum FabushiWorkflowMisfirePolicy: Codable, Sendable, Equatable {
    case skip
    case runOnceOnWake(misfireGraceSecs: UInt64?)

    private enum CodingKeys: String, CodingKey {
        case kind
        case misfireGraceSecs = "misfire_grace_secs"
    }

    public var wirePolicyString: String {
        switch self {
        case .skip: return "skip"
        case .runOnceOnWake: return "run_once_on_wake"
        }
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self)
        {
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "skip" {
                self = .skip
            } else {
                self = .runOnceOnWake(misfireGraceSecs: nil)
            }
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = (try? container.decode(String.self, forKey: .kind))?.lowercased() ?? "run_once_on_wake"
        if kind == "skip" {
            self = .skip
        } else {
            let grace = try? container.decodeIfPresent(UInt64.self, forKey: .misfireGraceSecs)
            self = .runOnceOnWake(misfireGraceSecs: grace)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .skip:
            try container.encode("skip", forKey: .kind)
        case .runOnceOnWake(let grace):
            try container.encode("run_once_on_wake", forKey: .kind)
            try container.encodeIfPresent(grace, forKey: .misfireGraceSecs)
        }
    }
}

public enum FabushiWorkflowScheduleSpec: Codable, Sendable, Equatable {
    case cron(expression: String, timezone: String?)
    case interval(everyMs: Int64, firstRunAtMs: Int64?)
    case onceAt(runAtMs: Int64)

    private enum CodingKeys: String, CodingKey {
        case kind
        case expression
        case timezone
        case everyMs = "every_ms"
        case firstRunAtMs = "first_run_at_ms"
        case runAtMs = "run_at_ms"
    }

    public var summaryExpression: String {
        switch self {
        case .cron(let expr, _):
            return expr
        case .interval(let everyMs, _):
            if everyMs % 1000 == 0 {
                return "@every \(everyMs / 1000)s"
            }
            return "@every \(everyMs)ms"
        case .onceAt(let runAtMs):
            return "once:\(runAtMs)"
        }
    }

    public var timezoneName: String? {
        if case .cron(_, let tz) = self {
            return tz
        }
        return nil
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self)
        {
            self = .cron(expression: raw, timezone: nil)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = (try? c.decode(String.self, forKey: .kind))?.lowercased() ?? "cron"
        switch kind {
        case "interval":
            let everyMs = (try? c.decode(Int64.self, forKey: .everyMs)) ?? 60_000
            let firstMs = try? c.decodeIfPresent(Int64.self, forKey: .firstRunAtMs)
            self = .interval(everyMs: everyMs, firstRunAtMs: firstMs)
        case "once_at":
            let runAtMs = (try? c.decode(Int64.self, forKey: .runAtMs)) ?? 0
            self = .onceAt(runAtMs: runAtMs)
        default:
            let expr = (try? c.decode(String.self, forKey: .expression)) ?? ""
            let tz = try? c.decodeIfPresent(String.self, forKey: .timezone)
            self = .cron(expression: expr, timezone: tz)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .cron(let expression, let timezone):
            try c.encode("cron", forKey: .kind)
            try c.encode(expression, forKey: .expression)
            try c.encodeIfPresent(timezone, forKey: .timezone)
        case .interval(let everyMs, let firstRunAtMs):
            try c.encode("interval", forKey: .kind)
            try c.encode(everyMs, forKey: .everyMs)
            try c.encodeIfPresent(firstRunAtMs, forKey: .firstRunAtMs)
        case .onceAt(let runAtMs):
            try c.encode("once_at", forKey: .kind)
            try c.encode(runAtMs, forKey: .runAtMs)
        }
    }
}

public struct FabushiWorkflowSelfHealPolicy: Codable, Sendable, Equatable {
    public let enabled: Bool
    public let requireApproval: Bool
    public let maxAttempts: UInt32

    public enum CodingKeys: String, CodingKey {
        case enabled
        case requireApproval = "require_approval"
        case maxAttempts = "max_attempts"
    }

    public init(enabled: Bool = false, requireApproval: Bool = true, maxAttempts: UInt32 = 2) {
        self.enabled = enabled
        self.requireApproval = requireApproval
        self.maxAttempts = maxAttempts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        self.requireApproval = (try? c.decodeIfPresent(Bool.self, forKey: .requireApproval)) ?? true
        self.maxAttempts = (try? c.decodeIfPresent(UInt32.self, forKey: .maxAttempts)) ?? 2
    }
}

// MARK: - 10+ Zero-Token Deterministic RunOps (`#[serde(tag = "op", rename_all = "snake_case")]`)

public indirect enum FabushiWorkflowRunOp: Codable, Sendable, Equatable {
    case toolCall(toolName: String, args: FabushiJSONValue, outputKey: String?)
    case httpFetch(method: String, url: String, headers: [String: String], body: FabushiJSONValue?, outputKey: String?)
    case transform(value: FabushiJSONValue, outputKey: String?)
    case kvGet(key: String, defaultValue: FabushiJSONValue?, outputKey: String)
    case kvSet(key: String, value: FabushiJSONValue)
    case kvDedupe(itemsExpr: String, idPath: String, stateKey: String, maxSeen: Int, outputKey: String)
    case forEach(itemsExpr: String, body: [FabushiWorkflowRunOp], outputKey: String?)
    case browserScript(
        app: FabushiJSONValue,
        params: [String: String],
        route: FabushiWorkflowBrowserRoute,
        hasHttpFallback: Bool,
        sessionNamespace: String?,
        autoCheckpointOnProtectedPage: Bool,
        outputKey: String?
    )
    case sleep(durationMs: UInt64)
    case shellScript(
        program: String,
        args: [String],
        interpreter: String?,
        inlineScript: String?,
        cwd: String?,
        env: [String: String],
        timeoutSecs: UInt64?,
        allowWorkspaceWrite: Bool,
        outputKey: String?
    )
    case waitEvent(eventKey: String)

    public var opName: String {
        switch self {
        case .toolCall: return "tool_call"
        case .httpFetch: return "http_fetch"
        case .transform: return "transform"
        case .kvGet: return "kv_get"
        case .kvSet: return "kv_set"
        case .kvDedupe: return "kv_dedupe"
        case .forEach: return "for_each"
        case .browserScript: return "browser_script"
        case .sleep: return "sleep"
        case .shellScript: return "shell_script"
        case .waitEvent: return "wait_event"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case op
        case toolName = "tool_name"
        case args
        case outputKey = "output_key"
        case method
        case url
        case headers
        case body
        case value
        case key
        case defaultValue = "default"
        case itemsExpr = "items_expr"
        case idPath = "id_path"
        case stateKey = "state_key"
        case maxSeen = "max_seen"
        case app
        case params
        case route
        case hasHttpFallback = "has_http_fallback"
        case sessionNamespace = "session_namespace"
        case autoCheckpointOnProtectedPage = "auto_checkpoint_on_protected_page"
        case durationMs = "duration_ms"
        case program
        case interpreter
        case inlineScript = "inline_script"
        case cwd
        case env
        case timeoutSecs = "timeout_secs"
        case allowWorkspaceWrite = "allow_workspace_write"
        case eventKey = "event_key"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let op = try c.decode(String.self, forKey: .op)
        switch op {
        case "tool_call":
            self = .toolCall(
                toolName: try c.decode(String.self, forKey: .toolName),
                args: (try? c.decodeIfPresent(FabushiJSONValue.self, forKey: .args)) ?? .null,
                outputKey: try? c.decodeIfPresent(String.self, forKey: .outputKey)
            )
        case "http_fetch":
            self = .httpFetch(
                method: (try? c.decode(String.self, forKey: .method)) ?? "GET",
                url: try c.decode(String.self, forKey: .url),
                headers: (try? c.decodeIfPresent([String: String].self, forKey: .headers)) ?? [:],
                body: try? c.decodeIfPresent(FabushiJSONValue.self, forKey: .body),
                outputKey: try? c.decodeIfPresent(String.self, forKey: .outputKey)
            )
        case "transform":
            self = .transform(
                value: (try? c.decode(FabushiJSONValue.self, forKey: .value)) ?? .null,
                outputKey: try? c.decodeIfPresent(String.self, forKey: .outputKey)
            )
        case "kv_get":
            self = .kvGet(
                key: try c.decode(String.self, forKey: .key),
                defaultValue: try? c.decodeIfPresent(FabushiJSONValue.self, forKey: .defaultValue),
                outputKey: try c.decode(String.self, forKey: .outputKey)
            )
        case "kv_set":
            self = .kvSet(
                key: try c.decode(String.self, forKey: .key),
                value: (try? c.decode(FabushiJSONValue.self, forKey: .value)) ?? .null
            )
        case "kv_dedupe":
            self = .kvDedupe(
                itemsExpr: try c.decode(String.self, forKey: .itemsExpr),
                idPath: try c.decode(String.self, forKey: .idPath),
                stateKey: try c.decode(String.self, forKey: .stateKey),
                maxSeen: (try? c.decodeIfPresent(Int.self, forKey: .maxSeen)) ?? 1000,
                outputKey: try c.decode(String.self, forKey: .outputKey)
            )
        case "for_each":
            self = .forEach(
                itemsExpr: try c.decode(String.self, forKey: .itemsExpr),
                body: (try? c.decodeIfPresent([FabushiWorkflowRunOp].self, forKey: .body)) ?? [],
                outputKey: try? c.decodeIfPresent(String.self, forKey: .outputKey)
            )
        case "browser_script":
            self = .browserScript(
                app: (try? c.decode(FabushiJSONValue.self, forKey: .app)) ?? .object([:]),
                params: (try? c.decodeIfPresent([String: String].self, forKey: .params)) ?? [:],
                route: (try? c.decodeIfPresent(FabushiWorkflowBrowserRoute.self, forKey: .route)) ?? .auto,
                hasHttpFallback: (try? c.decodeIfPresent(Bool.self, forKey: .hasHttpFallback)) ?? false,
                sessionNamespace: try? c.decodeIfPresent(String.self, forKey: .sessionNamespace),
                autoCheckpointOnProtectedPage: (try? c.decodeIfPresent(Bool.self, forKey: .autoCheckpointOnProtectedPage)) ?? true,
                outputKey: try? c.decodeIfPresent(String.self, forKey: .outputKey)
            )
        case "sleep":
            self = .sleep(durationMs: try c.decode(UInt64.self, forKey: .durationMs))
        case "shell_script":
            self = .shellScript(
                program: (try? c.decodeIfPresent(String.self, forKey: .program)) ?? "",
                args: (try? c.decodeIfPresent([String].self, forKey: .args)) ?? [],
                interpreter: try? c.decodeIfPresent(String.self, forKey: .interpreter),
                inlineScript: try? c.decodeIfPresent(String.self, forKey: .inlineScript),
                cwd: try? c.decodeIfPresent(String.self, forKey: .cwd),
                env: (try? c.decodeIfPresent([String: String].self, forKey: .env)) ?? [:],
                timeoutSecs: try? c.decodeIfPresent(UInt64.self, forKey: .timeoutSecs),
                allowWorkspaceWrite: (try? c.decodeIfPresent(Bool.self, forKey: .allowWorkspaceWrite)) ?? false,
                outputKey: try? c.decodeIfPresent(String.self, forKey: .outputKey)
            )
        case "wait_event":
            self = .waitEvent(eventKey: try c.decode(String.self, forKey: .eventKey))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .op,
                in: c,
                debugDescription: "Unsupported RunOp '\(op)'"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(opName, forKey: .op)
        switch self {
        case .toolCall(let toolName, let args, let outputKey):
            try c.encode(toolName, forKey: .toolName)
            try c.encode(args, forKey: .args)
            try c.encodeIfPresent(outputKey, forKey: .outputKey)
        case .httpFetch(let method, let url, let headers, let body, let outputKey):
            try c.encode(method, forKey: .method)
            try c.encode(url, forKey: .url)
            try c.encode(headers, forKey: .headers)
            try c.encodeIfPresent(body, forKey: .body)
            try c.encodeIfPresent(outputKey, forKey: .outputKey)
        case .transform(let value, let outputKey):
            try c.encode(value, forKey: .value)
            try c.encodeIfPresent(outputKey, forKey: .outputKey)
        case .kvGet(let key, let defaultValue, let outputKey):
            try c.encode(key, forKey: .key)
            try c.encodeIfPresent(defaultValue, forKey: .defaultValue)
            try c.encode(outputKey, forKey: .outputKey)
        case .kvSet(let key, let value):
            try c.encode(key, forKey: .key)
            try c.encode(value, forKey: .value)
        case .kvDedupe(let itemsExpr, let idPath, let stateKey, let maxSeen, let outputKey):
            try c.encode(itemsExpr, forKey: .itemsExpr)
            try c.encode(idPath, forKey: .idPath)
            try c.encode(stateKey, forKey: .stateKey)
            try c.encode(maxSeen, forKey: .maxSeen)
            try c.encode(outputKey, forKey: .outputKey)
        case .forEach(let itemsExpr, let body, let outputKey):
            try c.encode(itemsExpr, forKey: .itemsExpr)
            try c.encode(body, forKey: .body)
            try c.encodeIfPresent(outputKey, forKey: .outputKey)
        case .browserScript(let app, let params, let route, let hasHttpFallback, let sessionNamespace, let autoCheckpoint, let outputKey):
            try c.encode(app, forKey: .app)
            try c.encode(params, forKey: .params)
            try c.encode(route, forKey: .route)
            try c.encode(hasHttpFallback, forKey: .hasHttpFallback)
            try c.encodeIfPresent(sessionNamespace, forKey: .sessionNamespace)
            try c.encode(autoCheckpoint, forKey: .autoCheckpointOnProtectedPage)
            try c.encodeIfPresent(outputKey, forKey: .outputKey)
        case .sleep(let durationMs):
            try c.encode(durationMs, forKey: .durationMs)
        case .shellScript(let program, let args, let interpreter, let inlineScript, let cwd, let env, let timeoutSecs, let allowWrite, let outputKey):
            try c.encode(program, forKey: .program)
            try c.encode(args, forKey: .args)
            try c.encodeIfPresent(interpreter, forKey: .interpreter)
            try c.encodeIfPresent(inlineScript, forKey: .inlineScript)
            try c.encodeIfPresent(cwd, forKey: .cwd)
            try c.encode(env, forKey: .env)
            try c.encodeIfPresent(timeoutSecs, forKey: .timeoutSecs)
            try c.encode(allowWrite, forKey: .allowWorkspaceWrite)
            try c.encodeIfPresent(outputKey, forKey: .outputKey)
        case .waitEvent(let eventKey):
            try c.encode(eventKey, forKey: .eventKey)
        }
    }
}

// MARK: - 4 Core Node Primitives (`trigger | run | ai_step | approval`) & WorkflowDefinition

public enum FabushiWorkflowNodeKind: Codable, Sendable, Equatable {
    case trigger(source: String)
    case run(ops: [FabushiWorkflowRunOp], maxLoopItems: Int)
    case aiStep(promptTemplate: String, model: String?, maxTokens: UInt32?)
    case approval(reasonTemplate: String)

    public var kindName: String {
        switch self {
        case .trigger: return "trigger"
        case .run: return "run"
        case .aiStep: return "ai_step"
        case .approval: return "approval"
        }
    }

    public var isZeroToken: Bool {
        if case .aiStep = self { return false }
        return true
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case source
        case ops
        case maxLoopItems = "max_loop_items"
        case promptTemplate = "prompt_template"
        case model
        case maxTokens = "max_tokens"
        case reasonTemplate = "reason_template"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "trigger":
            self = .trigger(source: (try? c.decode(String.self, forKey: .source)) ?? "manual")
        case "run":
            self = .run(
                ops: (try? c.decodeIfPresent([FabushiWorkflowRunOp].self, forKey: .ops)) ?? [],
                maxLoopItems: (try? c.decodeIfPresent(Int.self, forKey: .maxLoopItems)) ?? 256
            )
        case "ai_step":
            self = .aiStep(
                promptTemplate: try c.decode(String.self, forKey: .promptTemplate),
                model: try? c.decodeIfPresent(String.self, forKey: .model),
                maxTokens: try? c.decodeIfPresent(UInt32.self, forKey: .maxTokens)
            )
        case "approval":
            self = .approval(
                reasonTemplate: (try? c.decode(String.self, forKey: .reasonTemplate)) ?? "Approval required"
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: c,
                debugDescription: "Unsupported FlowNodeKind '\(type)'"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kindName, forKey: .type)
        switch self {
        case .trigger(let source):
            try c.encode(source, forKey: .source)
        case .run(let ops, let maxLoopItems):
            try c.encode(ops, forKey: .ops)
            try c.encode(maxLoopItems, forKey: .maxLoopItems)
        case .aiStep(let promptTemplate, let model, let maxTokens):
            try c.encode(promptTemplate, forKey: .promptTemplate)
            try c.encodeIfPresent(model, forKey: .model)
            try c.encodeIfPresent(maxTokens, forKey: .maxTokens)
        case .approval(let reasonTemplate):
            try c.encode(reasonTemplate, forKey: .reasonTemplate)
        }
    }
}

public struct FabushiWorkflowNode: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let kind: FabushiWorkflowNodeKind
    public let when: FabushiJSONValue?
    public let dependsOn: [String]
    public let retryMax: UInt32
    public let retryBackoffMs: UInt64
    public let timeoutMs: UInt64?
    public let onError: FabushiWorkflowNodeErrorPolicy

    public enum CodingKeys: String, CodingKey {
        case id
        case title
        case kind
        case when
        case dependsOn = "depends_on"
        case retryMax = "retry_max"
        case retryBackoffMs = "retry_backoff_ms"
        case timeoutMs = "timeout_ms"
        case onError = "on_error"
    }

    public init(
        id: String,
        title: String,
        kind: FabushiWorkflowNodeKind,
        when: FabushiJSONValue? = nil,
        dependsOn: [String] = [],
        retryMax: UInt32 = 0,
        retryBackoffMs: UInt64 = 0,
        timeoutMs: UInt64? = nil,
        onError: FabushiWorkflowNodeErrorPolicy = .fail
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.when = when
        self.dependsOn = dependsOn
        self.retryMax = retryMax
        self.retryBackoffMs = retryBackoffMs
        self.timeoutMs = timeoutMs
        self.onError = onError
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? id
        self.kind = try c.decode(FabushiWorkflowNodeKind.self, forKey: .kind)
        self.when = try? c.decodeIfPresent(FabushiJSONValue.self, forKey: .when)
        self.dependsOn = (try? c.decodeIfPresent([String].self, forKey: .dependsOn)) ?? []
        self.retryMax = (try? c.decodeIfPresent(UInt32.self, forKey: .retryMax)) ?? 0
        self.retryBackoffMs = (try? c.decodeIfPresent(UInt64.self, forKey: .retryBackoffMs)) ?? 0
        self.timeoutMs = try? c.decodeIfPresent(UInt64.self, forKey: .timeoutMs)
        self.onError = (try? c.decodeIfPresent(FabushiWorkflowNodeErrorPolicy.self, forKey: .onError)) ?? .fail
    }
}

public struct FabushiWorkflowDefinition: Codable, Sendable, Equatable, Identifiable {
    public let workflowId: String
    public let name: String
    public let version: UInt32
    public let description: String
    public let nodes: [FabushiWorkflowNode]
    public let selfHeal: FabushiWorkflowSelfHealPolicy

    public var id: String { workflowId }

    public var isZeroToken: Bool {
        nodes.allSatisfy { $0.kind.isZeroToken }
    }

    public enum CodingKeys: String, CodingKey {
        case workflowId = "workflow_id"
        case name
        case version
        case description
        case nodes
        case selfHeal = "self_heal"
    }

    public init(
        workflowId: String,
        name: String,
        version: UInt32 = 1,
        description: String = "",
        nodes: [FabushiWorkflowNode],
        selfHeal: FabushiWorkflowSelfHealPolicy = FabushiWorkflowSelfHealPolicy()
    ) {
        self.workflowId = workflowId
        self.name = name
        self.version = version
        self.description = description
        self.nodes = nodes
        self.selfHeal = selfHeal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workflowId = (try? c.decodeIfPresent(String.self, forKey: .workflowId)) ?? ""
        self.name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        self.version = (try? c.decodeIfPresent(UInt32.self, forKey: .version)) ?? 1
        self.description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? ""
        self.nodes = (try? c.decodeIfPresent([FabushiWorkflowNode].self, forKey: .nodes)) ?? []
        self.selfHeal = (try? c.decodeIfPresent(FabushiWorkflowSelfHealPolicy.self, forKey: .selfHeal)) ?? FabushiWorkflowSelfHealPolicy()
    }
}

// MARK: - Run Status, HumanCheckpoint / TakeoverRequest, Execution Traces & WorkflowRun

public enum FabushiWorkflowRunStatus: String, CaseIterable, Codable, Sendable, Equatable {
    case running = "running"
    case pausedForApproval = "paused_for_approval"
    case pausedForTakeover = "paused_for_takeover"
    case pausedForSleep = "paused_for_sleep"
    case pausedForEvent = "paused_for_event"
    case completed = "completed"
    case failed = "failed"
    case interruptedRecovered = "interrupted_recovered"
    case cancelled = "cancelled"

    public var isPaused: Bool {
        switch self {
        case .pausedForApproval, .pausedForTakeover, .pausedForSleep, .pausedForEvent:
            return true
        default:
            return false
        }
    }

    public var needsHumanAttention: Bool {
        self == .pausedForApproval || self == .pausedForTakeover
    }

    public var isTerminal: Bool {
        self == .completed || self == .failed || self == .cancelled
    }

    public var systemImage: String {
        switch self {
        case .running: return "play.circle.fill"
        case .pausedForApproval: return "hand.raised.circle.fill"
        case .pausedForTakeover: return "person.crop.circle.badge.exclamationmark"
        case .pausedForSleep: return "moon.zzz.fill"
        case .pausedForEvent: return "antenna.radiowaves.left.and.right"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .interruptedRecovered: return "arrow.clockwise.circle.fill"
        case .cancelled: return "nosign"
        }
    }

    public func displayLabel(locale: FabushiLocale) -> String {
        switch self {
        case .running: return FabushiWorkflowsStrings.text("wf.status.running", locale: locale)
        case .pausedForApproval: return FabushiWorkflowsStrings.text("wf.status.pausedApproval", locale: locale)
        case .pausedForTakeover: return FabushiWorkflowsStrings.text("wf.status.pausedTakeover", locale: locale)
        case .pausedForSleep: return FabushiWorkflowsStrings.text("wf.status.pausedSleep", locale: locale)
        case .pausedForEvent: return FabushiWorkflowsStrings.text("wf.status.pausedEvent", locale: locale)
        case .completed: return FabushiWorkflowsStrings.text("wf.status.completed", locale: locale)
        case .failed: return FabushiWorkflowsStrings.text("wf.status.failed", locale: locale)
        case .interruptedRecovered: return FabushiWorkflowsStrings.text("wf.status.recovered", locale: locale)
        case .cancelled: return FabushiWorkflowsStrings.text("wf.status.cancelled", locale: locale)
        }
    }
}

public struct FabushiTakeoverRequestDTO: Codable, Sendable, Equatable, Identifiable {
    public let runId: String
    public let nodeId: String
    public let reason: String
    public let pageUrl: String?
    public let remoteStreamHint: String?
    public let checkpointKind: String?
    public let screenshotPath: String?
    public let stepIndex: Int?

    public var id: String { "\(runId):\(nodeId):\(stepIndex ?? 0)" }

    public enum CodingKeys: String, CodingKey {
        case runId = "run_id"
        case nodeId = "node_id"
        case reason
        case pageUrl = "page_url"
        case remoteStreamHint = "remote_stream_hint"
        case checkpointKind = "checkpoint_kind"
        case screenshotPath = "screenshot_path"
        case stepIndex = "step_index"
    }

    public init(
        runId: String,
        nodeId: String,
        reason: String,
        pageUrl: String? = nil,
        remoteStreamHint: String? = nil,
        checkpointKind: String? = nil,
        screenshotPath: String? = nil,
        stepIndex: Int? = nil
    ) {
        self.runId = runId
        self.nodeId = nodeId
        self.reason = reason
        self.pageUrl = pageUrl
        self.remoteStreamHint = remoteStreamHint
        self.checkpointKind = checkpointKind
        self.screenshotPath = screenshotPath
        self.stepIndex = stepIndex
    }
}

public struct FabushiWorkflowNodeTraceDTO: Codable, Sendable, Equatable, Identifiable {
    public let nodeId: String
    public let nodeKind: String
    public let status: String
    public let startedAtMs: Int64
    public let finishedAtMs: Int64
    public let durationMs: UInt64
    public let attempts: UInt32
    public let exitCode: Int32?
    public let stdoutPreview: String?
    public let stderrPreview: String?
    public let output: FabushiJSONValue?
    public let screenshotPath: String?
    public let checkpointReason: String?
    public let error: String?
    public let llmTokensUsed: UInt64

    public var id: String { "\(nodeId):\(startedAtMs):\(attempts)" }

    public enum CodingKeys: String, CodingKey {
        case nodeId = "node_id"
        case nodeKind = "node_kind"
        case status
        case startedAtMs = "started_at_ms"
        case finishedAtMs = "finished_at_ms"
        case durationMs = "duration_ms"
        case attempts
        case exitCode = "exit_code"
        case stdoutPreview = "stdout_preview"
        case stderrPreview = "stderr_preview"
        case output
        case screenshotPath = "screenshot_path"
        case checkpointReason = "checkpoint_reason"
        case error
        case llmTokensUsed = "llm_tokens_used"
    }

    public init(
        nodeId: String,
        nodeKind: String,
        status: String,
        startedAtMs: Int64 = 0,
        finishedAtMs: Int64 = 0,
        durationMs: UInt64 = 0,
        attempts: UInt32 = 1,
        exitCode: Int32? = nil,
        stdoutPreview: String? = nil,
        stderrPreview: String? = nil,
        output: FabushiJSONValue? = nil,
        screenshotPath: String? = nil,
        checkpointReason: String? = nil,
        error: String? = nil,
        llmTokensUsed: UInt64 = 0
    ) {
        self.nodeId = nodeId
        self.nodeKind = nodeKind
        self.status = status
        self.startedAtMs = startedAtMs
        self.finishedAtMs = finishedAtMs
        self.durationMs = durationMs
        self.attempts = attempts
        self.exitCode = exitCode
        self.stdoutPreview = stdoutPreview
        self.stderrPreview = stderrPreview
        self.output = output
        self.screenshotPath = screenshotPath
        self.checkpointReason = checkpointReason
        self.error = error
        self.llmTokensUsed = llmTokensUsed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.nodeId = (try? c.decodeIfPresent(String.self, forKey: .nodeId)) ?? "node"
        self.nodeKind = (try? c.decodeIfPresent(String.self, forKey: .nodeKind)) ?? "run"
        self.status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "completed"
        self.startedAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .startedAtMs)) ?? 0
        self.finishedAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .finishedAtMs)) ?? 0
        self.durationMs = (try? c.decodeIfPresent(UInt64.self, forKey: .durationMs)) ?? 0
        self.attempts = (try? c.decodeIfPresent(UInt32.self, forKey: .attempts)) ?? 1
        self.exitCode = try? c.decodeIfPresent(Int32.self, forKey: .exitCode)
        self.stdoutPreview = try? c.decodeIfPresent(String.self, forKey: .stdoutPreview)
        self.stderrPreview = try? c.decodeIfPresent(String.self, forKey: .stderrPreview)
        self.output = try? c.decodeIfPresent(FabushiJSONValue.self, forKey: .output)
        self.screenshotPath = try? c.decodeIfPresent(String.self, forKey: .screenshotPath)
        self.checkpointReason = try? c.decodeIfPresent(String.self, forKey: .checkpointReason)
        self.error = try? c.decodeIfPresent(String.self, forKey: .error)
        self.llmTokensUsed = (try? c.decodeIfPresent(UInt64.self, forKey: .llmTokensUsed)) ?? 0
    }
}

/// Decodes BOTH `WorkflowRunReport` (from `/run`, `/resume`) AND `WorkflowRunState` (from `/runs`, `/runs/{run_id}`).
public struct FabushiWorkflowRunDTO: Codable, Sendable, Equatable, Identifiable {
    public let runId: String
    public let workflowId: String
    public let runtime: String
    public let status: FabushiWorkflowRunStatus
    public let dryRun: Bool
    public let triggerSource: String
    public let llmTokensUsed: UInt64
    public let stepsExecuted: Int
    public let stepsSkipped: Int
    public let stepsReplayedFromCheckpoint: Int
    public let startedAtMs: Int64
    public let finishedAtMs: Int64?
    public let durationMs: UInt64
    public let stepOutputs: [String: FabushiJSONValue]
    public let traces: [FabushiWorkflowNodeTraceDTO]
    public let pendingTakeover: FabushiTakeoverRequestDTO?
    public let pendingApprovalReason: String?
    public let pendingEventKey: String?
    public let resumeAfterMs: Int64?
    public let nextRunAtMs: Int64?
    public let error: String?

    public var id: String { runId }

    public enum CodingKeys: String, CodingKey {
        case runId = "run_id"
        case workflowId = "workflow_id"
        case runtime
        case status
        case dryRun = "dry_run"
        case triggerSource = "trigger_source"
        case llmTokensUsed = "llm_tokens_used"
        case stepsExecuted = "steps_executed"
        case stepsSkipped = "steps_skipped"
        case stepsReplayedFromCheckpoint = "steps_replayed_from_checkpoint"
        case startedAtMs = "started_at_ms"
        case finishedAtMs = "finished_at_ms"
        case durationMs = "duration_ms"
        case stepOutputs = "step_outputs"
        case traces
        case pendingTakeover = "pending_takeover"
        case pendingApprovalReason = "pending_approval_reason"
        case pendingEventKey = "pending_event_key"
        case resumeAfterMs = "resume_after_ms"
        case nextRunAtMs = "next_run_at_ms"
        case error
        case lastError = "last_error"
    }

    public init(
        runId: String,
        workflowId: String,
        runtime: String = "fabushi_internal",
        status: FabushiWorkflowRunStatus,
        dryRun: Bool = false,
        triggerSource: String = "manual",
        llmTokensUsed: UInt64 = 0,
        stepsExecuted: Int = 0,
        stepsSkipped: Int = 0,
        stepsReplayedFromCheckpoint: Int = 0,
        startedAtMs: Int64 = 0,
        finishedAtMs: Int64? = nil,
        durationMs: UInt64 = 0,
        stepOutputs: [String: FabushiJSONValue] = [:],
        traces: [FabushiWorkflowNodeTraceDTO] = [],
        pendingTakeover: FabushiTakeoverRequestDTO? = nil,
        pendingApprovalReason: String? = nil,
        pendingEventKey: String? = nil,
        resumeAfterMs: Int64? = nil,
        nextRunAtMs: Int64? = nil,
        error: String? = nil
    ) {
        self.runId = runId
        self.workflowId = workflowId
        self.runtime = runtime
        self.status = status
        self.dryRun = dryRun
        self.triggerSource = triggerSource
        self.llmTokensUsed = llmTokensUsed
        self.stepsExecuted = stepsExecuted
        self.stepsSkipped = stepsSkipped
        self.stepsReplayedFromCheckpoint = stepsReplayedFromCheckpoint
        self.startedAtMs = startedAtMs
        self.finishedAtMs = finishedAtMs
        self.durationMs = durationMs
        self.stepOutputs = stepOutputs
        self.traces = traces
        self.pendingTakeover = pendingTakeover
        self.pendingApprovalReason = pendingApprovalReason
        self.pendingEventKey = pendingEventKey
        self.resumeAfterMs = resumeAfterMs
        self.nextRunAtMs = nextRunAtMs
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.runId = try c.decode(String.self, forKey: .runId)
        self.workflowId = (try? c.decodeIfPresent(String.self, forKey: .workflowId)) ?? ""
        self.runtime = (try? c.decodeIfPresent(String.self, forKey: .runtime)) ?? "fabushi_internal"
        self.status = (try? c.decodeIfPresent(FabushiWorkflowRunStatus.self, forKey: .status)) ?? .running
        self.dryRun = (try? c.decodeIfPresent(Bool.self, forKey: .dryRun)) ?? false
        self.triggerSource = (try? c.decodeIfPresent(String.self, forKey: .triggerSource)) ?? "manual"
        self.llmTokensUsed = (try? c.decodeIfPresent(UInt64.self, forKey: .llmTokensUsed)) ?? 0
        let decodedTraces = (try? c.decodeIfPresent([FabushiWorkflowNodeTraceDTO].self, forKey: .traces)) ?? []
        self.traces = decodedTraces
        self.stepsExecuted = (try? c.decodeIfPresent(Int.self, forKey: .stepsExecuted)) ?? decodedTraces.count
        self.stepsSkipped = (try? c.decodeIfPresent(Int.self, forKey: .stepsSkipped)) ?? 0
        self.stepsReplayedFromCheckpoint = (try? c.decodeIfPresent(Int.self, forKey: .stepsReplayedFromCheckpoint)) ?? 0
        let started = (try? c.decodeIfPresent(Int64.self, forKey: .startedAtMs)) ?? 0
        let finished = try? c.decodeIfPresent(Int64.self, forKey: .finishedAtMs)
        self.startedAtMs = started
        self.finishedAtMs = finished
        let computedDuration: UInt64 = finished.flatMap { $0 >= started ? UInt64($0 - started) : nil } ?? 0
        self.durationMs = (try? c.decodeIfPresent(UInt64.self, forKey: .durationMs)) ?? computedDuration
        self.stepOutputs = (try? c.decodeIfPresent([String: FabushiJSONValue].self, forKey: .stepOutputs)) ?? [:]
        self.pendingTakeover = try? c.decodeIfPresent(FabushiTakeoverRequestDTO.self, forKey: .pendingTakeover)
        self.pendingApprovalReason = try? c.decodeIfPresent(String.self, forKey: .pendingApprovalReason)
        self.pendingEventKey = try? c.decodeIfPresent(String.self, forKey: .pendingEventKey)
        self.resumeAfterMs = try? c.decodeIfPresent(Int64.self, forKey: .resumeAfterMs)
        self.nextRunAtMs = try? c.decodeIfPresent(Int64.self, forKey: .nextRunAtMs)
        self.error = (try? c.decodeIfPresent(String.self, forKey: .error))
            ?? (try? c.decodeIfPresent(String.self, forKey: .lastError))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(runId, forKey: .runId)
        try c.encode(workflowId, forKey: .workflowId)
        try c.encode(runtime, forKey: .runtime)
        try c.encode(status, forKey: .status)
        try c.encode(dryRun, forKey: .dryRun)
        try c.encode(triggerSource, forKey: .triggerSource)
        try c.encode(llmTokensUsed, forKey: .llmTokensUsed)
        try c.encode(stepsExecuted, forKey: .stepsExecuted)
        try c.encode(stepsSkipped, forKey: .stepsSkipped)
        try c.encode(stepsReplayedFromCheckpoint, forKey: .stepsReplayedFromCheckpoint)
        try c.encode(startedAtMs, forKey: .startedAtMs)
        try c.encodeIfPresent(finishedAtMs, forKey: .finishedAtMs)
        try c.encode(durationMs, forKey: .durationMs)
        try c.encode(stepOutputs, forKey: .stepOutputs)
        try c.encode(traces, forKey: .traces)
        try c.encodeIfPresent(pendingTakeover, forKey: .pendingTakeover)
        try c.encodeIfPresent(pendingApprovalReason, forKey: .pendingApprovalReason)
        try c.encodeIfPresent(pendingEventKey, forKey: .pendingEventKey)
        try c.encodeIfPresent(resumeAfterMs, forKey: .resumeAfterMs)
        try c.encodeIfPresent(nextRunAtMs, forKey: .nextRunAtMs)
        try c.encodeIfPresent(error, forKey: .error)
    }
}

// MARK: - Schedule Preview, WorkflowRecord & CronJob DTOs

public struct FabushiSchedulePreviewPointDTO: Codable, Sendable, Equatable, Identifiable {
    public let timestampMs: Int64
    public let rfc3339: String
    public let timezone: String

    public var id: String { "\(timestampMs)-\(timezone)" }

    public enum CodingKeys: String, CodingKey {
        case timestampMs = "timestamp_ms"
        case rfc3339
        case timezone
    }

    public init(timestampMs: Int64, rfc3339: String, timezone: String = "UTC") {
        self.timestampMs = timestampMs
        self.rfc3339 = rfc3339
        self.timezone = timezone
    }
}

public struct FabushiSchedulePreviewDTO: Codable, Sendable, Equatable {
    public let schedule: FabushiWorkflowScheduleSpec?
    public let count: Int
    public let runs: [FabushiSchedulePreviewPointDTO]
    public let localFallback: Bool

    public enum CodingKeys: String, CodingKey {
        case schedule
        case count
        case runs
        case localFallback = "local_fallback"
    }

    public init(
        schedule: FabushiWorkflowScheduleSpec? = nil,
        count: Int,
        runs: [FabushiSchedulePreviewPointDTO],
        localFallback: Bool = false
    ) {
        self.schedule = schedule
        self.count = count
        self.runs = runs
        self.localFallback = localFallback
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schedule = try? c.decodeIfPresent(FabushiWorkflowScheduleSpec.self, forKey: .schedule)
        let decodedRuns = (try? c.decodeIfPresent([FabushiSchedulePreviewPointDTO].self, forKey: .runs)) ?? []
        self.runs = decodedRuns
        self.count = (try? c.decodeIfPresent(Int.self, forKey: .count)) ?? decodedRuns.count
        self.localFallback = (try? c.decodeIfPresent(Bool.self, forKey: .localFallback)) ?? false
    }
}

public struct FabushiWorkflowRecordDTO: Codable, Sendable, Equatable, Identifiable {
    public let workflowId: String
    public let name: String
    public let description: String
    public let ownerBotId: String?
    public let ownerUserId: String?
    public let mode: FabushiWorkflowExecutionMode
    public let workflow: FabushiWorkflowDefinition?
    public let schedule: FabushiWorkflowScheduleSpec?
    public let misfirePolicy: FabushiWorkflowMisfirePolicy
    public let enabled: Bool
    public let version: UInt64
    public let createdAtMs: Int64
    public let updatedAtMs: Int64
    public let lastRunId: String?
    public let lastRunStatus: FabushiWorkflowRunStatus?
    public let lastRunAtMs: Int64?
    public let nextRunAtMs: Int64?
    public let nextRunFormatted: String?
    public let runtime: String
    public let runs: [FabushiWorkflowRunDTO]
    public let nextRuns: [FabushiSchedulePreviewPointDTO]

    public var id: String { workflowId }

    public enum CodingKeys: String, CodingKey {
        case id
        case workflowId = "workflow_id"
        case name
        case description
        case ownerBotId = "owner_bot_id"
        case ownerUserId = "owner_user_id"
        case mode
        case executionMode = "execution_mode"
        case workflow
        case schedule
        case misfirePolicy = "misfire_policy"
        case enabled
        case version
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
        case lastRunId = "last_run_id"
        case lastRunStatus = "last_run_status"
        case lastRunAtMs = "last_run_at_ms"
        case nextRunAtMs = "next_run_at_ms"
        case nextRunFormatted = "next_run_formatted"
        case runtime
        case runs
        case nextRuns = "next_runs"
    }

    public init(
        workflowId: String,
        name: String,
        description: String = "",
        ownerBotId: String? = nil,
        ownerUserId: String? = nil,
        mode: FabushiWorkflowExecutionMode = .zeroTokenScript,
        workflow: FabushiWorkflowDefinition? = nil,
        schedule: FabushiWorkflowScheduleSpec? = nil,
        misfirePolicy: FabushiWorkflowMisfirePolicy = .runOnceOnWake(misfireGraceSecs: nil),
        enabled: Bool = true,
        version: UInt64 = 1,
        createdAtMs: Int64 = 0,
        updatedAtMs: Int64 = 0,
        lastRunId: String? = nil,
        lastRunStatus: FabushiWorkflowRunStatus? = nil,
        lastRunAtMs: Int64? = nil,
        nextRunAtMs: Int64? = nil,
        nextRunFormatted: String? = nil,
        runtime: String = "fabushi_internal",
        runs: [FabushiWorkflowRunDTO] = [],
        nextRuns: [FabushiSchedulePreviewPointDTO] = []
    ) {
        self.workflowId = workflowId
        self.name = name
        self.description = description
        self.ownerBotId = ownerBotId
        self.ownerUserId = ownerUserId
        self.mode = mode
        self.workflow = workflow
        self.schedule = schedule
        self.misfirePolicy = misfirePolicy
        self.enabled = enabled
        self.version = version
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
        self.lastRunId = lastRunId
        self.lastRunStatus = lastRunStatus
        self.lastRunAtMs = lastRunAtMs
        self.nextRunAtMs = nextRunAtMs
        self.nextRunFormatted = nextRunFormatted
        self.runtime = runtime
        self.runs = runs
        self.nextRuns = nextRuns
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let wfId = (try? c.decodeIfPresent(String.self, forKey: .workflowId))
            ?? (try? c.decodeIfPresent(String.self, forKey: .id))
            ?? ""
        self.workflowId = wfId
        self.name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? wfId
        self.description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? ""
        self.ownerBotId = try? c.decodeIfPresent(String.self, forKey: .ownerBotId)
        self.ownerUserId = try? c.decodeIfPresent(String.self, forKey: .ownerUserId)
        self.mode = (try? c.decodeIfPresent(FabushiWorkflowExecutionMode.self, forKey: .mode))
            ?? (try? c.decodeIfPresent(FabushiWorkflowExecutionMode.self, forKey: .executionMode))
            ?? .zeroTokenWorkflow
        self.workflow = try? c.decodeIfPresent(FabushiWorkflowDefinition.self, forKey: .workflow)
        self.schedule = try? c.decodeIfPresent(FabushiWorkflowScheduleSpec.self, forKey: .schedule)
        self.misfirePolicy = (try? c.decodeIfPresent(FabushiWorkflowMisfirePolicy.self, forKey: .misfirePolicy))
            ?? .runOnceOnWake(misfireGraceSecs: nil)
        self.enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        self.version = (try? c.decodeIfPresent(UInt64.self, forKey: .version)) ?? 1
        self.createdAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .createdAtMs)) ?? 0
        self.updatedAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .updatedAtMs)) ?? 0
        self.lastRunId = try? c.decodeIfPresent(String.self, forKey: .lastRunId)
        self.lastRunStatus = try? c.decodeIfPresent(FabushiWorkflowRunStatus.self, forKey: .lastRunStatus)
        self.lastRunAtMs = try? c.decodeIfPresent(Int64.self, forKey: .lastRunAtMs)
        self.nextRunAtMs = try? c.decodeIfPresent(Int64.self, forKey: .nextRunAtMs)
        self.nextRunFormatted = try? c.decodeIfPresent(String.self, forKey: .nextRunFormatted)
        self.runtime = (try? c.decodeIfPresent(String.self, forKey: .runtime)) ?? "fabushi_internal"
        self.runs = (try? c.decodeIfPresent([FabushiWorkflowRunDTO].self, forKey: .runs)) ?? []
        self.nextRuns = (try? c.decodeIfPresent([FabushiSchedulePreviewPointDTO].self, forKey: .nextRuns)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(workflowId, forKey: .workflowId)
        try c.encode(name, forKey: .name)
        try c.encode(description, forKey: .description)
        try c.encodeIfPresent(ownerBotId, forKey: .ownerBotId)
        try c.encodeIfPresent(ownerUserId, forKey: .ownerUserId)
        try c.encode(mode, forKey: .mode)
        try c.encodeIfPresent(workflow, forKey: .workflow)
        try c.encodeIfPresent(schedule, forKey: .schedule)
        try c.encode(misfirePolicy, forKey: .misfirePolicy)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(version, forKey: .version)
        try c.encode(createdAtMs, forKey: .createdAtMs)
        try c.encode(updatedAtMs, forKey: .updatedAtMs)
        try c.encodeIfPresent(lastRunId, forKey: .lastRunId)
        try c.encodeIfPresent(lastRunStatus, forKey: .lastRunStatus)
        try c.encodeIfPresent(lastRunAtMs, forKey: .lastRunAtMs)
        try c.encodeIfPresent(nextRunAtMs, forKey: .nextRunAtMs)
        try c.encodeIfPresent(nextRunFormatted, forKey: .nextRunFormatted)
        try c.encode(runtime, forKey: .runtime)
        try c.encode(runs, forKey: .runs)
        try c.encode(nextRuns, forKey: .nextRuns)
    }
}

public struct FabushiCronJobDTO: Codable, Sendable, Equatable, Identifiable {
    public let jobId: String
    public let workflowId: String?
    public let name: String
    public let description: String
    public let schedule: String
    public let timezone: String?
    public let prompt: String
    public let executionMode: FabushiWorkflowExecutionMode
    public let runtime: String
    public let botId: UInt64?
    public let chatId: Int64?
    public let enabled: Bool
    public let version: UInt64
    public let lastRunId: String?
    public let lastRunMs: Int64?
    public let nextRunMs: Int64?
    public let nextRunFormatted: String?
    public let lastStatus: String?
    public let createdAtMs: Int64
    public let updatedAtMs: Int64

    public var id: String { jobId }

    public enum CodingKeys: String, CodingKey {
        case id
        case jobId = "job_id"
        case workflowId = "workflow_id"
        case name
        case description
        case schedule
        case timezone
        case prompt
        case executionMode = "execution_mode"
        case mode
        case runtime
        case botId = "bot_id"
        case chatId = "chat_id"
        case enabled
        case version
        case lastRunId = "last_run_id"
        case lastRunMs = "last_run_ms"
        case nextRunMs = "next_run_ms"
        case nextRunFormatted = "next_run_formatted"
        case lastStatus = "last_status"
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
    }

    public init(
        jobId: String,
        workflowId: String? = nil,
        name: String,
        description: String = "",
        schedule: String,
        timezone: String? = "UTC",
        prompt: String = "",
        executionMode: FabushiWorkflowExecutionMode = .zeroTokenScript,
        runtime: String = "fabushi_internal",
        botId: UInt64? = nil,
        chatId: Int64? = nil,
        enabled: Bool = true,
        version: UInt64 = 1,
        lastRunId: String? = nil,
        lastRunMs: Int64? = nil,
        nextRunMs: Int64? = nil,
        nextRunFormatted: String? = nil,
        lastStatus: String? = nil,
        createdAtMs: Int64 = 0,
        updatedAtMs: Int64 = 0
    ) {
        self.jobId = jobId
        self.workflowId = workflowId ?? jobId
        self.name = name
        self.description = description
        self.schedule = schedule
        self.timezone = timezone
        self.prompt = prompt
        self.executionMode = executionMode
        self.runtime = runtime
        self.botId = botId
        self.chatId = chatId
        self.enabled = enabled
        self.version = version
        self.lastRunId = lastRunId
        self.lastRunMs = lastRunMs
        self.nextRunMs = nextRunMs
        self.nextRunFormatted = nextRunFormatted
        self.lastStatus = lastStatus
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let resolvedId = (try? c.decodeIfPresent(String.self, forKey: .jobId))
            ?? (try? c.decodeIfPresent(String.self, forKey: .id))
            ?? (try? c.decodeIfPresent(String.self, forKey: .workflowId))
            ?? ""
        self.jobId = resolvedId
        self.workflowId = try? c.decodeIfPresent(String.self, forKey: .workflowId)
        self.name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? resolvedId
        self.description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? ""
        self.schedule = (try? c.decodeIfPresent(String.self, forKey: .schedule)) ?? ""
        self.timezone = try? c.decodeIfPresent(String.self, forKey: .timezone)
        self.prompt = (try? c.decodeIfPresent(String.self, forKey: .prompt)) ?? ""
        self.executionMode = (try? c.decodeIfPresent(FabushiWorkflowExecutionMode.self, forKey: .executionMode))
            ?? (try? c.decodeIfPresent(FabushiWorkflowExecutionMode.self, forKey: .mode))
            ?? .zeroTokenScript
        self.runtime = (try? c.decodeIfPresent(String.self, forKey: .runtime)) ?? "fabushi_internal"
        self.botId = try? c.decodeIfPresent(UInt64.self, forKey: .botId)
        self.chatId = try? c.decodeIfPresent(Int64.self, forKey: .chatId)
        self.enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        self.version = (try? c.decodeIfPresent(UInt64.self, forKey: .version)) ?? 1
        self.lastRunId = try? c.decodeIfPresent(String.self, forKey: .lastRunId)
        self.lastRunMs = try? c.decodeIfPresent(Int64.self, forKey: .lastRunMs)
        self.nextRunMs = try? c.decodeIfPresent(Int64.self, forKey: .nextRunMs)
        self.nextRunFormatted = try? c.decodeIfPresent(String.self, forKey: .nextRunFormatted)
        self.lastStatus = try? c.decodeIfPresent(String.self, forKey: .lastStatus)
        self.createdAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .createdAtMs)) ?? 0
        self.updatedAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .updatedAtMs)) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(jobId, forKey: .jobId)
        try c.encodeIfPresent(workflowId, forKey: .workflowId)
        try c.encode(name, forKey: .name)
        try c.encode(description, forKey: .description)
        try c.encode(schedule, forKey: .schedule)
        try c.encodeIfPresent(timezone, forKey: .timezone)
        try c.encode(prompt, forKey: .prompt)
        try c.encode(executionMode, forKey: .executionMode)
        try c.encode(runtime, forKey: .runtime)
        try c.encodeIfPresent(botId, forKey: .botId)
        try c.encodeIfPresent(chatId, forKey: .chatId)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(lastRunId, forKey: .lastRunId)
        try c.encodeIfPresent(lastRunMs, forKey: .lastRunMs)
        try c.encodeIfPresent(nextRunMs, forKey: .nextRunMs)
        try c.encodeIfPresent(nextRunFormatted, forKey: .nextRunFormatted)
        try c.encodeIfPresent(lastStatus, forKey: .lastStatus)
        try c.encode(createdAtMs, forKey: .createdAtMs)
        try c.encode(updatedAtMs, forKey: .updatedAtMs)
    }
}

public enum FabushiWorkflowResumeDecision: Sendable, Equatable {
    case approve(payload: FabushiJSONValue? = nil)
    case reject(reason: String? = nil)
    case takeoverCompleted(payload: FabushiJSONValue? = nil, resumeStepIndex: Int? = nil)
    case eventReceived(payload: FabushiJSONValue? = nil)
    case sleepElapsed

    public var actionTag: String {
        switch self {
        case .approve: return "approve"
        case .reject: return "reject"
        case .takeoverCompleted: return "takeover_completed"
        case .eventReceived: return "event_received"
        case .sleepElapsed: return "sleep_elapsed"
        }
    }
}

public struct FabushiWorkflowValidationIssueDTO: Codable, Sendable, Equatable, Identifiable {
    public let code: String
    public let message: String
    public let nodeId: String?

    public var id: String { "\(code):\(nodeId ?? ""):\(message)" }

    public enum CodingKeys: String, CodingKey {
        case code
        case message
        case nodeId = "node_id"
    }
}

public struct FabushiWorkflowValidationReportDTO: Codable, Sendable, Equatable {
    public let valid: Bool
    public let issues: [FabushiWorkflowValidationIssueDTO]

    public init(valid: Bool, issues: [FabushiWorkflowValidationIssueDTO] = []) {
        self.valid = valid
        self.issues = issues
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.valid = (try? c.decodeIfPresent(Bool.self, forKey: .valid)) ?? false
        self.issues = (try? c.decodeIfPresent([FabushiWorkflowValidationIssueDTO].self, forKey: .issues)) ?? []
    }
}

// MARK: - Envelopes & Presets

public struct FabushiWorkflowListResponse: Codable, Sendable, Equatable {
    public let workflows: [FabushiWorkflowRecordDTO]
    public let total: Int
    public let runtime: String

    public init(workflows: [FabushiWorkflowRecordDTO], total: Int? = nil, runtime: String = "fabushi_internal") {
        self.workflows = workflows
        self.total = total ?? workflows.count
        self.runtime = runtime
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedWorkflows = (try? c.decodeIfPresent([FabushiWorkflowRecordDTO].self, forKey: .workflows)) ?? []
        self.workflows = decodedWorkflows
        self.total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? decodedWorkflows.count
        self.runtime = (try? c.decodeIfPresent(String.self, forKey: .runtime)) ?? "fabushi_internal"
    }
}

public struct FabushiWorkflowRunsListResponse: Codable, Sendable, Equatable {
    public let workflowId: String
    public let runs: [FabushiWorkflowRunDTO]
    public let total: Int

    public enum CodingKeys: String, CodingKey {
        case workflowId = "workflow_id"
        case runs
        case total
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedRuns = (try? c.decodeIfPresent([FabushiWorkflowRunDTO].self, forKey: .runs)) ?? []
        self.workflowId = (try? c.decodeIfPresent(String.self, forKey: .workflowId)) ?? ""
        self.runs = decodedRuns
        self.total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? decodedRuns.count
    }
}

public struct FabushiWorkflowDeleteResponse: Codable, Sendable, Equatable {
    public let deleted: Bool
    public let workflowId: String?
    public let jobId: String?

    public enum CodingKeys: String, CodingKey {
        case deleted
        case workflowId = "workflow_id"
        case jobId = "job_id"
    }
}

public struct FabushiCronListResponse: Codable, Sendable, Equatable {
    public let jobs: [FabushiCronJobDTO]
    public let total: Int

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedJobs = (try? c.decodeIfPresent([FabushiCronJobDTO].self, forKey: .jobs)) ?? []
        self.jobs = decodedJobs
        self.total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? decodedJobs.count
    }
}

public struct FabushiCronPreset: Sendable, Equatable, Identifiable {
    public let id: String
    public let titleEn: String
    public let titleZh: String
    public let expression: String

    public func title(locale: FabushiLocale) -> String {
        locale == .zhHans ? titleZh : titleEn
    }

    public static let allPresets: [FabushiCronPreset] = [
        FabushiCronPreset(id: "every15m", titleEn: "Every 15 min", titleZh: "每 15 分钟", expression: "*/15 * * * *"),
        FabushiCronPreset(id: "hourly", titleEn: "Hourly", titleZh: "每小时", expression: "0 * * * *"),
        FabushiCronPreset(id: "daily9", titleEn: "Daily 09:00", titleZh: "每天 09:00", expression: "0 9 * * *"),
        FabushiCronPreset(id: "weekdays9", titleEn: "Weekdays 09:00", titleZh: "工作日 09:00", expression: "0 9 * * 1-5"),
        FabushiCronPreset(id: "weeklyMon", titleEn: "Weekly Mon", titleZh: "每周一 09:00", expression: "0 9 * * 1"),
        FabushiCronPreset(id: "monthly1", titleEn: "Monthly 1st", titleZh: "每月 1 日 09:00", expression: "0 9 1 * *"),
    ]

    public static let commonTimezones: [String] = [
        "UTC",
        "Asia/Shanghai",
        "Asia/Tokyo",
        "America/Los_Angeles",
        "America/New_York",
        "Europe/London",
        "Europe/Berlin",
    ]
}

public enum FabushiWorkflowsStudioTab: String, CaseIterable, Sendable, Equatable, Identifiable {
    case workflows
    case runs
    case schedules

    public var id: String { rawValue }

    public func title(locale: FabushiLocale) -> String {
        switch self {
        case .workflows: return FabushiWorkflowsStrings.text("wf.tab.workflows", locale: locale)
        case .runs: return FabushiWorkflowsStrings.text("wf.tab.runs", locale: locale)
        case .schedules: return FabushiWorkflowsStrings.text("wf.tab.schedules", locale: locale)
        }
    }
}

public enum FabushiWorkflowModeFilter: String, CaseIterable, Sendable, Equatable, Identifiable {
    case all
    case zeroToken
    case hybrid

    public var id: String { rawValue }

    public func title(locale: FabushiLocale) -> String {
        switch self {
        case .all: return FabushiWorkflowsStrings.text("wf.filter.all", locale: locale)
        case .zeroToken: return FabushiWorkflowsStrings.text("wf.filter.zeroToken", locale: locale)
        case .hybrid: return FabushiWorkflowsStrings.text("wf.filter.hybrid", locale: locale)
        }
    }
}

// MARK: - Canonical Contract Typealiases

public typealias WorkflowDefinition = FabushiWorkflowDefinition
public typealias RunOp = FabushiWorkflowRunOp
public typealias WorkflowRun = FabushiWorkflowRunDTO
public typealias WorkflowRunStatus = FabushiWorkflowRunStatus
public typealias TakeoverRequest = FabushiTakeoverRequestDTO
public typealias HumanCheckpoint = FabushiTakeoverRequestDTO
public typealias CronJob = FabushiCronJobDTO
public typealias SchedulePreview = FabushiSchedulePreviewDTO
