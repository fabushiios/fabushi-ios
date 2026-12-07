import SwiftUI

/// Unified Apple App Store / Content Hub view featuring category pills (**Marketplace**,
/// **Mini App Store**, **Books**, **Music**, **Games**), featured hero carousel, search, item
/// detail sheet with reviews/ratings/leaderboard/`my-states` library toggle, and launch `.fapp` /
/// Mini App CTA routing cleanly through `ShellNavigationRouter`.
@MainActor
public struct FabushiContentHubView: View {
    public let initialCategory: String?
    public let initialItemId: String?
    public let coordinator: FabushiCoordinator
    public let router: ShellNavigationRouter

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    @State private var viewModel: FabushiContentHubViewModel
    private let ownsViewModel: Bool
    @State private var selectedItemForSheet: FabushiPublicCatalogItemDto? = nil
    @State private var isMyCreationsPresented = false
    @State private var didBootstrap = false

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var isZhHans: Bool { theme.locale == .zhHans }

    public init(
        initialCategory: String? = nil,
        itemId: String? = nil,
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        viewModel: FabushiContentHubViewModel? = nil
    ) {
        self.initialCategory = initialCategory
        self.initialItemId = itemId
        self.coordinator = coordinator
        self.router = router
        self.ownsViewModel = (viewModel == nil)
        self._viewModel = State(
            initialValue: viewModel
                ?? FabushiContentHubViewModel(
                    coordinator: coordinator,
                    router: router,
                    initialCategory: initialCategory
                )
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            categoryPillBar
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(theme.surfaceTopBar)

            Divider().overlay(theme.separatorHairline)

            if let errorMessage = viewModel.errorMessage {
                errorBanner(errorMessage)
            }

            if viewModel.isServingCachedData {
                cachedIndicatorBanner
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    searchBar
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                    if viewModel.selectedCategory != .marketplace && !viewModel.featuredItems.isEmpty {
                        featuredHeroCarousel
                    }

                    categoryContentBody
                }
                .padding(.bottom, 28)
            }
            .refreshable {
                await viewModel.loadMyStates()
                await viewModel.loadCategory(viewModel.selectedCategory)
            }
        }
        .background(theme.surfacePrimary)
        .navigationTitle(isZhHans ? "内容中心" : "Content Hub")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isMyCreationsPresented = true
                } label: {
                    Label(isZhHans ? "我的创作" : "My Creations", systemImage: "square.stack.3d.up.fill")
                        .fabushiFont(.subheadline)
                }
                .accessibilityIdentifier("fabushi.v271.contentHub.myCreationsButton")
            }
        }
        .sheet(item: $selectedItemForSheet) { item in
            NavigationStack {
                FabushiContentHubItemDetailSheet(item: item, viewModel: viewModel)
                    .environment(theme)
            }
        }
        .sheet(isPresented: $isMyCreationsPresented) {
            NavigationStack {
                FabushiMyCreationsView(
                    coordinator: coordinator,
                    router: router,
                    viewModel: viewModel
                )
                .environment(theme)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(isZhHans ? "完成" : "Done") {
                            isMyCreationsPresented = false
                        }
                    }
                }
            }
        }
        .task {
            guard !didBootstrap else { return }
            didBootstrap = true
            await viewModel.bootstrap(initialCategory: initialCategory, itemId: initialItemId)
            if viewModel.isShowingMyCreations {
                isMyCreationsPresented = true
            }
            if let detail = viewModel.activeDetailItem {
                selectedItemForSheet = detail
            }
        }
        .onDisappear {
            if ownsViewModel {
                viewModel.detachLifecycleHooks()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.contentHub.root")
    }

    // MARK: - Category Pills & Search

    private var categoryPillBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FabushiContentHubCategory.allCases) { category in
                    let active = viewModel.selectedCategory == category
                    Button {
                        viewModel.selectedCategory = category
                        Task { await viewModel.loadCategory(category) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: category.systemImage)
                                .fabushiFont(.caption)
                            Text(category.displayTitle(isZhHans: isZhHans))
                                .fabushiFont(.subheadline)
                                .fontWeight(active ? .semibold : .regular)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(minHeight: FabushiLayoutMetrics.minTouchTarget)
                        .foregroundStyle(active ? theme.accentForegroundColor : theme.textPrimary)
                        .background(
                            active ? theme.accentColor : theme.surfaceInput,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("fabushi.v271.contentHub.category.\(category.rawValue)")
                }
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(theme.textSecondary)
            TextField(
                isZhHans ? "搜索应用、图书、音乐、游戏..." : "Search apps, books, music, games...",
                text: Binding(
                    get: { viewModel.searchQuery },
                    set: { viewModel.searchQuery = $0 }
                )
            )
            .fabushiFont(.body)
            .submitLabel(.search)
            .onSubmit {
                Task { await viewModel.loadCategory(viewModel.selectedCategory) }
            }
            .accessibilityIdentifier("fabushi.v271.contentHub.searchField")

            if !viewModel.searchQuery.isEmpty {
                Button {
                    viewModel.searchQuery = ""
                    Task { await viewModel.loadCategory(viewModel.selectedCategory, query: "") }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(theme.textMuted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.searchCornerRadius, style: .continuous))
    }

    // MARK: - Featured Hero Carousel

    private var featuredHeroCarousel: some View {
        VStack(alignment: .leading, spacing: 10) {
            FabushiSectionHeader(isZhHans ? "编辑精选" : "Featured")
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(viewModel.featuredItems) { item in
                        Button {
                            selectedItemForSheet = item
                        } label: {
                            heroCard(for: item)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fabushi.v271.contentHub.hero.\(item.creationId)")
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func heroCard(for item: FabushiPublicCatalogItemDto) -> some View {
        let startRGB = FabushiColorHex.parse(item.cover.gradientStartHex, allowShortRGB: true) ?? 0x1D4ED8
        let endRGB = FabushiColorHex.parse(item.cover.gradientEndHex, allowShortRGB: true) ?? 0x0F172A

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.cover.iconEmoji)
                    .fabushiFont(.title2)
                Spacer()
                Text(item.kind.displayTitle(isZhHans: isZhHans).uppercased())
                    .fabushiFont(.caption2)
                    .fontWeight(.bold)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.22), in: Capsule())
                    .foregroundStyle(Color.white)
            }

            Spacer(minLength: 10)

            Text(item.title)
                .fabushiFont(.title3)
                .foregroundStyle(Color.white)
                .lineLimit(2)

            Text(item.summary)
                .fabushiFont(.caption)
                .foregroundStyle(Color.white.opacity(0.88))
                .lineLimit(2)

            HStack {
                Text(item.authorDisplayName)
                    .fabushiFont(.caption2)
                    .foregroundStyle(Color.white.opacity(0.75))
                Spacer()
                if item.ratingCount > 0 {
                    Label(String(format: "%.1f", item.ratingAvg), systemImage: "star.fill")
                        .fabushiFont(.caption2)
                        .foregroundStyle(Color.yellow)
                }
            }
        }
        .padding(16)
        .frame(width: 280, height: 170, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(fabushiHex: startRGB), Color(fabushiHex: endRGB)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    // MARK: - Category Content Body

    @ViewBuilder
    private var categoryContentBody: some View {
        if viewModel.isLoading && isCategoryEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
        } else {
            switch viewModel.selectedCategory {
            case .marketplace:
                marketplaceSection
            case .miniAppStore:
                miniAppStoreSection
            case .books, .music, .games:
                catalogItemsSection
            }
        }
    }

    private var isCategoryEmpty: Bool {
        switch viewModel.selectedCategory {
        case .marketplace:
            return viewModel.marketplaceApps.isEmpty
        case .miniAppStore:
            return viewModel.catalogItems.isEmpty && viewModel.miniApps.isEmpty
        case .books, .music, .games:
            return viewModel.catalogItems.isEmpty
        }
    }

    private var marketplaceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            FabushiSectionHeader(isZhHans ? "连接器与扩展市场" : "Connectors & Marketplace")
                .padding(.horizontal, 16)

            if viewModel.marketplaceApps.isEmpty {
                FabushiEmptyStateView(
                    title: isZhHans ? "暂无市场项目" : "No Marketplace Apps",
                    systemImage: "bag",
                    descriptionText: isZhHans ? "下拉刷新以加载最新官方与社区连接器。" : "Pull to refresh marketplace connectors.",
                    accessibilityID: "fabushi.v271.contentHub.emptyMarketplace"
                )
            } else {
                let connectedIds = Set(viewModel.marketplaceConnections.map(\.appId))
                LazyVStack(spacing: 10) {
                    ForEach(viewModel.marketplaceApps) { app in
                        let isConnected = connectedIds.contains(app.appId)
                        let brandRGB = FabushiColorHex.parse(app.brandHex, allowShortRGB: true) ?? 0x0A84FF

                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(fabushiHex: brandRGB))
                                .frame(width: 48, height: 48)
                                .overlay {
                                    Text(String(app.name.prefix(1)).uppercased())
                                        .fabushiFont(.headline)
                                        .foregroundStyle(Color.white)
                                }

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Text(app.name)
                                        .fabushiFont(.headline)
                                        .foregroundStyle(theme.textPrimary)
                                    if app.verified {
                                        Image(systemName: "checkmark.seal.fill")
                                            .fabushiFont(.caption2)
                                            .foregroundStyle(theme.accentColor)
                                    }
                                }
                                Text(isZhHans ? (app.zhTagline ?? app.tagline) : app.tagline)
                                    .fabushiFont(.caption)
                                    .foregroundStyle(theme.textSecondary)
                                    .lineLimit(2)
                                Text("\(app.category) · v\(app.version) · \(app.installCount)")
                                    .fabushiFont(.caption2)
                                    .foregroundStyle(theme.textMuted)
                            }

                            Spacer(minLength: 6)

                            Text(
                                isConnected
                                    ? (isZhHans ? "已连接" : "Connected")
                                    : (isZhHans ? "可用" : "Available")
                            )
                            .fabushiFont(.caption2)
                            .fontWeight(.semibold)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .foregroundStyle(isConnected ? theme.successColor : theme.accentColor)
                            .background(
                                (isConnected ? theme.successColor : theme.accentColor).opacity(0.14),
                                in: Capsule()
                            )
                        }
                        .padding(14)
                        .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(theme.hairlineBorder, lineWidth: 0.5)
                        )
                        .padding(.horizontal, 16)
                    }
                }
            }
        }
    }

    private var miniAppStoreSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !viewModel.miniApps.isEmpty {
                FabushiSectionHeader(isZhHans ? "在线小程序" : "Mini Apps")
                    .padding(.horizontal, 16)

                LazyVStack(spacing: 10) {
                    ForEach(viewModel.miniApps) { miniApp in
                        HStack(spacing: 12) {
                            Image(systemName: "app.badge.fill")
                                .fabushiFont(.title2)
                                .foregroundStyle(theme.accentColor)
                                .frame(width: 48, height: 48)
                                .background(theme.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(miniApp.title)
                                    .fabushiFont(.headline)
                                    .foregroundStyle(theme.textPrimary)
                                Text("@\(miniApp.botUsername)")
                                    .fabushiFont(.caption)
                                    .foregroundStyle(theme.textMuted)
                                if !miniApp.description.isEmpty {
                                    Text(miniApp.description)
                                        .fabushiFont(.caption)
                                        .foregroundStyle(theme.textSecondary)
                                        .lineLimit(2)
                                }
                            }

                            Spacer(minLength: 8)

                            Button {
                                viewModel.launchMiniApp(miniApp)
                            } label: {
                                Text(isZhHans ? "打开" : "Open")
                                    .fabushiFont(.caption)
                                    .fontWeight(.semibold)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .foregroundStyle(theme.accentForegroundColor)
                                    .background(theme.accentColor, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("fabushi.v271.contentHub.launchMiniApp.\(miniApp.shortName)")
                        }
                        .padding(14)
                        .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(theme.hairlineBorder, lineWidth: 0.5)
                        )
                        .padding(.horizontal, 16)
                    }
                }
            }

            if !viewModel.catalogItems.isEmpty {
                FabushiSectionHeader(isZhHans ? "可离线运行 .fapp 应用" : "Installable .fapp Apps")
                    .padding(.horizontal, 16)
                catalogItemsList
            } else if viewModel.miniApps.isEmpty {
                FabushiEmptyStateView(
                    title: isZhHans ? "暂无小程序" : "No Mini Apps Available",
                    systemImage: "app.dashed",
                    descriptionText: isZhHans ? "下拉刷新以同步小程序商店目录。" : "Pull to refresh the Mini App Store catalog.",
                    accessibilityID: "fabushi.v271.contentHub.emptyApps"
                )
            }
        }
    }

    private var catalogItemsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            FabushiSectionHeader(viewModel.selectedCategory.displayTitle(isZhHans: isZhHans))
                .padding(.horizontal, 16)

            if viewModel.catalogItems.isEmpty {
                FabushiEmptyStateView(
                    title: isZhHans ? "暂无内容" : "No Items Found",
                    systemImage: viewModel.selectedCategory.systemImage,
                    descriptionText: isZhHans ? "请尝试调整搜索词或下拉刷新。" : "Try another query or pull to refresh.",
                    accessibilityID: "fabushi.v271.contentHub.emptyCategory"
                )
            } else {
                catalogItemsList
            }
        }
    }

    private var catalogItemsList: some View {
        LazyVStack(spacing: 10) {
            ForEach(viewModel.catalogItems) { item in
                let state = viewModel.userStatesById[item.creationId]
                let startRGB = FabushiColorHex.parse(item.cover.gradientStartHex, allowShortRGB: true) ?? 0x1D4ED8
                let endRGB = FabushiColorHex.parse(item.cover.gradientEndHex, allowShortRGB: true) ?? 0x0F172A

                HStack(spacing: 12) {
                    Button {
                        selectedItemForSheet = item
                    } label: {
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color(fabushiHex: startRGB), Color(fabushiHex: endRGB)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 54, height: 54)
                                .overlay {
                                    Text(item.cover.iconEmoji)
                                        .fabushiFont(.title3)
                                }

                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .fabushiFont(.headline)
                                    .foregroundStyle(theme.textPrimary)
                                    .lineLimit(1)
                                Text(item.summary)
                                    .fabushiFont(.caption)
                                    .foregroundStyle(theme.textSecondary)
                                    .lineLimit(2)
                                HStack(spacing: 8) {
                                    Text(item.authorDisplayName)
                                        .fabushiFont(.caption2)
                                        .foregroundStyle(theme.textMuted)
                                    if item.ratingCount > 0 {
                                        Label(
                                            "\(String(format: "%.1f", item.ratingAvg)) (\(item.ratingCount))",
                                            systemImage: "star.fill"
                                        )
                                        .fabushiFont(.caption2)
                                        .foregroundStyle(theme.warningColor)
                                    }
                                    if let state, state.inLibrary {
                                        Text(
                                            state.progressPercent > 0
                                                ? "\(Int(state.progressPercent.rounded()))%"
                                                : (isZhHans ? "已收藏" : "Saved")
                                        )
                                        .fabushiFont(.caption2)
                                        .fontWeight(.semibold)
                                        .foregroundStyle(theme.accentColor)
                                    }
                                }
                            }
                            Spacer(minLength: 6)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if item.kind == .app {
                        Button {
                            viewModel.launchCatalogApp(item)
                        } label: {
                            Text(isZhHans ? "启动" : "Launch")
                                .fabushiFont(.caption)
                                .fontWeight(.semibold)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .foregroundStyle(theme.accentForegroundColor)
                                .background(theme.accentColor, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fabushi.v271.contentHub.launchItem.\(item.creationId)")
                    } else {
                        Image(systemName: "chevron.right")
                            .fabushiFont(.caption)
                            .foregroundStyle(theme.textMuted)
                    }
                }
                .padding(14)
                .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 0.5)
                )
                .padding(.horizontal, 16)
                .accessibilityIdentifier("fabushi.v271.contentHub.item.\(item.creationId)")
            }
        }
    }

    private var cachedIndicatorBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(theme.warningColor)
            Text(isZhHans ? "正在显示离线缓存目录" : "Showing offline cached catalog")
                .fabushiFont(.caption)
                .foregroundStyle(theme.textSecondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(theme.warningColor.opacity(0.12))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.destructiveColor)
            Text(FabushiToastController.sanitizeSingleLine(message, maxLength: 140))
                .fabushiFont(.caption)
                .foregroundStyle(theme.textPrimary)
            Spacer()
            Button {
                viewModel.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .fabushiFont(.caption2)
                    .foregroundStyle(theme.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(theme.destructiveColor.opacity(0.14))
    }
}

