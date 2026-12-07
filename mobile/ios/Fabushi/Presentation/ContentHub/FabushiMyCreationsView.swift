import SwiftUI

/// Native Apple HIG workspace for managing personal cloud Creations (`Books`, `Music`, `Games`,
/// `Mini Apps`) including create/edit sheets, sync revision tracking, submit-for-review / publish /
/// unpublish lifecycle controls, and review audit trail inspection.
@MainActor
public struct FabushiMyCreationsView: View {
    public let coordinator: FabushiCoordinator
    public let router: ShellNavigationRouter

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    @State private var viewModel: FabushiContentHubViewModel
    private let ownsViewModel: Bool
    @State private var isEditorPresented = false
    @State private var editingCreation: FabushiUserCreationDto? = nil
    @State private var auditCreationId: String? = nil
    @State private var didLoad = false

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var isZhHans: Bool { theme.locale == .zhHans }

    public init(
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        viewModel: FabushiContentHubViewModel? = nil
    ) {
        self.coordinator = coordinator
        self.router = router
        self.ownsViewModel = (viewModel == nil)
        self._viewModel = State(
            initialValue: viewModel
                ?? FabushiContentHubViewModel(
                    coordinator: coordinator,
                    router: router,
                    initialCategory: "creations"
                )
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            statusFilterStrip
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(theme.surfaceTopBar)

            Divider().overlay(theme.separatorHairline)

            List {
                Section {
                    HStack {
                        Label(
                            isZhHans
                                ? "云端修订版本 r\(viewModel.latestSyncRevision)"
                                : "Cloud Revision r\(viewModel.latestSyncRevision)",
                            systemImage: "icloud.and.arrow.up"
                        )
                        .fabushiFont(.caption)
                        .foregroundStyle(theme.textSecondary)

                        Spacer()

                        Button {
                            Task { await viewModel.syncMyCreations() }
                        } label: {
                            Label(isZhHans ? "同步" : "Sync", systemImage: "arrow.triangle.2.circlepath")
                                .fabushiFont(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(theme.accentColor)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fabushi.v271.creations.syncButton")
                    }
                }

                if viewModel.filteredMyCreations.isEmpty {
                    FabushiEmptyStateView(
                        title: isZhHans ? "还没有个人创作" : "No Creations Yet",
                        systemImage: "square.stack.3d.up",
                        descriptionText: isZhHans
                            ? "创建图书、音乐、游戏或小程序草稿，并一键提交审核发布。"
                            : "Create drafts for books, music, games, or mini apps and submit them for review.",
                        accessibilityID: "fabushi.v271.creations.empty"
                    )
                    .listRowBackground(Color.clear)
                } else {
                    Section(isZhHans ? "我的作品" : "Your Creations") {
                        ForEach(viewModel.filteredMyCreations) { creation in
                            creationRow(creation)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .refreshable {
                await viewModel.loadMyCreations()
            }
        }
        .background(theme.surfacePrimary)
        .navigationTitle(isZhHans ? "我的创作" : "My Creations")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingCreation = nil
                    isEditorPresented = true
                } label: {
                    Image(systemName: "plus")
                        .fabushiFont(.headline)
                        .foregroundStyle(theme.accentColor)
                        .fabushiMinimumTouchTarget()
                }
                .accessibilityLabel(isZhHans ? "新建创作" : "New Creation")
                .accessibilityIdentifier("fabushi.v271.creations.newButton")
            }
        }
        .sheet(isPresented: $isEditorPresented) {
            FabushiCreationEditorSheet(
                viewModel: viewModel,
                existingCreation: editingCreation
            )
            .environment(theme)
        }
        .sheet(
            isPresented: Binding(
                get: { auditCreationId != nil },
                set: { if !$0 { auditCreationId = nil } }
            )
        ) {
            if let cid = auditCreationId {
                NavigationStack {
                    auditTrailSheet(creationId: cid)
                        .environment(theme)
                }
            }
        }
        .task {
            guard !didLoad else { return }
            didLoad = true
            await viewModel.loadMyCreations()
        }
        .onDisappear {
            if ownsViewModel {
                viewModel.detachLifecycleHooks()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.creations.root")
    }

    private var statusFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill(title: isZhHans ? "全部" : "All", active: viewModel.creationsStatusFilter == nil) {
                    viewModel.creationsStatusFilter = nil
                }
                ForEach(FabushiCreationReviewStatus.allCases) { status in
                    filterPill(
                        title: status.displayTitle(isZhHans: isZhHans),
                        active: viewModel.creationsStatusFilter == status
                    ) {
                        viewModel.creationsStatusFilter = status
                    }
                }
            }
        }
    }

    private func filterPill(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .fabushiFont(.caption)
                .fontWeight(active ? .semibold : .regular)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(active ? theme.accentForegroundColor : theme.textPrimary)
                .background(active ? theme.accentColor : theme.surfaceInput, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func creationRow(_ creation: FabushiUserCreationDto) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: creation.kind.systemImage)
                    .foregroundStyle(theme.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(creation.title)
                        .fabushiFont(.headline)
                        .foregroundStyle(theme.textPrimary)
                    Text("\(creation.kind.displayTitle(isZhHans: isZhHans)) · r\(creation.cloudRevision) · \(creation.visibility.displayTitle(isZhHans: isZhHans))")
                        .fabushiFont(.caption2)
                        .foregroundStyle(theme.textMuted)
                }
                Spacer()
                Text(creation.reviewStatus.displayTitle(isZhHans: isZhHans))
                    .fabushiFont(.caption2)
                    .fontWeight(.semibold)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundStyle(badgeColor(for: creation.reviewStatus))
                    .background(badgeColor(for: creation.reviewStatus).opacity(0.14), in: Capsule())
            }

            if !creation.summary.isEmpty {
                Text(creation.summary)
                    .fabushiFont(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
            }

            if let rejection = creation.rejectionReason, !rejection.isEmpty {
                Text(rejection)
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.destructiveColor)
            }

            HStack(spacing: 10) {
                Button(isZhHans ? "编辑" : "Edit") {
                    editingCreation = creation
                    isEditorPresented = true
                }
                .fabushiFont(.caption)
                .foregroundStyle(theme.accentColor)
                .buttonStyle(.plain)

                if creation.reviewStatus == .draft || creation.reviewStatus == .rejected || creation.reviewStatus == .unpublished {
                    Button(isZhHans ? "提交发布" : "Publish") {
                        Task { _ = await viewModel.submitCreationForReview(id: creation.creationId) }
                    }
                    .fabushiFont(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.successColor)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("fabushi.v271.creations.publish.\(creation.creationId)")
                } else if creation.reviewStatus == .pendingReview {
                    Button(isZhHans ? "撤回审核" : "Withdraw") {
                        Task { _ = await viewModel.withdrawCreationReview(id: creation.creationId) }
                    }
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.warningColor)
                    .buttonStyle(.plain)
                } else if creation.reviewStatus == .published {
                    Button(isZhHans ? "下架" : "Unpublish") {
                        Task { _ = await viewModel.unpublishCreation(id: creation.creationId) }
                    }
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.warningColor)
                    .buttonStyle(.plain)
                }

                Button(isZhHans ? "审核记录" : "Audit") {
                    auditCreationId = creation.creationId
                }
                .fabushiFont(.caption)
                .foregroundStyle(theme.textSecondary)
                .buttonStyle(.plain)
                .accessibilityIdentifier("fabushi.v271.creations.audit.\(creation.creationId)")

                Spacer()

                Button(role: .destructive) {
                    Task { _ = await viewModel.deleteCreation(id: creation.creationId) }
                } label: {
                    Image(systemName: "trash")
                        .fabushiFont(.caption)
                        .foregroundStyle(theme.destructiveColor)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("fabushi.v271.creations.row.\(creation.creationId)")
    }

    private func badgeColor(for status: FabushiCreationReviewStatus) -> Color {
        switch status {
        case .published: return theme.successColor
        case .pendingReview: return theme.warningColor
        case .rejected: return theme.destructiveColor
        case .draft, .unpublished: return theme.textSecondary
        }
    }

    private func auditTrailSheet(creationId: String) -> some View {
        List {
            if viewModel.activeAuditTrail.isEmpty {
                FabushiEmptyStateView(
                    title: isZhHans ? "暂无审核记录" : "No Audit Entries",
                    systemImage: "clock.arrow.circlepath",
                    descriptionText: isZhHans ? "提交或变更状态后将记录在此。" : "Review lifecycle transitions appear here.",
                    accessibilityID: "fabushi.v271.creations.auditEmpty"
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(viewModel.activeAuditTrail) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.action)
                                .fabushiFont(.headline)
                                .foregroundStyle(theme.textPrimary)
                            Spacer()
                            Text("\(entry.fromStatus.rawValue) → \(entry.toStatus.rawValue)")
                                .fabushiFont(.caption)
                                .foregroundStyle(theme.accentColor)
                        }
                        if let notes = entry.notes, !notes.isEmpty {
                            Text(notes)
                                .fabushiFont(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                        if let reason = entry.reason, !reason.isEmpty {
                            Text(reason)
                                .fabushiFont(.footnote)
                                .foregroundStyle(theme.destructiveColor)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle(isZhHans ? "审核轨迹" : "Review Audit Trail")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isZhHans ? "完成" : "Done") {
                    auditCreationId = nil
                }
            }
        }
        .task(id: creationId) {
            await viewModel.loadCreationAudit(id: creationId)
        }
    }
}

// MARK: - Create / Edit Creation Sheet

@MainActor
private struct FabushiCreationEditorSheet: View {
    @Bindable var viewModel: FabushiContentHubViewModel
    let existingCreation: FabushiUserCreationDto?

    @Environment(\.dismiss) private var dismiss
    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?

    @State private var kind: FabushiCreationKind
    @State private var title: String
    @State private var subtitle: String
    @State private var summary: String
    @State private var authorName: String
    @State private var visibility: FabushiCreationVisibility

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var isZhHans: Bool { theme.locale == .zhHans }

    init(viewModel: FabushiContentHubViewModel, existingCreation: FabushiUserCreationDto?) {
        self.viewModel = viewModel
        self.existingCreation = existingCreation
        self._kind = State(initialValue: existingCreation?.kind ?? .book)
        self._title = State(initialValue: existingCreation?.title ?? "")
        self._subtitle = State(initialValue: existingCreation?.subtitle ?? "")
        self._summary = State(initialValue: existingCreation?.summary ?? "")
        self._authorName = State(initialValue: existingCreation?.authorDisplayName ?? "Creator")
        self._visibility = State(initialValue: existingCreation?.visibility ?? .private)
    }

    private var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if existingCreation == nil {
                    Section(isZhHans ? "内容类型" : "Type") {
                        Picker(isZhHans ? "分类" : "Kind", selection: $kind) {
                            ForEach(FabushiCreationKind.allCases) { k in
                                Text(k.displayTitle(isZhHans: isZhHans)).tag(k)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section(isZhHans ? "基本信息" : "Details") {
                    TextField(isZhHans ? "标题" : "Title", text: $title)
                        .accessibilityIdentifier("fabushi.v271.creations.editor.titleField")
                    TextField(isZhHans ? "副标题 (可选)" : "Subtitle (optional)", text: $subtitle)
                    TextField(isZhHans ? "作者署名" : "Author display name", text: $authorName)
                    TextField(isZhHans ? "简介" : "Summary", text: $summary, axis: .vertical)
                        .lineLimit(3...6)
                        .accessibilityIdentifier("fabushi.v271.creations.editor.summaryField")
                }

                Section(isZhHans ? "可见性" : "Visibility") {
                    Picker(isZhHans ? "可见范围" : "Visibility", selection: $visibility) {
                        ForEach(FabushiCreationVisibility.allCases) { vis in
                            Text(vis.displayTitle(isZhHans: isZhHans)).tag(vis)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle(
                existingCreation == nil
                    ? (isZhHans ? "新建创作" : "New Creation")
                    : (isZhHans ? "编辑创作" : "Edit Creation")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isZhHans ? "取消" : "Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isZhHans ? "保存" : "Save") {
                        Task {
                            let saved: FabushiUserCreationDto?
                            if let existing = existingCreation {
                                saved = await viewModel.updateCreation(
                                    id: existing.creationId,
                                    title: title,
                                    subtitle: subtitle,
                                    summary: summary,
                                    visibility: visibility,
                                    expectedRevision: existing.cloudRevision
                                )
                            } else {
                                saved = await viewModel.createCreation(
                                    kind: kind,
                                    title: title,
                                    subtitle: subtitle,
                                    summary: summary,
                                    authorDisplayName: authorName,
                                    visibility: visibility
                                )
                            }
                            if saved != nil {
                                dismiss()
                            }
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(!isValid || viewModel.isSubmitting)
                    .accessibilityIdentifier("fabushi.v271.creations.editor.saveButton")
                }
            }
        }
    }
}
