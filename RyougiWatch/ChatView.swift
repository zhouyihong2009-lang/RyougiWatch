import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers
import PhotosUI
import ImageIO

private func modelDisplayName(_ id: String) -> String {
    switch id {
    case "deepseek-flash": return "DeepSeek Flash"
    case "deepseek-v4-pro": return "DeepSeek V4 Pro"
    case "codex-auto-review": return "Codex Auto Review"
    default:
        if id.hasPrefix("gpt-") {
            return "GPT-" + id.dropFirst(4).split(separator: "-").enumerated().map { index, part in
                index == 0 ? String(part) : part.capitalized
            }.joined(separator: " ")
        }
        return id
    }
}

private struct AgentAttachmentRow: View {
    let file: AgentAttachment
    let jobID: UUID
    @State private var saved = false
    @State private var loading = false
    @State private var error: String?
    @State private var preview: CGImage?
    @State private var readerPresented = false
    @State private var photoPresented = false

    private var localURL: URL? {
        file.localURL(in: AgentAttachment.downloadDirectory)
    }

    private var isImage: Bool {
        guard let localURL else { return false }
        return UTType(filenameExtension: localURL.pathExtension)?.conforms(to: .image) == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let preview {
                Button {
                    photoPresented = true
                } label: {
                    Image(decorative: preview, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 125)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看照片")
                .sheet(isPresented: $photoPresented) {
                    ScrollView {
                        Image(decorative: preview, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .accessibilityLabel(file.name)
                    }
                }
            }
            Label {
                Text(verbatim: file.name).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: isImage ? "photo" : "doc")
            }
            .font(.subheadline.weight(.medium))
            Text(file.size.formatted(.byteCount(style: .file)))
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let localURL {
                if saved {
                    if WatchTextReader.supports(localURL) {
                        Button {
                            readerPresented = true
                        } label: {
                            Label("打开阅读", systemImage: "book")
                        }
                        .sheet(isPresented: $readerPresented) {
                            NavigationStack { WatchTextReader(url: localURL) }
                        }
                    }
                    ShareLink(item: localURL, preview: SharePreview(file.name)) {
                        Label("分享文件", systemImage: "square.and.arrow.up")
                    }
                    Button("移除本地副本") {
                        do {
                            try FileManager.default.removeItem(at: localURL.deletingLastPathComponent())
                            error = nil
                            saved = false
                            preview = nil
                        } catch {
                            self.error = "无法移除本地文件。"
                        }
                    }
                    .font(.caption2)
                } else {
                    Button {
                        Task { await download(to: localURL) }
                    } label: {
                        if loading { ProgressView("下载中") }
                        else {
                            Label(WatchTextReader.supports(localURL) ? "下载并阅读" : "下载到手表",
                                  systemImage: "arrow.down.circle")
                        }
                    }
                    .disabled(loading)
                }
            }
            if let error { Text(error).font(.caption2).foregroundStyle(.red) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ChatStyle.raisedFill, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(ChatStyle.hairline, lineWidth: 0.5)
        }
        .task {
            guard let localURL else { return }
            saved = FileManager.default.fileExists(atPath: localURL.path)
            if saved { loadPreview(localURL) }
            else if isImage && error == nil { await download(to: localURL, openText: false) }
        }
    }

    private func download(to url: URL, openText: Bool = true) async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            try await OpenClawClient().downloadAttachment(file, jobID: jobID, to: url)
            saved = true
            loadPreview(url)
            if openText && WatchTextReader.supports(url) { readerPresented = true }
        } catch {
            if !Task.isCancelled {
                self.error = (error as? OpenClawClient.TransferError)?.errorDescription ?? "下载失败，请重试。"
            }
        }
    }

    private func loadPreview(_ url: URL) {
        guard isImage else { return }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 704
            ] as CFDictionary)
        }
        if preview == nil { error = "无法在手表预览这张照片。" }
    }
}

private struct ProvidersView: View {
    let enabled: Bool
    let onChange: () async -> Void
    @State private var token = ""
    @State private var providers: [ModelProvider]?
    @State private var busy = false
    @State private var error: String?

    private var admin: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            if !enabled {
                Text("当前 Bridge 未启用供应商管理。更新 Bridge 并设置独立的管理令牌后重试。")
                    .font(.footnote)
            } else if let providers {
                ForEach(providers) { provider in
                    NavigationLink {
                        ProviderEditor(provider: provider, admin: admin, onChange: refresh)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: provider.name)
                            Text("\(provider.models.count) 个模型").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                NavigationLink {
                    ProviderEditor(provider: nil, admin: admin, onChange: refresh)
                } label: {
                    Label("添加供应商", systemImage: "plus.circle")
                }
                Button("锁定管理") {
                    providersReset()
                }
            } else {
                Section {
                    SecureField("管理令牌", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        Task { await refresh() }
                    } label: {
                        if busy { ProgressView() }
                        else { Text("解锁") }
                    }
                    .disabled(admin.utf8.count < 32 || busy)
                } footer: {
                    Text("使用 Bridge 管理员提供的令牌。它与配对令牌不同，本页不会保存它。")
                }
            }
            if let error { Text(error).font(.caption2).foregroundStyle(.red) }
        }
        .navigationTitle("模型供应商")
    }

    private func providersReset() {
        providers = nil
        token = ""
        error = nil
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            providers = try await OpenClawClient().listProviders(admin: admin)
            await onChange()
        } catch {
            self.error = (error as? OpenClawClient.TransferError)?.errorDescription ?? "无法连接供应商管理。"
        }
    }
}

private struct ProviderEditor: View {
    let provider: ModelProvider?
    let admin: String
    let onChange: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var url: String
    @State private var format: ProviderProtocol
    @State private var models: [ProviderModel]
    @State private var apiKey = ""
    @State private var discovered: [ProviderModel] = []
    @State private var showDiscovery = false
    @State private var confirmDelete = false
    @State private var busy = false
    @State private var error: String?

    init(provider: ModelProvider?, admin: String, onChange: @escaping () async -> Void) {
        self.provider = provider
        self.admin = admin
        self.onChange = onChange
        _name = State(initialValue: provider?.name ?? "")
        _url = State(initialValue: provider?.url ?? "")
        _format = State(initialValue: provider?.format ?? .compatible)
        _models = State(initialValue: provider?.models ?? [])
    }

    private var draft: ProviderDraft {
        ProviderDraft(id: provider?.id, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                      url: url.trimmingCharacters(in: .whitespacesAndNewlines), format: format,
                      apiKey: apiKey.isEmpty ? nil : apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                      models: models)
    }