// MARK: - Item Detail Sheet (My-States, Launch .fapp / Mini App, Reviews & Leaderboard)

@MainActor
public struct FabushiContentHubItemDetailSheet: View {
    public let item: FabushiPublicCatalogItemDto
    @Bindable public var viewModel: FabushiContentHubViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?

    @State private var reviewRating: Int = 5
    @State private var reviewTitle: String = ""
    @State private var reviewBody: String = ""
    @State private var scoreInput: String = ""

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var isZhHans: Bool { theme.locale == .zhHans }

    private var itemState: FabushiUserCreationStateDto? {
        viewModel.userStatesById[item.creationId]
    }

    private var defaultStatusTag: String {
        switch item.kind {
        case .book: return "reading"
        case .music: return "playing"
        case .game: return "playing"
        case .app: return "installed"
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard
                actionButtons
                reviewsSection
                if item.kind == .game {
                    leaderboardSection
                }
            }
            .padding(16)
        }
        .background(theme.surfacePrimary)
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isZhHans ? "关闭" : "Close") {
                    dismiss()
                }
            }
        }
        .task(id: item.creationId) {
            await viewModel.loadItemDetail(creationId: item.creationId)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.contentHub.detailSheet")
    }

    private var headerCard: some View {
        let startRGB = FabushiColorHex.parse(item.cover.gradientStartHex, allowShortRGB: true) ?? 0x1D4ED8
        let endRGB = FabushiColorHex.parse(item.cover.gradientEndHex, allowShortRGB: true) ?? 0x0F172A

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(fabushiHex: startRGB), Color(fabushiHex: endRGB)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 68, height: 68)
                    .overlay {
                        Text(item.cover.iconEmoji)
                            .fabushiFont(.largeTitle)
                    }

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .fabushiFont(.title3)
                        .foregroundStyle(theme.textPrimary)
                    Text(item.authorDisplayName)
                        .fabushiFont(.subheadline)
                        .foregroundStyle(theme.textSecondary)
                    HStack(spacing: 8) {
                        let displayedRating = viewModel.activeRatingAvg > 0 ? viewModel.activeRatingAvg : item.ratingAvg
                        let displayedCount = max(viewModel.activeRatingCount, item.ratingCount)
                        Label(
                            "\(String(format: "%.1f", displayedRating)) (\(displayedCount))",
                            systemImage: "star.fill"
                        )
                        .fabushiFont(.caption)
                        .foregroundStyle(theme.warningColor)
                        Text("v\(item.publishedVersion) · \(item.ageRating)")
                            .fabushiFont(.caption)
                            .foregroundStyle(theme.textMuted)
                    }
                }
                Spacer()
            }

            Text(item.summary)
                .fabushiFont(.body)
                .foregroundStyle(theme.textPrimary)
        }
        .padding(14)
        .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var actionButtons: some View {
        HStack(spacing: 10) {
            let saved = itemState?.inLibrary ?? false
            Button {
                Task {
                    _ = await viewModel.toggleLibraryState(
                        creationId: item.creationId,
                        statusLabel: defaultStatusTag
                    )
                }
            } label: {
                Label(
                    saved
                        ? (isZhHans ? "已在内容库" : "In Library")
                        : (isZhHans ? "加入内容库" : "Save to Library"),
                    systemImage: saved ? "bookmark.fill" : "bookmark"
                )
                .fabushiFont(.subheadline)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity, minHeight: FabushiLayoutMetrics.minTouchTarget)
                .foregroundStyle(saved ? theme.accentColor : theme.textPrimary)
                .background(saved ? theme.accentColor.opacity(0.15) : theme.surfaceInput, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("fabushi.v271.contentHub.detail.libraryToggle")

            if item.kind == .app {
                Button {
                    dismiss()
                    viewModel.launchCatalogApp(item)
                } label: {
                    Label(isZhHans ? "启动小程序" : "Launch App", systemImage: "play.fill")
                        .fabushiFont(.subheadline)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: FabushiLayoutMetrics.minTouchTarget)
                        .foregroundStyle(theme.accentForegroundColor)
                        .background(theme.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("fabushi.v271.contentHub.detail.launchAppButton")
            }
        }
    }

    private var reviewsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            FabushiSectionHeader(isZhHans ? "评分与评论" : "Ratings & Reviews")

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            reviewRating = star
                        } label: {
                            Image(systemName: star <= reviewRating ? "star.fill" : "star")
                                .foregroundStyle(star <= reviewRating ? theme.warningColor : theme.textMuted)
                                .fabushiFont(.title3)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }

                TextField(isZhHans ? "标题 (可选)" : "Title (optional)", text: $reviewTitle)
                    .fabushiFont(.subheadline)
                    .padding(10)
                    .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                TextField(isZhHans ? "写下你的使用体验..." : "Share your review...", text: $reviewBody, axis: .vertical)
                    .lineLimit(2...5)
                    .fabushiFont(.body)
                    .padding(10)
                    .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button {
                    let trimmed = reviewBody.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    let capturedTitle = reviewTitle
                    let capturedRating = reviewRating
                    reviewTitle = ""
                    reviewBody = ""
                    Task {
                        _ = await viewModel.submitReview(
                            creationId: item.creationId,
                            rating: capturedRating,
                            title: capturedTitle,
                            body: trimmed
                        )
                    }
                } label: {
                    Text(isZhHans ? "提交评论" : "Submit Review")
                        .fabushiFont(.subheadline)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: FabushiLayoutMetrics.minTouchTarget)
                        .foregroundStyle(theme.accentForegroundColor)
                        .background(theme.accentColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(reviewBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isSubmitting)
                .accessibilityIdentifier("fabushi.v271.contentHub.detail.submitReviewButton")
            }
            .padding(14)
            .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            ForEach(viewModel.activeReviews) { review in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(review.authorDisplayName)
                            .fabushiFont(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text(String(repeating: "★", count: max(1, min(5, review.rating))))
                            .fabushiFont(.caption)
                            .foregroundStyle(theme.warningColor)
                    }
                    if let title = review.title, !title.isEmpty {
                        Text(title)
                            .fabushiFont(.subheadline)
                            .fontWeight(.medium)
                            .foregroundStyle(theme.textPrimary)
                    }
                    Text(review.body)
                        .fabushiFont(.footnote)
                        .foregroundStyle(theme.textSecondary)
                }
                .padding(12)
                .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private var leaderboardSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            FabushiSectionHeader(isZhHans ? "排行榜" : "Leaderboard")

            HStack(spacing: 8) {
                TextField(isZhHans ? "提交分数" : "Submit score", text: $scoreInput)
                    .keyboardType(.numberPad)
                    .fabushiFont(.body)
                    .padding(10)
                    .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button(isZhHans ? "记录" : "Submit") {
                    if let parsed = Int64(scoreInput.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        scoreInput = ""
                        Task { _ = await viewModel.submitGameScore(creationId: item.creationId, score: parsed) }
                    }
                }
                .fabushiFont(.subheadline)
                .fontWeight(.semibold)
                .padding(.horizontal, 14)
                .frame(minHeight: FabushiLayoutMetrics.minTouchTarget)
                .foregroundStyle(theme.accentForegroundColor)
                .background(theme.accentColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            ForEach(viewModel.activeLeaderboard) { entry in
                HStack {
                    Text("#\(entry.rank)")
                        .fabushiFont(.headline)
                        .foregroundStyle(theme.accentColor)
                        .frame(width: 36, alignment: .leading)
                    Text(entry.displayName)
                        .fabushiFont(.subheadline)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text("\(entry.score)")
                        .fabushiFont(.headline)
                        .monospacedDigit()
                        .foregroundStyle(theme.textPrimary)
                }
                .padding(12)
                .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }
}
