import SwiftUI

/// Native Apple HIG Community Post Detail view displaying full Markdown content, nested comment
/// threads, reply bar (with optional owned-bot attribution `b:{bot_id}`), summon-bot prompt, and
/// community moderation menu.
@MainActor
public struct FabushiCommunityPostDetailView: View {
    public let postId: String
    @Bindable public var viewModel: FabushiCommunityViewModel

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    @State private var replyText: String = ""
    @State private var replyTargetCommentId: String? = nil
    @State private var replyTargetHandle: String? = nil
    @State private var selectedReplyActorId: String? = nil
    @State private var summonPrompt: String = ""
    @State private var isSummonSheetPresented = false

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var isZhHans: Bool { theme.locale == .zhHans }

    public init(postId: String, viewModel: FabushiCommunityViewModel) {
        self.postId = postId
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            if viewModel.isLoadingDetail && viewModel.activePost == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let post = viewModel.activePost {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        postHeaderAndBody(post)
                        actionStrip(post)
                        Divider().overlay(theme.separatorHairline)
                        commentsSection
                    }
                    .padding(16)
                }

                Divider().overlay(theme.separatorHairline)
                replyComposerBar(post: post)
            } else {
                FabushiEmptyStateView(
                    title: isZhHans ? "未找到帖子" : "Post Unavailable",
                    systemImage: "doc.text.magnifyingglass",
                    descriptionText: viewModel.errorMessage ?? (isZhHans ? "帖子可能已删除或暂不可访问。" : "This post may have been removed."),
                    accessibilityID: "fabushi.v271.community.detailEmpty"
                )
            }
        }
        .background(theme.surfacePrimary)
        .navigationTitle(isZhHans ? "帖子详情" : "Thread")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let post = viewModel.activePost {
                ToolbarItem(placement: .topBarTrailing) {
                    moderationMenu(post: post)
                }
            }
        }
        .sheet(isPresented: $isSummonSheetPresented) {
            summonBotSheet
        }
        .task(id: postId) {
            await viewModel.loadPostDetail(postId: postId)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fabushi.v271.community.postDetail")
    }

    // MARK: - Post Content & Actions

    private func postHeaderAndBody(_ post: FabushiCommunityPostDto) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                FabushiAvatarBadge(
                    peerId: post.deterministicPeerId,
                    title: post.authorDisplayName,
                    isBot: post.isBotAuthored
                )
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(post.authorDisplayName)
                            .fabushiFont(.headline)
                            .foregroundStyle(theme.textPrimary)
                        if let botBadge = post.botAttributionBadge {
                            Text(botBadge)
                                .fabushiFont(.caption2)
                                .fontWeight(.semibold)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .foregroundStyle(theme.accentColor)
                                .background(theme.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                    HStack(spacing: 6) {
                        Text("@\(post.authorHandle)")
                            .fabushiFont(.caption)
                            .foregroundStyle(theme.textMuted)
                        if let slug = post.communitySlug, !slug.isEmpty {
                            Text("· c/\(slug)")
                                .fabushiFont(.caption)
                                .foregroundStyle(theme.accentColor)
                        }
                    }
                }
                Spacer()
            }

            if let title = post.title, !title.isEmpty {
                Text(title)
                    .fabushiFont(.title3)
                    .foregroundStyle(theme.textPrimary)
            }

            if let attributed = try? AttributedString(markdown: post.body) {
                Text(attributed)
                    .fabushiFont(.body)
                    .foregroundStyle(theme.textPrimary)
                    .textSelection(.enabled)
            } else {
                Text(post.body)
                    .fabushiFont(.body)
                    .foregroundStyle(theme.textPrimary)
                    .textSelection(.enabled)
            }
        }
    }

    private func actionStrip(_ post: FabushiCommunityPostDto) -> some View {
        HStack(spacing: 12) {
            Button {
                let next = post.viewerVote == 1 ? 0 : 1
                Task { await viewModel.votePost(postId: post.postId, direction: next) }
            } label: {
                Label("\(post.score)", systemImage: post.viewerVote == 1 ? "arrow.up.circle.fill" : "arrow.up.circle")
                    .fabushiFont(.subheadline)
                    .foregroundStyle(post.viewerVote == 1 ? theme.accentColor : theme.textPrimary)
                    .frame(minHeight: FabushiLayoutMetrics.minTouchTarget)
            }
            .buttonStyle(.plain)

            Button {
                let next = post.viewerVote == -1 ? 0 : -1
                Task { await viewModel.votePost(postId: post.postId, direction: next) }
            } label: {
                Image(systemName: post.viewerVote == -1 ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .foregroundStyle(post.viewerVote == -1 ? theme.destructiveColor : theme.textSecondary)
                    .fabushiMinimumTouchTarget()
            }
            .buttonStyle(.plain)

            Button {
                isSummonSheetPresented = true
            } label: {
                Label(isZhHans ? "召唤智能体" : "Summon Bot", systemImage: "sparkles")
                    .fabushiFont(.subheadline)
                    .foregroundStyle(theme.accentColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(theme.accentColor.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("fabushi.v271.community.detailSummonBotButton")

            Spacer()

            Button {
                Task { await viewModel.toggleBookmark(postId: post.postId) }
            } label: {
                Image(systemName: post.viewerBookmarked ? "bookmark.fill" : "bookmark")
                    .foregroundStyle(post.viewerBookmarked ? theme.accentColor : theme.textSecondary)
                    .fabushiMinimumTouchTarget()
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Nested Comment Tree

    private var commentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            FabushiSectionHeader(
                isZhHans
                    ? "评论 (\(viewModel.activeComments.count))"
                    : "Comments (\(viewModel.activeComments.count))"
            )

            if viewModel.activeComments.isEmpty {
                Text(isZhHans ? "暂无评论，成为第一个回复的人吧。" : "No comments yet. Start the discussion below.")
                    .fabushiFont(.subheadline)
                    .foregroundStyle(theme.textSecondary)
                    .padding(.vertical, 12)
            } else {
                ForEach(viewModel.activeComments) { comment in
                    FabushiCommunityCommentRowView(
                        comment: comment,
                        depth: 0,
                        isZhHans: isZhHans,
                        onReply: { target in
                            replyTargetCommentId = target.commentId
                            replyTargetHandle = target.authorHandle
                        },
                        onVote: { targetId, dir in
                            Task { await viewModel.voteComment(commentId: targetId, direction: dir) }
                        }
                    )
                }
            }
        }
    }

    // MARK: - Reply Composer Bar

    private func replyComposerBar(post: FabushiCommunityPostDto) -> some View {
        VStack(spacing: 6) {
            if let handle = replyTargetHandle {
                HStack {
                    Text(isZhHans ? "回复 @\(handle)" : "Replying to @\(handle)")
                        .fabushiFont(.caption)
                        .foregroundStyle(theme.accentColor)
                    Spacer()
                    Button {
                        replyTargetCommentId = nil
                        replyTargetHandle = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
            }

            if !viewModel.availableOwnedBots.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        actorChip(
                            label: isZhHans ? "本人回复" : "As Me",
                            selected: selectedReplyActorId == nil
                        ) {
                            selectedReplyActorId = nil
                        }
                        ForEach(viewModel.availableOwnedBots) { bot in
                            actorChip(
                                label: "\(bot.displayName) (\(bot.actorId))",
                                selected: selectedReplyActorId == bot.actorId
                            ) {
                                selectedReplyActorId = bot.actorId
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            HStack(spacing: 8) {
                TextField(
                    post.isLocked
                        ? (isZhHans ? "评论已锁定" : "Comments are locked")
                        : (isZhHans ? "写下你的回复..." : "Write a reply..."),
                    text: $replyText,
                    axis: .vertical
                )
                .lineLimit(1...4)
                .fabushiFont(.body)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(theme.surfaceInput, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .disabled(post.isLocked)
                .accessibilityIdentifier("fabushi.v271.community.replyTextField")

                Button {
                    let trimmed = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    let parentId = replyTargetCommentId
                    let actorId = selectedReplyActorId
                    replyText = ""
                    replyTargetCommentId = nil
                    replyTargetHandle = nil
                    Task {
                        _ = await viewModel.createComment(
                            postId: post.postId,
                            body: trimmed,
                            parentCommentId: parentId,
                            actAsActorId: actorId
                        )
                    }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .fabushiFont(.title2)
                        .foregroundStyle(
                            replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || post.isLocked
                                ? theme.textMuted
                                : theme.accentColor
                        )
                        .fabushiMinimumTouchTarget()
                }
                .buttonStyle(.plain)
                .disabled(replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || post.isLocked || viewModel.isSubmitting)
                .accessibilityLabel(isZhHans ? "发送回复" : "Send Reply")
                .accessibilityIdentifier("fabushi.v271.community.sendReplyButton")
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .padding(.top, 8)
        .background(theme.surfaceComposer)
    }

    private func actorChip(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .fabushiFont(.caption2)
                .fontWeight(selected ? .semibold : .regular)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .foregroundStyle(selected ? theme.accentForegroundColor : theme.textSecondary)
                .background(selected ? theme.accentColor : theme.surfaceInput, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Moderation Menu & Summon Bot Sheet

    private func moderationMenu(post: FabushiCommunityPostDto) -> some View {
        Menu {
            if let slug = post.communitySlug, !slug.isEmpty {
                ForEach(FabushiCommunityModActionKind.allCases) { modKind in
                    Button(role: modKind.isDestructive ? .destructive : nil) {
                        let isActorTarget = modKind == .muteActor || modKind == .banActor
                        Task {
                            _ = await viewModel.applyModAction(
                                slug: slug,
                                action: modKind,
                                targetKind: isActorTarget ? "actor" : "post",
                                targetId: isActorTarget ? post.authorActorId : post.postId
                            )
                        }
                    } label: {
                        Text(modKind.displayTitle(isZhHans: isZhHans))
                    }
                }
                Divider()
            }
            Button(role: .destructive) {
                Task { _ = await viewModel.deletePost(postId: post.postId) }
            } label: {
                Label(isZhHans ? "删除帖子" : "Delete Post", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .fabushiFont(.headline)
                .fabushiMinimumTouchTarget()
        }
        .accessibilityLabel(isZhHans ? "管理操作" : "Moderation Menu")
        .accessibilityIdentifier("fabushi.v271.community.moderationMenu")
    }

    private var summonBotSheet: some View {
        NavigationStack {
            Form {
                Section(isZhHans ? "提示指令" : "Prompt for Bot") {
                    TextField(
                        isZhHans ? "输入想让智能体分析或回答的问题..." : "Ask the bot to analyze, summarize, or reply...",
                        text: $summonPrompt,
                        axis: .vertical
                    )
                    .lineLimit(3...6)
                    .accessibilityIdentifier("fabushi.v271.community.summonPromptField")
                }
            }
            .navigationTitle(isZhHans ? "召唤智能体" : "Summon Bot")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isZhHans ? "取消" : "Cancel") {
                        isSummonSheetPresented = false
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isZhHans ? "召唤" : "Summon") {
                        let prompt = summonPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                        let botId = viewModel.availableOwnedBots.first?.actorId
                        isSummonSheetPresented = false
                        summonPrompt = ""
                        Task {
                            _ = await viewModel.summonBot(
                                postId: postId,
                                botActorId: botId,
                                prompt: prompt.isEmpty ? nil : prompt,
                                parentCommentId: replyTargetCommentId
                            )
                        }
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("fabushi.v271.community.confirmSummonButton")
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Recursive Nested Comment Row

@MainActor
private struct FabushiCommunityCommentRowView: View {
    let comment: FabushiCommunityCommentDto
    let depth: Int
    let isZhHans: Bool
    let onReply: (FabushiCommunityCommentDto) -> Void
    let onVote: (String, Int) -> Void

    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?
    private var theme: FabushiTheme { injectedTheme ?? .default }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                if depth > 0 {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(theme.accentColor.opacity(0.35))
                        .frame(width: 2)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(comment.authorDisplayName)
                            .fabushiFont(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textPrimary)
                        if comment.isBotAuthored {
                            Text(comment.authorActorId)
                                .fabushiFont(.caption2)
                                .fontWeight(.semibold)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .foregroundStyle(theme.accentColor)
                                .background(theme.accentColor.opacity(0.14), in: Capsule())
                        }
                        if comment.isOp {
                            Text("OP")
                                .fabushiFont(.caption2)
                                .fontWeight(.bold)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .foregroundStyle(theme.accentForegroundColor)
                                .background(theme.accentColor, in: Capsule())
                        }
                        Spacer()
                    }

                    Text(comment.body)
                        .fabushiFont(.subheadline)
                        .foregroundStyle(theme.textPrimary)

                    HStack(spacing: 12) {
                        Button {
                            let next = comment.viewerVote == 1 ? 0 : 1
                            onVote(comment.commentId, next)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: comment.viewerVote == 1 ? "arrow.up.circle.fill" : "arrow.up")
                                Text("\(comment.score)")
                            }
                            .fabushiFont(.caption2)
                            .foregroundStyle(comment.viewerVote == 1 ? theme.accentColor : theme.textSecondary)
                        }
                        .buttonStyle(.plain)

                        Button {
                            onReply(comment)
                        } label: {
                            Label(isZhHans ? "回复" : "Reply", systemImage: "arrowshape.turn.up.left")
                                .fabushiFont(.caption2)
                                .foregroundStyle(theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.leading, CGFloat(min(depth, 5)) * 12)

            ForEach(comment.children) { child in
                FabushiCommunityCommentRowView(
                    comment: child,
                    depth: depth + 1,
                    isZhHans: isZhHans,
                    onReply: onReply,
                    onVote: onVote
                )
            }
        }
    }
}