    var body: some View {
        List {
            Section("连接") {
                TextField("供应商名称", text: $name)
                Picker("接口", selection: $format) {
                    ForEach(ProviderProtocol.allCases) { format in Text(format.title).tag(format) }
                }
                TextField("HTTPS API 地址", text: $url)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(provider == nil ? "API Key" : "API Key（留空保留）", text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Section("模型") {
                ForEach(models.indices, id: \.self) { index in
                    NavigationLink {
                        ProviderModelEditor(model: $models[index], format: format)
                    } label: {
                        Text(verbatim: models[index].name.isEmpty
                             ? (models[index].id.isEmpty ? "新模型" : models[index].id) : models[index].name)
                    }
                }
                .onDelete { models.remove(atOffsets: $0) }
                Button("手动添加模型") { models.append(ProviderModel()) }
                    .disabled(models.count >= 32)
                Button("读取上游模型") { Task { await discover() } }
                    .disabled(busy || !draft.url.hasPrefix("https://"))
            }
            Section {
                if busy { ProgressView() }
                if let error { Text(error).font(.caption2).foregroundStyle(.red) }
                Button("保存供应商") { Task { await save() } }
                    .disabled(busy || draft.name.isEmpty || !draft.url.hasPrefix("https://") ||
                              models.isEmpty || models.contains { $0.id.isEmpty })
                if provider != nil {
                    Button("删除供应商", role: .destructive) { confirmDelete = true }
                        .disabled(busy)
                }
            }
        }
        .navigationTitle(provider == nil ? "添加供应商" : "编辑供应商")
        .onChange(of: format) { selected in
            for index in models.indices { models[index].efforts.removeAll { !selected.efforts.contains($0) } }
        }
        .sheet(isPresented: $showDiscovery) {
            NavigationStack {
                List(discovered) { model in
                    Button {
                        if let index = models.firstIndex(where: { $0.id == model.id }) {
                            models[index].efforts = model.efforts.isEmpty ? models[index].efforts : model.efforts
                            models[index].vision = models[index].vision || model.vision
                        } else if models.count < 32 {
                            models.append(model)
                        }
                        showDiscovery = false
                    } label: {
                        VStack(alignment: .leading) {
                            Text(verbatim: model.id)
                            Text(model.efforts.isEmpty ? "未声明推理档位" : model.efforts.joined(separator: " · "))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(models.count >= 32 && !models.contains { $0.id == model.id })
                }
                .navigationTitle("选择模型")
            }
        }
        .confirmationDialog("删除供应商及其 API Key？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { Task { await delete() } }
        }
    }

    private func discover() async {
        await perform {
            discovered = try await OpenClawClient().discoverModels(draft, admin: admin)
            if discovered.isEmpty { error = "上游没有列出模型。你仍可手动添加。" }
            else { showDiscovery = true }
        }
    }

    private func save() async {
        await perform {
            _ = try await OpenClawClient().saveProvider(draft, admin: admin)
            apiKey = ""
            await onChange()
            dismiss()
        }
    }

    private func delete() async {
        guard let provider else { return }
        await perform {
            try await OpenClawClient().deleteProvider(provider.id, admin: admin)
            apiKey = ""
            await onChange()
            dismiss()
        }
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do { try await operation() }
        catch {
            self.error = (error as? OpenClawClient.TransferError)?.errorDescription ?? "操作失败，请检查 Bridge 连接。"
        }
    }
}

private struct ProviderModelEditor: View {
    @Binding var model: ProviderModel
    let format: ProviderProtocol

    var body: some View {
        List {
            Section("模型") {
                TextField("上游模型 ID", text: $model.id)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("显示名称（可选）", text: $model.name)
                Toggle("支持图片输入", isOn: $model.vision)
            }
            Section {
                ForEach(format.efforts, id: \.self) { level in
                    Toggle(isOn: Binding(
                        get: { model.efforts.contains(level) },
                        set: { enabled in
                            model.efforts.removeAll { $0 == level }
                            if enabled { model.efforts.append(level) }
                        }
                    )) {
                        Text(verbatim: level)
                    }
                }
            } header: {
                Text("上游支持的推理档位")
            } footer: {
                Text("只勾选供应商明确支持的档位。未勾选时，不向上游发送推理参数。")
            }
        }
        .navigationTitle("编辑模型")
    }
}

extension ThemeAccent {
    var color: Color {
        switch self {
        case .crimson: return Color(red: 1, green: 0.45, blue: 0.49)
        case .jade: return Color(red: 0.37, green: 0.86, blue: 0.68)
        case .ice: return Color(red: 0.48, green: 0.76, blue: 1)
        case .violet: return Color(red: 0.76, green: 0.64, blue: 1)
        case .amber: return Color(red: 1, green: 0.76, blue: 0.39)
        }
    }

    var surface: Color { color.opacity(0.12) }
    var outline: Color { color.opacity(0.24) }
}

private enum ChatStyle {
    static let pageInset: CGFloat = 4
    static let contentSpacing: CGFloat = 10
    static let bubbleRadius: CGFloat = 15
    static let controlRadius: CGFloat = 15
    static let controlFill = Color(white: 0.13)
    static let raisedFill = Color.white.opacity(0.055)
    static let hairline = Color.white.opacity(0.08)
    static let disabledText = Color.white.opacity(0.68)
}

private struct ComposerSendButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.78 : 1)
    }
}

private struct ChatInitialScrollAnchor: ViewModifier {
    func body(content: Content) -> some View {
        if #available(watchOS 11.0, *) {
            content.defaultScrollAnchor(.bottom, for: .initialOffset)
        } else {
            content
        }
    }
}

struct ChatView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var preferences: WatchPreferences
    @StateObject private var agentModel: ChatViewModel
    @State private var selectedPage = 1
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var notificationManager: NotificationManager

    init(viewModel: ChatViewModel) {
        self.viewModel = viewModel
        self.preferences = viewModel.preferences
        _agentModel = StateObject(wrappedValue: ChatViewModel(preferences: viewModel.preferences, agentMode: true))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $selectedPage) {
                HistoryPage(viewModel: viewModel, preferences: preferences, selectedPage: $selectedPage)
                    .tag(0)

                ChatPage(viewModel: viewModel, preferences: viewModel.preferences, live: viewModel.live,
                         openAgent: { selectedPage = 2 })
                    .tag(1)

                Group {
                    if preferences.agentEnabled {
                        ChatPage(viewModel: agentModel, preferences: preferences, live: agentModel.live)
                    } else {
                        AgentModeGate(preferences: preferences)
                    }
                }
                .tag(2)
            }
            .tabViewStyle(.page)
        }
        .tint(preferences.themeAccent.color)
        .task {
            agentModel.attach(notificationManager: notificationManager)
            agentModel.handleScenePhaseBecameActive()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { agentModel.handleScenePhaseBecameActive() }
            else { agentModel.handleScenePhaseBecameInactive() }
        }
        .onChange(of: notificationManager.pendingDeepLink) { deepLink in
            guard let deepLink, agentModel.conversations.contains(where: { $0.id == deepLink.conversationID }) else { return }
            preferences.agentEnabled = true
            agentModel.handleNotificationDeepLink(deepLink)
            selectedPage = 2
            notificationManager.consumeDeepLink()
        }
    }
}

