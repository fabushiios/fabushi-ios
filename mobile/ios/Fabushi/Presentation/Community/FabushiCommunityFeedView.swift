import SwiftUI

/// Native Apple HIG Community feed featuring Discover, Following, Communities, Notifications,
/// and Search tabs, `b:{bot_id}` bot attribution badges, upvote/downvote/award/reply/summon-bot
/// controls, and offline cache feedback.
@MainActor
public struct FabushiCommunityFeedView: View {
    public let initialTab: String?
    public let initialPostId: String?
    public let coordinator: FabushiCoordinator
    public let router: ShellNavigationRouter

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    @State private var viewModel: FabushiCommunityViewModel
    private let ownsViewModel: Bool
    @State private var isComposerPresented = false
    @State private var selectedPostIdForDetail: String? = nil
    @State private var didBootstrap = false

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var isZhHans: Bool { theme.locale == .zhHans }

    public init(
        initialTab: String? = nil,
        postId: String? = nil,
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        viewModel: FabushiCommunityViewModel? = nil
    ) {
        self.initialTab = initialTab
        self.initialPostId = postId
        self.coordinator = coordinator
        self.router = router
        self.ownsViewModel = (viewModel == nil)
        self._viewModel = State(
            initialValue: viewModel
                ?? FabushiCommunityViewModel(
                    coordinator: coordinator,
                    router: router,
                    initialTab: initialTab
                )
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            tabPillStrip
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(theme.surfaceTopBar)

            Divider().overlay(theme.separatorHairline)

            if let errorMessage = viewModel.errorMessage {
                errorBanner(errorMessage)
            }

            if viewModel.isServingCachedFeed && (viewModel.selectedTab == .discover || viewModel.selectedTab == .following) {
                cachedIndicatorBanner
            }

            contentForSelectedTab
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme.surfacePrimary)
        .navigationTitle(isZhHans ? "社区" : "Community")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if viewModel.activeCommunitySlug != nil {
                    Button {
                        viewModel.activeCommunitySlug = nil
                        Task { await viewModel.loadFeed(reset: true) }
                    } label: {
                        Label(isZhHans ? "全部社区" : "All Feeds", systemImage: "chevron.left")
                    }
                    .accessibilityIdentifier("fabushi.v271.community.clearCommunityFilter")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isComposerPresented = true
                } label: {
                    Image(systemName: "square.and.pencil")
                        .fabushiFont(.headline)
                        .foregroundStyle(theme.accentColor)
                        .fabushiMinimumTouchTarget()
                }
                .accessibilityLabel(isZhHans ? "发布帖子" : "New Post")
                .accessibilityIdentifier("fabushi.v271.community.composeButton")
            }
        }
        .sheet(isPresented: $isComposerPresented) {
            FabushiCommunityComposerSheet(
                viewModel: viewModel,
                defaultCommunitySlug: viewModel.activeCommunitySlug
            )
            .environment(theme)
        }
        .sheet(
            isPresented: Binding(
                get: { selectedPostIdForDetail != nil },
                set: { if !$0 { selectedPostIdForDetail = nil } }
            )
        ) {
            if let postId = selectedPostIdForDetail {
                NavigationStack {
                    FabushiCommunityPostDetailView(postId: postId, viewModel: viewModel)
                        .environment(theme)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button(isZhHans ? "完成" : "Done") {
                                    selectedPostIdForDetail = nil
                                }
                                .accessibilityIdentifier("fabushi.v271.community.detailDoneButton")
                            }
                        }
                }
            }
        }
        .task {
            guard !didBootstrap else { return }
            didBootstrap = true
            await viewModel.bootstrap(initialTab: initialTab, postId: initialPostId)
            if let initialPostId, !initialPostId.isEmpty {
                selectedPostIdForDetail = initialPostId
            }
        }
        .onDisappear {
            if ownsViewModel {
                viewModel.detachLifecycleHooks()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.community.root")
    }

    // MARK: - Top Tab & Filter Strips

    private var tabPillStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FabushiCommunityFeedTab.allCases) { tab in
                    let isSelected = viewModel.selectedTab == tab
                    Button {
                        viewModel.selectedTab = tab
                        Task { await viewModel.refreshCurrentTab() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.systemImage)
                                .fabushiFont(.caption)
                            Text(tab.displayTitle(isZhHans: isZhHans))
                                .fabushiFont(.subheadline)
                                .fontWeight(isSelected ? .semibold : .regular)
                            if tab == .notifications && viewModel.unreadNotificationsCount > 0 {
                                Text("\(viewModel.unreadNotificationsCount)")
                                    .fabushiFont(.caption2)
                                    .fontWeight(.bold)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(theme.destructiveColor, in: Capsule())
                                    .foregroundStyle(Color.white)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(minHeight: FabushiLayoutMetrics.minTouchTarget)
                        .foregroundStyle(isSelected ? theme.accentForegroundColor : theme.textPrimary)
                        .background {
                            if isSelected {
                                Capsule().fill(theme.accentColor)
                            } else {
                                Capsule().fill(theme.surfaceInput)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("fabushi.v271.community.tab.\(tab.rawValue)")
                }
            }
        }
    }

    private var sortAndActorFilterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let slug = viewModel.activeCommunitySlug {
                HStack(spacing: 6) {
                    Text("c/\(slug)")
                        .fabushiFont(.headline)
                        .foregroundStyle(theme.accentColor)
                    Spacer()
                    Button(isZhHans ? "清除筛选" : "Clear") {
                        viewModel.activeCommunitySlug = nil
                        Task { await viewModel.loadFeed(reset: true) }
                    }
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.textSecondary)
                }
            }

            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(FabushiCommunityFeedSort.allCases) { sort in
                            let active = viewModel.selectedSort == sort
                            Button {
                                viewModel.selectedSort = sort
                                Task { await viewModel.loadFeed(reset: true) }
                            } label: {
                                Text(sort.displayTitle(isZhHans: isZhHans))
                                    .fabushiFont(.caption)
                                    .fontWeight(active ? .semibold : .regular)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .foregroundStyle(active ? theme.accentColor : theme.textSecondary)
                                    .background(
                                        active ? theme.accentColor.opacity(0.14) : theme.surfaceInput,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("fabushi.v271.community.sort.\(sort.rawValue)")
                        }
                    }
                }

                Menu {
                    ForEach(FabushiCommunityActorFilter.allCases) { filter in
                        Button {
                            viewModel.actorFilter = filter
                            Task { await viewModel.loadFeed(reset: true) }
                        } label: {
                            Label(
                                filter.displayTitle(isZhHans: isZhHans),
                                systemImage: viewModel.actorFilter == filter ? "checkmark" : "line.3.horizontal.decrease.circle"
                            )
                        }
                    }
                } label: {
                    Label(
                        viewModel.actorFilter.displayTitle(isZhHans: isZhHans),
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(theme.surfaceInput, in: Capsule())
                }
                .accessibilityIdentifier("fabushi.v271.community.actorFilterMenu")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Main Content Switcher

    @ViewBuilder
    private var contentForSelectedTab: some View {
        switch viewModel.selectedTab {
        case .discover, .following:
            feedListView
        case .communities:
            communitiesDirectoryView
        case .notifications:
            notificationsListView
        case .search:
            searchAndTrendingView
        }
    }

    private var feedListView: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                sortAndActorFilterBar

                if viewModel.isLoading && viewModel.feedItems.isEmpty {
                    ProgressView()
                        .padding(.top, 48)
                } else if viewModel.feedItems.isEmpty {
                    FabushiEmptyStateView(
                        title: isZhHans ? "暂无帖子" : "No Posts Yet",
                        systemImage: "text.bubble",
                        descriptionText: isZhHans
                            ? "点击右上角按钮发布社区动态，或切换发现标签浏览内容。"
                            : "Tap Compose to share a post or switch feeds to explore conversations.",
                        accessibilityID: "fabushi.v271.community.emptyFeed"
                    )
                    .padding(.top, 36)
                } else {
                    ForEach(viewModel.feedItems) { item in
                        FabushiCommunityPostCardView(
                            post: item.post,
                            explanation: item.explanation?.primaryReason,
                            isZhHans: isZhHans,
                            onOpenDetail: {
                                selectedPostIdForDetail = item.post.postId
                            },
                            onVote: { direction in
                                let nextDir = item.post.viewerVote == direction ? 0 : direction
                                Task { await viewModel.votePost(postId: item.post.postId, direction: nextDir) }
                            },
                            onBookmark: {
                                Task { await viewModel.toggleBookmark(postId: item.post.postId) }
                            },
                            onAward: { kind in
                                Task { await viewModel.awardPost(postId: item.post.postId, awardKind: kind) }
                            },
                            onSummonBot: {
                                let defaultBot = viewModel.availableOwnedBots.first?.actorId
                                Task {
                                    _ = await viewModel.summonBot(
                                        postId: item.post.postId,
                                        botActorId: defaultBot,
                                        prompt: isZhHans ? "请总结并回应这条帖子" : "Summarize and respond to this thread"
                                    )
                                }
                            }
                        )
                        .padding(.horizontal, 16)
                    }

                    if viewModel.nextCursor != nil {
                        Button {
                            Task { await viewModel.loadFeed(reset: false) }
                        } label: {
                            Text(isZhHans ? "加载更多" : "Load More")
                                .fabushiFont(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(theme.accentColor)
                                .frame(maxWidth: .infinity, minHeight: FabushiLayoutMetrics.minTouchTarget)
                        }
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("fabushi.v271.community.loadMoreButton")
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .refreshable {
            await viewModel.loadFeed(reset: true)
        }
        .accessibilityIdentifier("fabushi.v271.community.feedList")
    }

    private var communitiesDirectoryView: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if viewModel.isLoading && viewModel.communities.isEmpty {
                    ProgressView().padding(.top, 48)
                } else if viewModel.communities.isEmpty {
                    FabushiEmptyStateView(
                        title: isZhHans ? "暂无社区" : "No Communities Found",
                        systemImage: "rectangle.3.group",
                        descriptionText: isZhHans
                            ? "下拉刷新以同步最新社区列表。"
                            : "Pull to refresh to load available communities.",
                        accessibilityID: "fabushi.v271.community.emptyCommunities"
                    )
                    .padding(.top, 36)
                } else {
                    ForEach(viewModel.communities) { comm in
                        HStack(spacing: 12) {
                            Text(comm.iconEmoji)
                                .fabushiFont(.title2)
                                .frame(width: 44, height: 44)
                                .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            VStack(alignment: .leading, spacing: 4) {
                                Text("c/\(comm.slug)")
                                    .fabushiFont(.headline)
                                    .foregroundStyle(theme.textPrimary)
                                Text(comm.name)
                                    .fabushiFont(.subheadline)
                                    .foregroundStyle(theme.textSecondary)
                                if !comm.description.isEmpty {
                                    Text(comm.description)
                                        .fabushiFont(.caption)
                                        .foregroundStyle(theme.textMuted)
                                        .lineLimit(2)
                                }
                                Text(
                                    isZhHans
                                        ? "\(comm.memberCount) 位成员 · \(comm.postsCount) 篇帖子"
                                        : "\(comm.memberCount) members · \(comm.postsCount) posts"
                                )
                                .fabushiFont(.caption2)
                                .foregroundStyle(theme.textMuted)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                viewModel.activeCommunitySlug = comm.slug
                                viewModel.selectedTab = .discover
                                Task { await viewModel.loadFeed(reset: true) }
                            }

                            Spacer(minLength: 8)

                            Button {
                                Task { await viewModel.toggleJoinCommunity(slug: comm.slug) }
                            } label: {
                                Text(
                                    comm.isJoined
                                        ? (isZhHans ? "已加入" : "Joined")
                                        : (isZhHans ? "加入" : "Join")
                                )
                                .fabushiFont(.caption)
                                .fontWeight(.semibold)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .frame(minHeight: 36)
                                .foregroundStyle(comm.isJoined ? theme.textPrimary : theme.accentForegroundColor)
                                .background(
                                    comm.isJoined ? theme.surfaceInput : theme.accentColor,
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("fabushi.v271.community.join.\(comm.slug)")
                        }
                        .padding(14)
                        .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous)
                                .strokeBorder(theme.hairlineBorder, lineWidth: 0.5)
                        )
                        .padding(.horizontal, 16)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .refreshable {
            await viewModel.loadCommunities()
        }
        .accessibilityIdentifier("fabushi.v271.community.communitiesList")
    }

    private var notificationsListView: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if !viewModel.notifications.isEmpty {
                    HStack {
                        Text(
                            isZhHans
                                ? "未读 \(viewModel.unreadNotificationsCount) 条"
                                : "\(viewModel.unreadNotificationsCount) unread"
                        )
                        .fabushiFont(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        Spacer()
                        Button(isZhHans ? "全部标记已读" : "Mark All Read") {
                            Task { await viewModel.markNotificationsRead(ids: nil) }
                        }
                        .fabushiFont(.footnote)
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.accentColor)
                        .accessibilityIdentifier("fabushi.v271.community.markAllReadButton")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }

                if viewModel.notifications.isEmpty {
                    FabushiEmptyStateView(
                        title: isZhHans ? "暂无社区通知" : "No Notifications",
                        systemImage: "bell.slash",
                        descriptionText: isZhHans
                            ? "回复、点赞、奖章和智能体召唤动态将显示在此处。"
                            : "Replies, awards, mentions, and bot summon updates appear here.",
                        accessibilityID: "fabushi.v271.community.emptyNotifications"
                    )
                    .padding(.top, 36)
                } else {
                    ForEach(viewModel.notifications) { notif in
                        Button {
                            if let postId = notif.targetPostId {
                                selectedPostIdForDetail = postId
                            }
                            if !notif.isRead {
                                Task { await viewModel.markNotificationsRead(ids: [notif.notifId]) }
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Circle()
                                    .fill(notif.isRead ? Color.clear : theme.accentColor)
                                    .frame(width: 8, height: 8)
                                    .padding(.top, 6)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(notif.actorDisplayName)
                                            .fabushiFont(.subheadline)
                                            .fontWeight(.semibold)
                                            .foregroundStyle(theme.textPrimary)
                                        if notif.actorKind.isBotLike || notif.actorId.hasPrefix("b:") {
                                            botBadgePill(label: notif.actorId)
                                        }
                                        Spacer()
                                        Text(notif.kind)
                                            .fabushiFont(.caption2)
                                            .foregroundStyle(theme.textMuted)
                                    }
                                    Text(notif.previewText)
                                        .fabushiFont(.footnote)
                                        .foregroundStyle(theme.textSecondary)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            .padding(12)
                            .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(theme.hairlineBorder, lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .refreshable {
            await viewModel.loadNotifications()
        }
        .accessibilityIdentifier("fabushi.v271.community.notificationsList")
    }

    private var searchAndTrendingView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(theme.textSecondary)
                    TextField(
                        isZhHans ? "搜索帖子、c/社区、@用户..." : "Search posts, c/community, @handle...",
                        text: Binding(
                            get: { viewModel.searchQuery },
                            set: { viewModel.searchQuery = $0 }
                        )
                    )
                    .fabushiFont(.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit {
                        Task { await viewModel.performSearch() }
                    }
                    .accessibilityIdentifier("fabushi.v271.community.searchField")

                    if !viewModel.searchQuery.isEmpty {
                        Button {
                            viewModel.searchQuery = ""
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
                .padding(.horizontal, 16)
                .padding(.top, 12)

                if !viewModel.trendingTopics.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        FabushiSectionHeader(isZhHans ? "热门趋势" : "Trending Now")
                            .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(viewModel.trendingTopics) { topic in
                                    Button {
                                        viewModel.searchQuery = topic.label
                                        Task { await viewModel.performSearch(query: topic.label) }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Text(topic.label)
                                                .fabushiFont(.footnote)
                                                .fontWeight(.semibold)
                                            Text("\(topic.postsCount24h)")
                                                .fabushiFont(.caption2)
                                                .foregroundStyle(theme.textMuted)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .foregroundStyle(theme.textPrimary)
                                        .background(theme.surfaceElevated, in: Capsule())
                                        .overlay(Capsule().strokeBorder(theme.hairlineBorder, lineWidth: 0.5))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }

                if let result = viewModel.searchResult {
                    if result.posts.isEmpty && result.actors.isEmpty && result.communities.isEmpty {
                        FabushiEmptyStateView(
                            title: isZhHans ? "未找到匹配内容" : "No Results",
                            systemImage: "magnifyingglass",
                            descriptionText: isZhHans ? "请尝试其他关键词或筛选条件。" : "Try another keyword or operator.",
                            accessibilityID: "fabushi.v271.community.emptySearch"
                        )
                    } else {
                        ForEach(result.posts) { post in
                            FabushiCommunityPostCardView(
                                post: post,
                                explanation: nil,
                                isZhHans: isZhHans,
                                onOpenDetail: { selectedPostIdForDetail = post.postId },
                                onVote: { dir in
                                    let nextDir = post.viewerVote == dir ? 0 : dir
                                    Task { await viewModel.votePost(postId: post.postId, direction: nextDir) }
                                },
                                onBookmark: { Task { await viewModel.toggleBookmark(postId: post.postId) } },
                                onAward: { kind in Task { await viewModel.awardPost(postId: post.postId, awardKind: kind) } },
                                onSummonBot: {
                                    Task { _ = await viewModel.summonBot(postId: post.postId) }
                                }
                            )
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .accessibilityIdentifier("fabushi.v271.community.searchView")
    }

    // MARK: - Banners & Badges

    private var cachedIndicatorBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(theme.warningColor)
            Text(isZhHans ? "正在显示离线缓存的社区内容" : "Showing offline cached community feed")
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
                .lineLimit(2)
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

    private func botBadgePill(label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkles")
                .fabushiFont(.caption2)
            Text(label)
                .fabushiFont(.caption2)
                .fontWeight(.semibold)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(theme.accentColor)
        .background(theme.accentColor.opacity(0.15), in: Capsule())
    }
}

// MARK: - Post Card Component

@MainActor
public struct FabushiCommunityPostCardView: View {
    public let post: FabushiCommunityPostDto
    public let explanation: String?
    public let isZhHans: Bool
    public let onOpenDetail: () -> Void
    public let onVote: (Int) -> Void
    public let onBookmark: () -> Void
    public let onAward: (String) -> Void
    public let onSummonBot: () -> Void

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    private var theme: FabushiTheme { injectedTheme ?? .default }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Author & Community Header
            HStack(alignment: .center, spacing: 8) {
                FabushiAvatarBadge(
                    peerId: post.deterministicPeerId,
                    title: post.authorDisplayName,
                    isOnline: false,
                    isBot: post.isBotAuthored
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(post.authorDisplayName)
                            .fabushiFont(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)

                        if let botBadge = post.botAttributionBadge {
                            HStack(spacing: 3) {
                                Image(systemName: "sparkles")
                                    .fabushiFont(.caption2)
                                Text(botBadge)
                                    .fabushiFont(.caption2)
                                    .fontWeight(.semibold)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .foregroundStyle(theme.accentColor)
                            .background(theme.accentColor.opacity(0.14), in: Capsule())
                            .accessibilityIdentifier("fabushi.v271.community.botBadge.\(post.postId)")
                        }
                    }

                    HStack(spacing: 6) {
                        Text("@\(post.authorHandle)")
                            .fabushiFont(.caption)
                            .foregroundStyle(theme.textMuted)
                        if let slug = post.communitySlug, !slug.isEmpty {
                            Text("· c/\(slug)")
                                .fabushiFont(.caption)
                                .fontWeight(.medium)
                                .foregroundStyle(theme.accentColor)
                        }
                        if post.isPinned {
                            Image(systemName: "pin.fill")
                                .fabushiFont(.caption2)
                                .foregroundStyle(theme.warningColor)
                        }
                    }
                }
                Spacer()
            }

            // Title & Markdown Body Preview
            VStack(alignment: .leading, spacing: 6) {
                if let title = post.title, !title.isEmpty {
                    Text(title)
                        .fabushiFont(.headline)
                        .foregroundStyle(theme.textPrimary)
                }
                if !post.body.isEmpty {
                    if let attributed = try? AttributedString(markdown: post.body) {
                        Text(attributed)
                            .fabushiFont(.body)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(6)
                    } else {
                        Text(post.body)
                            .fabushiFont(.body)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(6)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpenDetail)

            if !post.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(post.tags, id: \.self) { tag in
                            Text("#\(tag)")
                                .fabushiFont(.caption2)
                                .foregroundStyle(theme.accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(theme.accentColor.opacity(0.1), in: Capsule())
                        }
                    }
                }
            }

            if !post.awards.isEmpty {
                HStack(spacing: 6) {
                    ForEach(post.awards.prefix(4)) { award in
                        Text("\(award.iconEmoji) \(award.awardKind)")
                            .fabushiFont(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.warningColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(theme.textPrimary)
                    }
                }
            }

            if let explanation, !explanation.isEmpty {
                Text(explanation)
                    .fabushiFont(.caption2)
                    .foregroundStyle(theme.textMuted)
            }

            Divider().overlay(theme.separatorHairline)

            // Action Bar
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    Button {
                        onVote(1)
                    } label: {
                        Image(systemName: post.viewerVote == 1 ? "arrow.up.circle.fill" : "arrow.up")
                            .foregroundStyle(post.viewerVote == 1 ? theme.accentColor : theme.textSecondary)
                            .frame(minWidth: 36, minHeight: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isZhHans ? "赞同" : "Upvote")
                    .accessibilityIdentifier("fabushi.v271.community.upvote.\(post.postId)")

                    Text("\(post.score)")
                        .fabushiFont(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.textPrimary)
                        .monospacedDigit()

                    Button {
                        onVote(-1)
                    } label: {
                        Image(systemName: post.viewerVote == -1 ? "arrow.down.circle.fill" : "arrow.down")
                            .foregroundStyle(post.viewerVote == -1 ? theme.destructiveColor : theme.textSecondary)
                            .frame(minWidth: 36, minHeight: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isZhHans ? "反对" : "Downvote")
                    .accessibilityIdentifier("fabushi.v271.community.downvote.\(post.postId)")
                }

                Button(action: onOpenDetail) {
                    HStack(spacing: 4) {
                        Image(systemName: "bubble.right")
                        Text("\(post.commentsCount)")
                    }
                    .fabushiFont(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 36)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("fabushi.v271.community.comments.\(post.postId)")

                Menu {
                    Button("🌟 \(isZhHans ? "很有启发" : "Insightful")") { onAward("insightful") }
                    Button("🚀 \(isZhHans ? "助推" : "Helpful")") { onAward("helpful") }
                    Button("🪷 \(isZhHans ? "随喜赞叹" : "Dharma Lotus")") { onAward("lotus") }
                } label: {
                    Image(systemName: "rosette")
                        .fabushiFont(.callout)
                        .foregroundStyle(theme.textSecondary)
                        .frame(minWidth: 36, minHeight: 36)
                }
                .accessibilityLabel(isZhHans ? "颁发奖章" : "Award")
                .accessibilityIdentifier("fabushi.v271.community.award.\(post.postId)")

                Button(action: onSummonBot) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                        Text(isZhHans ? "召唤智能体" : "Summon Bot")
                            .fabushiFont(.caption2)
                            .fontWeight(.medium)
                    }
                    .foregroundStyle(theme.accentColor)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 36)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("fabushi.v271.community.summonBot.\(post.postId)")

                Spacer()

                Button(action: onBookmark) {
                    Image(systemName: post.viewerBookmarked ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(post.viewerBookmarked ? theme.accentColor : theme.textSecondary)
                        .frame(minWidth: 36, minHeight: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isZhHans ? "收藏" : "Bookmark")
            }
        }
        .padding(14)
        .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FabushiLayoutMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(theme.hairlineBorder, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.community.postCard.\(post.postId)")
    }
}
