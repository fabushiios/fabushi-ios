import SwiftUI

/// Modal composer sheet for creating a new community post with target `c/<slug>` selection,
/// Micro vs Article format picker, optional owned-bot `b:{bot_id}` posting identity, and live
/// Markdown preview.
@MainActor
public struct FabushiCommunityComposerSheet: View {
    @Bindable public var viewModel: FabushiCommunityViewModel
    public let defaultCommunitySlug: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(FabushiTheme.self) private var injectedTheme: FabushiTheme?

    @State private var communitySlug: String
    @State private var postFormat: FabushiCommunityPostFormat = .micro
    @State private var title: String = ""
    @State private var bodyText: String = ""
    @State private var selectedActorId: String? = nil
    @State private var isPreviewMode: Bool = false

    private var theme: FabushiTheme { injectedTheme ?? .default }
    private var isZhHans: Bool { theme.locale == .zhHans }

    public init(
        viewModel: FabushiCommunityViewModel,
        defaultCommunitySlug: String? = nil
    ) {
        self.viewModel = viewModel
        self.defaultCommunitySlug = defaultCommunitySlug
        self._communitySlug = State(initialValue: defaultCommunitySlug ?? "")
    }

    private var canPublish: Bool {
        let trimmedBody = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        if postFormat == .article {
            return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !trimmedBody.isEmpty
        }
        return !trimmedBody.isEmpty
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section(isZhHans ? "发布位置与身份" : "Destination & Identity") {
                    TextField(
                        isZhHans ? "社区标识 (可选，如 c/rust_lang)" : "Community slug (optional, e.g. c/rust_lang)",
                        text: $communitySlug
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("fabushi.v271.community.composer.slugField")

                    Picker(isZhHans ? "格式" : "Format", selection: $postFormat) {
                        Text(isZhHans ? "短动态" : "Micro").tag(FabushiCommunityPostFormat.micro)
                        Text(isZhHans ? "长文章" : "Article").tag(FabushiCommunityPostFormat.article)
                    }
                    .pickerStyle(.segmented)

                    if !viewModel.availableOwnedBots.isEmpty {
                        Picker(isZhHans ? "发布身份" : "Post As", selection: $selectedActorId) {
                            Text(isZhHans ? "本人账号" : "Personal Account").tag(String?.none)
                            ForEach(viewModel.availableOwnedBots) { bot in
                                Text("\(bot.displayName) (\(bot.actorId))")
                                    .tag(Optional(bot.actorId))
                            }
                        }
                        .accessibilityIdentifier("fabushi.v271.community.composer.actorPicker")
                    }
                }

                Section {
                    Picker(isZhHans ? "编辑模式" : "Mode", selection: $isPreviewMode) {
                        Text(isZhHans ? "撰写" : "Write").tag(false)
                        Text(isZhHans ? "Markdown 预览" : "Preview").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("fabushi.v271.community.composer.modePicker")

                    if isPreviewMode {
                        VStack(alignment: .leading, spacing: 8) {
                            if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(title)
                                    .fabushiFont(.title3)
                                    .foregroundStyle(theme.textPrimary)
                            }
                            if let attributed = try? AttributedString(markdown: bodyText) {
                                Text(attributed)
                                    .fabushiFont(.body)
                                    .foregroundStyle(theme.textPrimary)
                            } else {
                                Text(bodyText.isEmpty ? (isZhHans ? "暂无预览内容" : "Nothing to preview yet.") : bodyText)
                                    .fabushiFont(.body)
                                    .foregroundStyle(theme.textSecondary)
                            }
                        }
                        .padding(.vertical, 8)
                    } else {
                        TextField(
                            postFormat == .article
                                ? (isZhHans ? "文章标题 (必填)" : "Article title (required)")
                                : (isZhHans ? "标题 (可选)" : "Title (optional)"),
                            text: $title
                        )
                        .fabushiFont(.headline)
                        .accessibilityIdentifier("fabushi.v271.community.composer.titleField")

                        TextEditor(text: $bodyText)
                            .frame(minHeight: 160)
                            .fabushiFont(.body)
                            .accessibilityIdentifier("fabushi.v271.community.composer.bodyEditor")
                    }
                } header: {
                    Text(isZhHans ? "内容" : "Content")
                } footer: {
                    Text(
                        isZhHans
                            ? "支持 Markdown 语法与 #标签，当前 \(bodyText.count) 字符。"
                            : "Supports Markdown & #hashtags · \(bodyText.count) characters."
                    )
                    .fabushiFont(.caption2)
                }
            }
            .navigationTitle(isZhHans ? "发布新帖" : "New Post")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isZhHans ? "取消" : "Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isZhHans ? "发布" : "Publish") {
                        Task {
                            let created = await viewModel.createPost(
                                title: title,
                                body: bodyText,
                                communitySlug: communitySlug,
                                format: postFormat,
                                actAsActorId: selectedActorId
                            )
                            if created != nil {
                                dismiss()
                            }
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(!canPublish || viewModel.isSubmitting)
                    .accessibilityIdentifier("fabushi.v271.community.composer.publishButton")
                }
            }
        }
    }
}