private struct ChatPage: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var preferences: WatchPreferences
    @ObservedObject var live: LiveChat
    var openAgent: (() -> Void)? = nil
    @State private var isComposerPresented = false
    @State private var selectedError: AppRequestError?
    @State private var selectedThinkingSummary: String?
    @State private var regenerating: Message?
    @State private var agentReady = false

    private let bottomID = "chat-bottom"
    private let measuredRecentMessageCount = 4

    var body: some View {
        let showsLiveReply = preferences.replyDisplay != .complete && viewModel.isDisplayingLiveReply
        let messages = showsLiveReply ? viewModel.messages : (viewModel.activeConversation?.messages ?? [])
        let liveReplyID = showsLiveReply ? viewModel.pendingRequest?.jobID : nil
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollViewReader { proxy in
                VStack(spacing: 8) {
                    if viewModel.agentMode {
                        AgentToolbar(viewModel: viewModel, preferences: preferences, ready: $agentReady)
                    }
                    if viewModel.serverMode == .legacy {
                        Label("Legacy Server Mode", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.yellow.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, ChatStyle.pageInset)
                    }

                    ScrollView {
                        VStack(spacing: ChatStyle.contentSpacing) {
                            if messages.isEmpty {
                                if viewModel.agentMode {
                                    Text("交给 OpenClaw 的任务")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, minHeight: 50)
                                } else {
                                    EmptyConversationView(accent: preferences.themeAccent)
                                }
                            }

                            if messages.count > measuredRecentMessageCount {
                                LazyVStack(spacing: ChatStyle.contentSpacing) {
                                    messageRows(messages.dropLast(measuredRecentMessageCount), liveReplyID: liveReplyID)
                                }
                            }
                            // Measure the visible end of history before anchoring the scroll view.
                            messageRows(messages.suffix(measuredRecentMessageCount), liveReplyID: liveReplyID)

                            if viewModel.isSending,
                               viewModel.pendingRequest?.conversationID == viewModel.activeConversationID {
                                VStack(alignment: .leading, spacing: 5) {
                                    Label(
                                        live.progress.title(direct: viewModel.pendingRequest?.directModel != nil),
                                        systemImage: live.progress == .reconnecting ? "arrow.clockwise" : "waveform"
                                    )
                                    .foregroundStyle(.secondary)
                                    if viewModel.agentMode {
                                        AgentActivityView(activity: live.activity, summary: live.thinkingPreview)
                                    } else if preferences.showThinkingSummary, let preview = live.thinkingPreview {
                                        Button {
                                            selectedThinkingSummary = preview
                                        } label: {
                                            Label("查看思考摘要", systemImage: "text.bubble")
                                                .foregroundStyle(preferences.themeAccent.color)
                                        }
                                        .buttonStyle(.plain)
                                        .frame(minHeight: 32)
                                    }
                                }
                                .font(.caption2.weight(.medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .background(ChatStyle.raisedFill, in: RoundedRectangle(cornerRadius: 10))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(ChatStyle.hairline, lineWidth: 0.5)
                                }
                            }

                            Color.clear.frame(height: 1).id(bottomID)
                        }
                        .padding(.horizontal, ChatStyle.pageInset)
                    }
                    .modifier(ChatInitialScrollAnchor())
                    .clipped()
                    .onAppear {
                        if #unavailable(watchOS 11.0) {
                            scrollToBottom(proxy, animated: false)
                        }
                    }
                    .onChange(of: messages.count) { _ in
                        scrollToBottom(proxy, animated: true)
                    }
                    .onChange(of: viewModel.isSending) { _ in
                        scrollToBottom(proxy, animated: true)
                    }
                    .id(viewModel.activeConversationID)

                    HStack(spacing: 6) {
                        composerButton
                        if let openAgent {
                            Button(action: openAgent) {
                                Image(systemName: "chevron.left.forwardslash.chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(preferences.themeAccent.color)
                                    .frame(width: 42, height: 44)
                                    .background(ChatStyle.controlFill, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("打开 RyougiCodex")
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .sheet(isPresented: $isComposerPresented) {
                    ComposerView(accent: preferences.themeAccent) { text, attachment, photo in
                        isComposerPresented = false
                        switch attachment {
                        case .text:
                            viewModel.send(text + "\n\n" + WatchAttachment.requestFormat, useOpenClaw: true, photo: photo)
                        case .agent:
                            viewModel.send(text + "\n\n请将实际文件作为附件发回，不要只回复路径或链接。", useOpenClaw: true)
                        case .none:
                            viewModel.send(text, photo: photo)
                        }
                    }
                }
                .sheet(item: $regenerating) { reply in
                    RegenerateReplyView(viewModel: viewModel, preferences: preferences, reply: reply)
                }
                .sheet(item: $selectedError) { error in
                    ErrorDetailView(error: error)
                }
                .sheet(isPresented: Binding(
                    get: { selectedThinkingSummary != nil },
                    set: { if !$0 { selectedThinkingSummary = nil } }
                )) {
                    NavigationStack {
                        ScrollView {
                            Text(verbatim: selectedThinkingSummary ?? "")
                                .font(.caption)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal)
                        }
                        .navigationTitle("思考摘要")
                    }
                }
            }
        }
    }

    private var composerButton: some View {
        Button {
            isComposerPresented = true
        } label: {
            Label(viewModel.agentMode ? "交代任务" : "发消息", systemImage: viewModel.agentMode ? "arrow.up" : "mic.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(preferences.themeAccent.color, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isSending || (viewModel.agentMode && !agentReady))
        .opacity(viewModel.isSending || (viewModel.agentMode && !agentReady) ? 0.45 : 1)
        .accessibilityHint("打开 Apple Watch 系统输入，可使用听写")
    }

    private func messageRows(_ messages: ArraySlice<Message>, liveReplyID: UUID?) -> some View {
        ForEach(messages) { message in
            let requestError = viewModel.error(for: message)
            let hasNewReply = message.id == viewModel.replyToRevealID
            MessageRow(
                message: message,
                startsTyping: message.id == liveReplyID || hasNewReply,
                replyDisplay: preferences.replyDisplay,
                typingSpeed: preferences.typingSpeed,
                textSize: preferences.chatTextSize,
                accent: preferences.themeAccent,
                error: requestError,
                canRetry: !viewModel.agentMode && !viewModel.isSending && (requestError?.isRetryable ?? true),
                canRegenerate: (!viewModel.agentMode || agentReady) && !viewModel.isSending && !hasNewReply && message.id != liveReplyID &&
                    viewModel.originalQuestion(for: message) != nil,
                agentMode: viewModel.agentMode,
                onRegenerate: { regenerating = message },
                onRetry: { viewModel.retry(messageID: message.id) },
                onShowDetails: { selectedError = viewModel.diagnosticError(for: message) }
            )
            .equatable()
            .id(message.id)
            .onAppear {
                if hasNewReply { viewModel.replyRevealDidStart(message.id) }
            }
            .onChange(of: hasNewReply) { isNew in
                if isNew { viewModel.replyRevealDidStart(message.id) }
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(bottomID, anchor: .bottom) }
            } else {
                proxy.scrollTo(bottomID, anchor: .bottom)
            }
        }
    }
}

private struct HistoryPage: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var preferences: WatchPreferences
    @Binding var selectedPage: Int
    @State private var pendingDeletion: Conversation?

    var body: some View {
        NavigationStack {
            List {
                Button {
                    viewModel.newConversation()
                    selectedPage = 1
                } label: {
                    Label("新对话", systemImage: "square.and.pencil")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(preferences.themeAccent.color)
                }
                .disabled(viewModel.isSending)

                NavigationLink {
                    WatchSettingsView(viewModel: viewModel, preferences: viewModel.preferences)
                } label: {
                    Label("设置", systemImage: "gearshape")
                }

                NavigationLink {
                    WatchAttachmentsView(canSend: !viewModel.isSending) { message in
                        viewModel.send(message, useOpenClaw: true)
                        selectedPage = 1
                    }
                } label: {
                    Label("附件", systemImage: "paperclip")
                }

                Section("聊天历史") {
                    ForEach(viewModel.conversations) { conversation in
                        HStack(spacing: 6) {
                            Button {
                                viewModel.selectConversation(conversation.id)
                                selectedPage = 1
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 3) {
                                        if conversation.id == viewModel.activeConversationID {
                                            Circle()
                                                .fill(preferences.themeAccent.color)
                                                .frame(width: 6, height: 6)
                                        }
                                        Text(conversation.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(2)
                                    }

                                    Text(preview(for: conversation))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text(formatted(conversation.updatedAt))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                pendingDeletion = conversation
                            } label: {
                                Image(systemName: "trash")
                                    .font(.body)
                                    .frame(minWidth: 36, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.isSending)
                            .accessibilityLabel("删除 \(conversation.title)")
                        }
                    }
                }

            }
            .navigationTitle("历史")
        }
        .alert(item: $pendingDeletion) { conversation in
            Alert(
                title: Text("删除聊天？"),
                message: Text("“\(conversation.title)”只会从本地历史中删除。"),
                primaryButton: .destructive(Text("删除")) {
                    viewModel.deleteConversation(conversation.id)
                },
                secondaryButton: .cancel()
            )
        }
    }

    private func formatted(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(date: .numeric, time: .omitted)
    }

    private func preview(for conversation: Conversation) -> String {
        guard let message = conversation.messages.last else { return "空对话" }
        if message.text.isEmpty, let attachments = message.attachments, !attachments.isEmpty {
            return "收到 \(attachments.count) 个附件"
        }
        return message.text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

private struct WatchSettingsView: View {
    let viewModel: ChatViewModel
    @ObservedObject var preferences: WatchPreferences
    @EnvironmentObject private var notificationManager: NotificationManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var health: BridgeHealth?
    @State private var refreshingModels = false
    @State private var modelRefreshFailed = false

    var body: some View {
        List {
            Section("外观") {
                NavigationLink {
                    ThemePickerView(preferences: preferences)
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(preferences.themeAccent.color)
                            .frame(width: 22, height: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("主题颜色")
                            Text(preferences.themeAccent.title)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(minHeight: 44)
                }
            }
            Section("聊天") {
                Picker("回复显示", selection: $preferences.replyDisplay) {
                    ForEach(ReplyDisplay.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if preferences.replyDisplay == .typewriter {
                    Picker("逐字速度", selection: $preferences.typingSpeed) {
                        ForEach(TypingSpeed.allCases, id: \.self) { speed in
                            Text(speed.title).tag(speed)
                        }
                    }
                }
                Picker("聊天字号", selection: $preferences.chatTextSize) {
                    ForEach(ChatTextSize.allCases, id: \.self) { size in
                        Text(size.title).tag(size)
                    }
                }
            }
            Section {
                let models = health?.supportedDirectModels ?? []
                if !models.isEmpty || preferences.directModel != nil {
                    Picker("回复模型", selection: $preferences.directModel) {
                        Text("OpenClaw").tag(Optional<String>.none)
                        ForEach(models.filter { id in health?.availableManagedModels.contains { $0.id == id } != true }, id: \.self) { model in
                            let name = health?.modelDetails(for: model)?.name ?? model
                            Text(verbatim: name == model ? modelDisplayName(model) : name).tag(Optional(model))
                        }
                        ForEach(health?.availableManagedModels ?? []) { model in
                            Text(verbatim: "\(model.name) · \(model.provider)").tag(Optional(model.id))
                        }
                        if let saved = preferences.directModel, !models.contains(saved) {
                            Text("\(modelDisplayName(saved))（不可用）").tag(Optional(saved))
                        }
                    }
                }
                if let id = preferences.directModel, let model = health?.modelDetails(for: id) {
                    ModelEffortPicker(model: model, preferences: preferences, manual: health?.supportsManualEffort == true)
                } else if preferences.directModel == nil, let levels = health?.supportedThinkingLevels, !levels.isEmpty {
                    Picker("思考强度", selection: Binding(
                        get: { levels.contains(preferences.thinkingLevel) ? preferences.thinkingLevel : levels[0] },
                        set: { preferences.thinkingLevel = $0 }
                    )) {
                        ForEach(levels, id: \.self) { level in Text(level.title).tag(level) }
                    }
                } else {
                    LabeledContent("思考强度", value: health == nil ? "等待连接" : "当前不可用")
                }
                NavigationLink {
                    PersonaSettingsView(preferences: preferences)
                } label: {
                    Label("角色设定", systemImage: "person.text.rectangle")
                }
                Toggle("Bridge 联网搜索", isOn: $preferences.bridgeWebSearch)
                    .disabled(health?.supportsBridgeWebSearch != true && !preferences.bridgeWebSearch)
                Text(health?.supportsBridgeWebSearch == true
                     ? "开启后，Bridge 会把本轮问题发给服务端配置的搜索引擎，并把结果交给模型。"
                     : "需在 Bridge 上配置搜索来源。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button {
                    Task { await refreshModels() }
                } label: {
                    if refreshingModels {
                        Label("正在刷新…", systemImage: "hourglass")
                    } else {
                        Label("刷新模型", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(refreshingModels)
                if modelRefreshFailed {
                    Text("模型列表未更新，保留已有选项。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if let failures = health?.modelCatalogFailures, !failures.isEmpty {
                    Text("\(failures.joined(separator: "、")) 未更新，保留已有选项。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if let checkedAt = health?.modelCatalogCheckedAt {
                    Text("上次同步 \(checkedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                NavigationLink {
                    ProvidersView(enabled: health?.supportsManagedProviders == true) {
                        await refreshModels()
                    }
                } label: {
                    Label("模型供应商", systemImage: "server.rack")
                }
                Toggle("显示思考摘要", isOn: $preferences.showThinkingSummary)
            } header: {
                Text("模型")
            } footer: {
                Text("摘要取决于当前模型是否提供。")
            }
            Section("通知") {
                Toggle("回复完成提醒", isOn: $preferences.replyNotificationsEnabled)
                if preferences.replyNotificationsEnabled {
                    Toggle("显示回复摘要", isOn: $preferences.notificationPreview)
                }
            }
            Section("诊断与关于") {
                NavigationLink {
                    BridgePairingView()
                } label: {
                    Label("Bridge 配对", systemImage: "key")
                }
                NavigationLink {
                    StartupDiagnosticsView()
                } label: {
                    Label("启动自检", systemImage: "network")
                }
                NavigationLink {
                    DiagnosticsView(viewModel: viewModel)
                } label: {
                    Label("错误记录", systemImage: "stethoscope")
                }
                LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
            }
        }
        .navigationTitle("设置")
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await refreshModels()
            while !Task.isCancelled, health?.supportsLiveModelCatalog == true {
                do { try await Task.sleep(for: .seconds(45)) }
                catch { break }
                await refreshModels()
            }
        }
        .onChange(of: preferences.replyNotificationsEnabled) { enabled in
            if enabled {
                Task { await notificationManager.configureForLaunch() }
            }
        }
    }

    private func refreshModels() async {
        guard !refreshingModels, !Task.isCancelled else { return }
        refreshingModels = true
        defer { refreshingModels = false }
        do {
            let current = try await viewModel.bridgeHealth(refresh: true)
            if health == nil || !current.supportsLiveModelCatalog { health = current }
            if current.supportsLiveModelCatalog {
                health = try await viewModel.refreshModelCatalog()
            }
            modelRefreshFailed = false
        } catch {
            if !Task.isCancelled { modelRefreshFailed = true }
        }
    }
}

private struct BridgePairingView: View {
    @State private var baseURL: String
    @State private var token = ""
    @State private var saveFailed = false
    @State private var testing = false
    @State private var testResult: String?
    @Environment(\.dismiss) private var dismiss

    init() {
        _baseURL = State(initialValue: AppConfiguration.storedBridgeBaseURLString ?? "")
    }

    var body: some View {
        List {
            Section("配对凭据") {
                Text("Bridge 令牌是手表访问你的 Bridge 的配对密钥。它用于聊天、读取任务状态和下载附件，保存在手表钥匙串。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Bridge 地址") {
                TextField("https://bridge.example.com", text: $baseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Section {
                SecureField("Bridge 令牌", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("保存") {
                    saveFailed = !AppConfiguration.saveBridgeConfiguration(baseURL: baseURL, token: token)
                    if !saveFailed {
                        token = ""
                        dismiss()
                    }
                }
                .disabled(!AppConfiguration.canSaveBridgeURL(baseURL)
                    || !AppConfiguration.canSaveBridgeToken(token))
                Button("验证已保存的配对") {
                    testing = true
                    Task {
                        defer { testing = false }
                        do {
                            _ = try await OpenClawClient().deepDiagnostics()
                            testResult = "配对正常"
                        } catch {
                            testResult = "验证失败，请检查地址和令牌。"
                        }
                    }
                }
                .disabled(testing || AppConfiguration.bridgeToken == nil)
                if let testResult { Text(testResult).font(.caption2).foregroundStyle(.secondary) }
            } footer: {
                Text(saveFailed
                    ? "配置未保存。请检查地址并重试。"
                    : "更换令牌时，先更新服务器的 BRIDGE_TOKEN，再在手表保存新令牌。")
            }
        }
        .navigationTitle("Bridge 配对")
    }
}

private struct ThemePickerView: View {
    @ObservedObject var preferences: WatchPreferences

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 9) {
                    Label("两仪式", systemImage: "bubble.left.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(preferences.themeAccent.color)
                    Text("今天想聊些什么？")
                        .font(.body)
                    Label("发消息", systemImage: "mic.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(preferences.themeAccent.color, in: Capsule())
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("主题预览，\(preferences.themeAccent.title)")
            }
            .listRowBackground(preferences.themeAccent.surface)

            Section("主题颜色") {
                ForEach(ThemeAccent.allCases, id: \.self) { accent in
                    Button {
                        preferences.themeAccent = accent
                    } label: {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(accent.color)
                                .frame(width: 26, height: 26)
                            Text(accent.title)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 4)
                            if preferences.themeAccent == accent {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(accent.color)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(preferences.themeAccent == accent ? .isSelected : [])
                }
            }
        }
        .navigationTitle("主题")
        .tint(preferences.themeAccent.color)
    }
}

private struct MessageRow: View, Equatable {
    let message: Message
    let startsTyping: Bool
    let replyDisplay: ReplyDisplay
    let typingSpeed: TypingSpeed
    let textSize: ChatTextSize
    let accent: ThemeAccent
    let error: AppRequestError?
    let canRetry: Bool
    let canRegenerate: Bool
    let agentMode: Bool
    let onRegenerate: () -> Void
    let onRetry: () -> Void
    let onShowDetails: () -> Void
    @ScaledMetric(relativeTo: .body) private var largerSize = 20.0
    @ScaledMetric(relativeTo: .body) private var largestSize = 23.0

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.startsTyping == rhs.startsTyping &&
            lhs.replyDisplay == rhs.replyDisplay && lhs.typingSpeed == rhs.typingSpeed &&
            lhs.textSize == rhs.textSize && lhs.accent == rhs.accent &&
            lhs.error == rhs.error && lhs.canRetry == rhs.canRetry &&
            lhs.canRegenerate == rhs.canRegenerate && lhs.agentMode == rhs.agentMode
    }

    private var messageFont: Font {
        switch textSize {
        case .system: return .body
        case .larger: return .system(size: largerSize)
        case .largest: return .system(size: largestSize)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(message.role == .user ? "你" : agentMode ? "RyougiCodex" : "两仪式")
                    .foregroundStyle(message.role == .user ? Color.white.opacity(0.68) : accent.color)
                Spacer(minLength: 4)
                if message.role == .assistant && !startsTyping && !message.text.isEmpty {
                    ShareLink(item: ReplyFile(text: message.text), preview: SharePreview("回复.txt")) {
                        Image(systemName: "square.and.arrow.up")
                            .frame(minWidth: 40, minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("分享文本文件")
                }
            }
            .font(.caption2.weight(.semibold))

            if let photo = message.photo {
                ChatPhotoPreview(data: photo)
            }

            if agentMode {
                AgentActivityView(activity: message.activity ?? [], summary: message.thinkingPreview)
            }

            if !message.text.isEmpty {
                Group {
                if replyDisplay == .typewriter && message.role == .assistant {
                    MessageText(text: message.text, startsTyping: startsTyping, speed: typingSpeed)
                } else if message.role == .assistant && !startsTyping {
                    FormattedReply(text: message.text)
                } else {
                    Text(verbatim: message.text)
                }
            }
                .font(messageFont)
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let job = message.jobID, let attachments = message.attachments {
                ForEach(attachments) { file in
                    AgentAttachmentRow(file: file, jobID: job)
                }
            }

            if canRegenerate {
                Button(action: onRegenerate) {
                    Label("重新回复", systemImage: "arrow.clockwise")
                        .font(.caption2.weight(.semibold))
                        .frame(minHeight: 32)
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent.color)
            }

            if message.role == .user && message.deliveryState == .failed {
                VStack(alignment: .leading, spacing: 3) {
                    Text("⚠️ \(error?.title ?? "请求失败")")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color(red: 0.96, green: 0.42, blue: 0.44))

                    Text(error?.userMessage ?? "请求未能完成，可以查看详情")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        if canRetry {
                            Button(action: onRetry) {
                                Label("重试", systemImage: "arrow.clockwise")
                                    .font(.caption2.weight(.semibold))
                            }
                            .accessibilityHint("重新发送这条消息")
                        }

                        Button(action: onShowDetails) {
                            Label("详情", systemImage: "info.circle")
                                .font(.caption2.weight(.semibold))
                        }
                        .accessibilityHint("查看脱敏错误详情")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(red: 0.92, green: 0.28, blue: 0.32))
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            message.role == .user ? Color(white: 0.15) : accent.surface,
            in: RoundedRectangle(cornerRadius: ChatStyle.bubbleRadius)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ChatStyle.bubbleRadius)
                .strokeBorder(
                    message.role == .user ? ChatStyle.hairline : accent.outline,
                    lineWidth: 0.5
                )
        }
    }
}

private struct ReplyFile: Transferable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { reply in
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("回复.txt")
            try Data(reply.text.utf8).write(to: file, options: .atomic)
            return SentTransferredFile(file)
        }
    }
}

private struct FormattedReply: View {
    let text: String
    @State private var blocks: [ReplyBlock]?

    var body: some View {
        Group {
            if let blocks {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(blocks.indices, id: \.self) { index in
                        switch blocks[index] {
                        case .paragraph(let value):
                            Text(value)
                        case .code(let language, let code):
                            VStack(alignment: .leading, spacing: 4) {
                                if !language.isEmpty {
                                    Text(verbatim: language)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                Text(verbatim: code)
                                    .font(.system(.caption, design: .monospaced))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(7)
                            .background(ChatStyle.raisedFill, in: RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(ChatStyle.hairline, lineWidth: 0.5)
                            }
                        case .formula(let value):
                            FormulaView(source: value)
                        case .attachment(let attachment):
                            ReceivedAttachmentView(attachment: attachment)
                        }
                    }
                }
            } else {
                Text(verbatim: text)
            }
        }
        .task(id: text) {
            let result = await ReplyBlock.parse(text)
            if !Task.isCancelled { blocks = result }
        }
    }
}

enum ReplyBlock: Equatable {
    case paragraph(AttributedString)
    case code(language: String, text: String)
    case formula(String)
    case attachment(WatchAttachment)

    nonisolated static func parse(_ text: String) async -> [Self] {
        let pattern = #"(?ms)^ {0,3}(\x60{3,}|~{3,})[ \t]*([^\r\n]*)\r?\n(.*?)\r?\n[ \t]*\1[ \t]*(?=\r?$)|\\\[(.*?)\\\]|\$\$(.*?)\$\$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [paragraph(text)] }
        var blocks: [Self] = []
        var start = text.startIndex
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let whole = Range(match.range, in: text) else { continue }
            let preceding = String(text[start..<whole.lowerBound])
            if !preceding.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(paragraph(preceding))
            }
            if let codeRange = Range(match.range(at: 3), in: text),
               let languageRange = Range(match.range(at: 2), in: text) {
                let info = text[languageRange].trimmingCharacters(in: .whitespaces)
                let content = String(text[codeRange])
                if info.hasPrefix("file:"),
                   let attachment = try? WatchAttachment(name: String(info.dropFirst(5)), text: content) {
                    blocks.append(.attachment(attachment))
                } else {
                    blocks.append(.code(language: String(info.prefix(28)), text: content))
                }
            } else if let formulaRange = Range(match.range(at: 4), in: text) ?? Range(match.range(at: 5), in: text) {
                blocks.append(.formula(String(text[formulaRange]).trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            start = whole.upperBound
        }
        let remainder = String(text[start...])
        if blocks.isEmpty || !remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            blocks.append(paragraph(remainder))
        }
        return blocks
    }

    nonisolated private static func paragraph(_ raw: String) -> Self {
        let text = raw.trimmingCharacters(in: .newlines)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return .paragraph((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text))
    }
}

enum FormulaPart: Equatable {
    case text(String)
    indirect case fraction([FormulaPart], [FormulaPart])
    indirect case script([FormulaPart], raised: Bool)

    static func parse(_ source: String) -> [Self] {
        var input = source[...]
        return parse(&input, depth: 0, grouped: false)
    }

    private static func parse(_ input: inout Substring, depth: Int, grouped: Bool) -> [Self] {
        var parts: [Self] = []
        var text = ""
        func flush() {
            if !text.isEmpty { parts.append(.text(text)); text = "" }
        }
        while let character = input.popFirst() {
            switch character {
            case "}" where grouped:
                flush()
                return parts
            case "{":
                guard depth < 12 else { text.append(character); continue }
                flush()
                parts += parse(&input, depth: depth + 1, grouped: true)
            case "^", "_":
                guard let argument = argument(&input, depth: depth) else { text.append(character); continue }
                flush()
                parts.append(.script(argument, raised: character == "^"))
            case "\\":
                let command = input.prefix(while: { $0.isASCII && $0.isLetter })
                input.removeFirst(command.count)
                if command.isEmpty {
                    if let literal = input.popFirst() { text.append(literal) }
                    else { text.append(character) }
                } else if ["frac", "dfrac", "tfrac"].contains(command) {
                    var remaining = input
                    if let top = argument(&remaining, depth: depth), let bottom = argument(&remaining, depth: depth) {
                        flush()
                        parts.append(.fraction(top, bottom))
                        input = remaining
                    } else {
                        text += "\\" + command
                    }
                } else if ["left", "right", "displaystyle", "textstyle"].contains(command) {
                    continue
                } else {
                    text += symbols[String(command)] ?? "\\" + command
                }
            default:
                text.append(character.isWhitespace ? " " : character)
            }
        }
        flush()
        return parts
    }

    private static func argument(_ input: inout Substring, depth: Int) -> [Self]? {
        guard depth < 12 else { return nil }
        input = input.drop(while: { $0.isWhitespace })
        guard let first = input.popFirst() else { return nil }
        if first == "{" { return parse(&input, depth: depth + 1, grouped: true) }
        if first == "\\" {
            let command = input.prefix(while: { $0.isASCII && $0.isLetter })
            input.removeFirst(command.count)
            return [.text(symbols[String(command)] ?? "\\" + command)]
        }
        return [.text(String(first))]
    }

    private static let symbols = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "theta": "θ",
        "lambda": "λ", "mu": "μ", "pi": "π", "sigma": "σ", "omega": "ω",
        "sin": "sin", "cos": "cos", "tan": "tan", "cot": "cot", "log": "log", "ln": "ln",
        "times": "×", "cdot": "·", "pm": "±", "infty": "∞", "quad": "  ", "qquad": "    ",
        "leq": "≤", "geq": "≥", "neq": "≠", "to": "→", "sum": "∑", "int": "∫"
    ]
}

private struct FormulaView: View {
    let source: String
    @ScaledMetric(relativeTo: .body) private var fontSize = 16.0

    var body: some View {
        let parts = FormulaPart.parse(source)
        ViewThatFits(in: .horizontal) {
            expression(parts, size: fontSize).fixedSize()
            expression(parts, size: fontSize * 0.83).fixedSize()
            ScrollView(.horizontal) {
                expression(parts, size: fontSize).fixedSize()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func expression(_ parts: [FormulaPart], size: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(parts.indices, id: \.self) { index in
                part(parts[index], size: size)
            }
        }
    }

    private func part(_ part: FormulaPart, size: Double) -> AnyView {
        switch part {
        case .text(let value):
            return AnyView(Text(verbatim: value).font(.system(size: size, design: .serif)))
        case .script(let value, let raised):
            let offset = size * (raised ? -0.37 : 0.23)
            return AnyView(expression(value, size: size * 0.72)
                .alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] - offset })
        case .fraction(let numerator, let denominator):
            return AnyView(VStack(spacing: 5) {
                expression(numerator, size: size * 0.88)
                expression(denominator, size: size * 0.88)
            }
            .fixedSize(horizontal: true, vertical: true)
            .overlay {
                Capsule().fill(.primary.opacity(0.8)).frame(height: 1)
            }
            .alignmentGuide(.firstTextBaseline) { $0.height / 2 + size * 0.28 })
        }
    }
}

private struct MessageText: View {
    let text: String
    let speed: TypingSpeed
    let startsTyping: Bool
    @State private var reveal: ReplyTextReveal

    init(text: String, startsTyping: Bool, speed: TypingSpeed) {
        self.text = text
        self.speed = speed
        self.startsTyping = startsTyping
        _reveal = State(initialValue: ReplyTextReveal(text: text, isLive: startsTyping))
    }

    var body: some View {
        Group {
            if !startsTyping && !reveal.hasPendingCharacters && reveal.visibleText == text {
                FormattedReply(text: text)
            } else {
                Text(verbatim: reveal.visibleText)
            }
        }
        .onChange(of: text) { reveal.updateTarget($0) }
        .task(id: reveal.hasPendingCharacters) {
            while reveal.hasPendingCharacters {
                do {
                    try await ContinuousClock().sleep(for: reveal.characterInterval(for: speed))
                    try Task.checkCancellation()
                } catch {
                    return
                }
                reveal.advanceFrame(for: speed)
            }
        }
    }
}

struct ReplyTextReveal {
    private(set) var visibleText: String
    private var remaining: ArraySlice<Character> = []

    init(text: String, isLive: Bool) {
        visibleText = isLive ? "" : text
        if isLive {
            remaining = Array(text)[...]
            advance()
        }
    }

    var hasPendingCharacters: Bool { !remaining.isEmpty }

    func characterInterval(for speed: TypingSpeed) -> Duration {
        switch speed {
        case .slow: return .milliseconds(85)
        case .standard: return .milliseconds(58)
        case .fast: return .milliseconds(45)
        }
    }

    mutating func updateTarget(_ text: String) {
        guard visibleText != text else {
            remaining = []
            return
        }
        var targetEnd = text.startIndex
        var visibleEnd = visibleText.startIndex
        while targetEnd != text.endIndex && visibleEnd != visibleText.endIndex &&
                text[targetEnd] == visibleText[visibleEnd] {
            text.formIndex(after: &targetEnd)
            visibleText.formIndex(after: &visibleEnd)
        }
        if visibleEnd != visibleText.endIndex { visibleText.removeSubrange(visibleEnd...) }
        remaining = Array(text[targetEnd...])[...]
    }

    mutating func advance() {
        guard let character = remaining.popFirst() else { return }
        visibleText.append(character)
    }

    mutating func advanceFrame(for speed: TypingSpeed) {
        let maximum = speed == .slow ? 3 : (speed == .standard ? 6 : 10)
        let count = min(maximum, max(1, remaining.count / 16))
        visibleText.append(contentsOf: remaining.prefix(count))
        remaining = remaining.dropFirst(count)
    }
}

private struct DiagnosticsView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var isClearConfirmationPresented = false

    var body: some View {
        List {
            Section("Recent Errors") {
                if viewModel.recentErrors.isEmpty {
                    Text("暂无错误记录")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.recentErrors) { entry in
                        NavigationLink {
                            ErrorDetailView(error: entry.appError)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.appError.title)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if !viewModel.recentErrors.isEmpty {
                Section {
                    Button("Clear Error History", role: .destructive) {
                        isClearConfirmationPresented = true
                    }
                }
            }
        }
        .navigationTitle("Diagnostics")
        .alert("清除错误历史？", isPresented: $isClearConfirmationPresented) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                viewModel.clearErrorHistory()
            }
        } message: {
            Text("只会删除本地脱敏诊断记录。")
        }
    }
}

private struct ErrorDetailView: View {
    let error: AppRequestError

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                Text(error.title)
                    .font(.headline)
                    .foregroundStyle(Color(red: 0.92, green: 0.28, blue: 0.32))

                Text(error.userMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ErrorDetailRow(label: "错误类型", value: error.title)
                if let status = error.httpStatus {
                    ErrorDetailRow(label: "HTTP 状态", value: String(status))
                }
                ErrorDetailRow(label: "错误阶段", value: error.stage.displayName)
                ErrorDetailRow(label: "技术代码", value: error.technicalCode)
                ErrorDetailRow(
                    label: "发生时间",
                    value: error.timestamp.formatted(date: .abbreviated, time: .shortened)
                )
                ErrorDetailRow(label: "请求", value: error.shortRequestID)
                ErrorDetailRow(label: "可以重试", value: error.isRetryable ? "是" : "否")

#if DEBUG
                ErrorDetailRow(label: "Debug Category", value: error.category.rawValue)
#endif
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
        }
        .background(Color.black.ignoresSafeArea())
    }
}

private struct ErrorDetailRow: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption2)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct EmptyConversationView: View {
    let accent: ThemeAccent

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(accent.color)
                .frame(width: 52, height: 52)
                .background(accent.surface, in: Circle())
                .overlay {
                    Circle().strokeBorder(accent.outline, lineWidth: 0.5)
                }
                .accessibilityHidden(true)
            Text("両儀式")
                .font(.title3.weight(.semibold))
            Text("今天想聊些什么？")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }
}

private struct ChatPhotoPreview: View {
    let data: Data

    var body: some View {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 120)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("已选照片")
        }
    }
}

private enum ChatPhoto {
    static func compress(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        for size in [1280, 1024, 768, 512] {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let output = CFDataCreateMutable(nil, 0),
                  let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
            else { continue }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            if CGImageDestinationFinalize(destination), CFDataGetLength(output) <= 512 * 1024 {
                return output as Data
            }
        }
        return nil
    }
}

enum AttachmentRequest {
    case none, agent, text

    var allowsPhoto: Bool { self != .agent }

    func canSend(text: String, hasPhoto: Bool, isLoadingPhoto: Bool) -> Bool {
        guard !isLoadingPhoto else { return false }
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return allowsPhoto ? hasText || hasPhoto : hasText && !hasPhoto
    }

    var title: String {
        switch self {
        case .none: return "不请求"
        case .agent: return "文件附件"
        case .text: return "文本附件"
        }
    }

    var compactTitle: String {
        switch self {
        case .none: return "不请求"
        case .agent: return "文件"
        case .text: return "文本"
        }
    }
}

private struct ComposerView: View {
    let accent: ThemeAccent
    let onSend: (String, AttachmentRequest, Data?) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var text = ""
    @State private var attachmentRequest: AttachmentRequest = .none
    @State private var showAttachmentOptions = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var photo: Data?
    @State private var loadingPhoto = false
    @State private var photoError = false

    private var canSend: Bool {
        attachmentRequest.canSend(text: text, hasPhoto: photo != nil, isLoadingPhoto: loadingPhoto)
    }

    private var usesStackedAttachmentActions: Bool {
        dynamicTypeSize >= .xxLarge
    }

    private var sendHint: String {
        if canSend { return "发送当前消息" }
        if loadingPhoto { return "等待照片处理完成" }
        if attachmentRequest == .agent {
            return photo == nil ? "请说明需要的文件" : "请先移除照片"
        }
        return "输入文字或选择照片后可发送"
    }

    private var attachmentActions: some View {
        let isRequesting = attachmentRequest != .none
        let layout = usesStackedAttachmentActions
            ? AnyLayout(VStackLayout(spacing: 0))
            : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            PhotosPicker(selection: $selectedPhoto, matching: .images) {
                actionLabel(photo == nil ? "照片" : "更换", systemImage: "photo")
            }
            .buttonStyle(.plain)
            .disabled(!attachmentRequest.allowsPhoto)
            .opacity(attachmentRequest.allowsPhoto ? 1 : 0.55)
            .accessibilityLabel(photo == nil ? "发送照片" : "更换照片")
            .accessibilityHint("选择要随消息发送的照片")
            .accessibilityIdentifier("composer.photo")

            Divider()
                .overlay(ChatStyle.hairline)

            Button {
                showAttachmentOptions = true
            } label: {
                actionLabel(
                    "附件",
                    systemImage: "paperclip",
                    selection: isRequesting ? attachmentRequest.compactTitle : nil
                )
            }
            .buttonStyle(.plain)
            .background(isRequesting ? accent.surface : Color.clear)
            .accessibilityLabel("请求附件")
            .accessibilityValue(attachmentRequest.title)
            .accessibilityHint("请 Agent 在回复中附上文件或文本")
            .accessibilityIdentifier("composer.attachmentRequest")
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(ChatStyle.controlFill)
        .clipShape(RoundedRectangle(cornerRadius: ChatStyle.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: ChatStyle.controlRadius)
                .strokeBorder(ChatStyle.hairline, lineWidth: 0.5)
        }
    }

    private func actionLabel(_ title: String, systemImage: String, selection: String? = nil) -> some View {
        HStack(spacing: 5) {
            Image(systemName: selection == nil ? systemImage : "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 18)
                .foregroundStyle(selection == nil ? Color.white.opacity(0.72) : accent.color)
                .accessibilityHidden(true)
            Text(selection ?? title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private var sendButton: some View {
        Button {
            onSend(text, attachmentRequest, photo)
        } label: {
            Label("发送", systemImage: "arrow.up")
                .font(.body.weight(.semibold))
                .foregroundStyle(canSend ? Color.black : ChatStyle.disabledText)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(canSend ? accent.color : Color(white: 0.18), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(
                            canSend ? Color.clear : ChatStyle.hairline,
                            lineWidth: 0.5
                        )
                }
        }
        .buttonStyle(ComposerSendButtonStyle())
        .disabled(!canSend)
        .accessibilityHint(sendHint)
        .accessibilityIdentifier("composer.send")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                composerScroll
                sendButton
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
                    .padding(.bottom, 4)
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .navigationTitle("输入消息")
            .confirmationDialog("请求附件", isPresented: $showAttachmentOptions, titleVisibility: .visible) {
                Button(AttachmentRequest.agent.title) { attachmentRequest = .agent }
                Button(AttachmentRequest.text.title) { attachmentRequest = .text }
                if attachmentRequest != .none {
                    Button(AttachmentRequest.none.title) { attachmentRequest = .none }
                }
                Button("取消", role: .cancel) {}
            }
        }
        .tint(accent.color)
        .task(id: selectedPhoto) { await loadPhoto() }
        .background(Color.black.ignoresSafeArea())
    }

    private var composerScroll: some View {
        ScrollView {
            VStack(spacing: 5) {
                TextField(
                    "",
                    text: $text,
                    prompt: Text("说点什么…").foregroundColor(Color.white.opacity(0.58))
                )
                .foregroundStyle(.white)
                .accessibilityLabel("消息正文")
                .accessibilityHint("轻点后可选择 Apple Watch 系统听写")

                attachmentActions
                if attachmentRequest == .agent {
                    Text(photo == nil ? "请说明需要的文件。此功能需要启用 Bridge 文件投递。" : "请求文件附件前请先移除照片。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if loadingPhoto {
                    ProgressView("正在处理照片")
                } else if let photo {
                    ChatPhotoPreview(data: photo)
                    Button("移除照片", role: .destructive) {
                        selectedPhoto = nil
                        self.photo = nil
                    }
                    Text("照片需要支持视觉输入的模型")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if photoError {
                    Text("无法读取照片，请重新选择。")
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func loadPhoto() async {
        guard let item = selectedPhoto else { return }
        loadingPhoto = true
        photoError = false
        photo = nil
        do {
            let original = try await item.loadTransferable(type: Data.self)
            try Task.checkCancellation()
            let compressed = await Task.detached(priority: .userInitiated) {
                original.flatMap(ChatPhoto.compress)
            }.value
            try Task.checkCancellation()
            photo = compressed
            photoError = photo == nil
        } catch is CancellationError {
            return
        } catch {
            photoError = true
        }
        loadingPhoto = false
    }
}
