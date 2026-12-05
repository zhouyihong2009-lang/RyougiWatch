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

private extension ThemeAccent {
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
}

struct ChatView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var preferences: WatchPreferences
    @State private var selectedPage = 1

    init(viewModel: ChatViewModel) {
        self.viewModel = viewModel
        self.preferences = viewModel.preferences
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $selectedPage) {
                HistoryPage(viewModel: viewModel, preferences: preferences, selectedPage: $selectedPage)
                    .tag(0)

                ChatPage(viewModel: viewModel, preferences: viewModel.preferences, live: viewModel.live)
                    .tag(1)
            }
            .tabViewStyle(.page)
        }
        .tint(preferences.themeAccent.color)
    }
}

private struct ChatPage: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var preferences: WatchPreferences
    @ObservedObject var live: LiveChat
    @State private var isComposerPresented = false
    @State private var selectedError: AppRequestError?
    @State private var selectedThinkingSummary: String?

    private let bottomID = "chat-bottom"

    var body: some View {
        let showsLiveReply = preferences.replyDisplay != .complete && viewModel.isDisplayingLiveReply
        let messages = showsLiveReply ? viewModel.messages : (viewModel.activeConversation?.messages ?? [])
        let liveReplyID = showsLiveReply ? viewModel.pendingRequest?.jobID : nil
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollViewReader { proxy in
                VStack(spacing: 6) {
                    if viewModel.serverMode == .legacy {
                        Text("Legacy Server Mode")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.yellow)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 5)
                    }

                    ScrollView {
                        LazyVStack(spacing: 9) {
                            if messages.isEmpty {
                                EmptyConversationView(accent: preferences.themeAccent)
                            }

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
                                    canRetry: !viewModel.isSending && (requestError?.isRetryable ?? true),
                                    onRetry: {
                                        viewModel.retry(messageID: message.id)
                                    },
                                    onShowDetails: {
                                        selectedError = viewModel.diagnosticError(for: message)
                                    }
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

                            if viewModel.isSending,
                               viewModel.pendingRequest?.conversationID == viewModel.activeConversationID {
                                VStack(alignment: .leading, spacing: 3) {
                                    Label(
                                        live.progress.title(direct: viewModel.pendingRequest?.directModel != nil),
                                        systemImage: live.progress == .reconnecting ? "arrow.clockwise" : "waveform"
                                    )
                                    .foregroundStyle(.secondary)
                                    if preferences.showThinkingSummary, let preview = live.thinkingPreview {
                                        Button {
                                            selectedThinkingSummary = preview
                                        } label: {
                                            Label("思考摘要", systemImage: "text.bubble")
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .font(.caption2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                            }

                            Color.clear.frame(height: 1).id(bottomID)
                        }
                        .padding(.horizontal, 3)
                    }

                    Button {
                        isComposerPresented = true
                    } label: {
                        Label("发消息", systemImage: "mic.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(preferences.themeAccent.color, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isSending)
                    .opacity(viewModel.isSending ? 0.45 : 1)
                    .accessibilityHint("打开 Apple Watch 系统输入，可使用听写")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .sheet(isPresented: $isComposerPresented) {
                    ComposerView(accent: preferences.themeAccent) { text, requestAttachment, photo in
                        isComposerPresented = false
                        if requestAttachment {
                            viewModel.send(text + "\n\n" + WatchAttachment.requestFormat, useOpenClaw: true, photo: photo)
                        } else {
                            viewModel.send(text, photo: photo)
                        }
                    }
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
                .onAppear { scrollToBottom(proxy, animated: false) }
                .onChange(of: messages.count) { _ in
                    scrollToBottom(proxy, animated: true)
                }
                .onChange(of: viewModel.isSending) { _ in
                    scrollToBottom(proxy, animated: true)
                }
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
    @State private var health: BridgeHealth?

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
                        ForEach(models, id: \.self) { model in
                            Text(verbatim: modelDisplayName(model)).tag(Optional(model))
                        }
                        if let saved = preferences.directModel, !models.contains(saved) {
                            Text("\(modelDisplayName(saved))（不可用）").tag(Optional(saved))
                        }
                    }
                }
                if preferences.directModel == nil, let thinkingLevels = health?.supportedThinkingLevels,
                   thinkingLevels.count > 1 {
                    Picker("思考强度", selection: Binding(
                        get: { thinkingLevels.contains(preferences.thinkingLevel) ? preferences.thinkingLevel : .off },
                        set: { preferences.thinkingLevel = $0 }
                    )) {
                        ForEach(thinkingLevels, id: \.self) { level in
                            Text(level.title).tag(level)
                        }
                    }
                } else if preferences.directModel == nil {
                    LabeledContent("思考强度", value: health == nil ? "等待连接" : "当前不可用")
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
        .task {
            health = try? await viewModel.bridgeHealth(refresh: true)
        }
        .onChange(of: preferences.replyNotificationsEnabled) { enabled in
            if enabled {
                Task { await notificationManager.configureForLaunch() }
            }
        }
    }
}

private struct BridgePairingView: View {
    @State private var baseURL: String
    @State private var token = ""
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss

    init() {
        _baseURL = State(initialValue: AppConfiguration.storedBridgeBaseURLString ?? "")
    }

    var body: some View {
        List {
            Section("Bridge 地址") {
                TextField("https://bridge.example.com", text: $baseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Section {
                SecureField("Bridge Token", text: $token)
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
            } footer: {
                Text(saveFailed
                    ? "配置未保存。请检查地址并重试。"
                    : "地址保存在本机；Token 存入钥匙串。请输入你自己的 Bridge 配置。")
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
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 32)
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
                        .frame(minHeight: 36)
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
    let onRetry: () -> Void
    let onShowDetails: () -> Void
    @ScaledMetric(relativeTo: .body) private var largerSize = 20.0
    @ScaledMetric(relativeTo: .body) private var largestSize = 23.0

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.startsTyping == rhs.startsTyping &&
            lhs.replyDisplay == rhs.replyDisplay && lhs.typingSpeed == rhs.typingSpeed &&
            lhs.textSize == rhs.textSize && lhs.accent == rhs.accent &&
            lhs.error == rhs.error && lhs.canRetry == rhs.canRetry
    }

    private var messageFont: Font {
        switch textSize {
        case .system: return .body
        case .larger: return .system(size: largerSize)
        case .largest: return .system(size: largestSize)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(message.role == .user ? "你" : "两仪式")
                    .foregroundStyle(message.role == .user ? Color.secondary : accent.color)
                Spacer(minLength: 4)
                if message.role == .assistant && !startsTyping {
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
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(message.role == .user ? Color(white: 0.14) : accent.surface,
                    in: RoundedRectangle(cornerRadius: 15))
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
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 7))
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

private struct FormulaView: View {
    let source: String

    var body: some View {
        Group {
            if let parts = source.wholeMatch(of: #/\\frac\{([^{}]+)\}\{([^{}]+)\}/#) {
                VStack(spacing: 2) {
                    Text(verbatim: Self.symbols(String(parts.1)))
                    Divider()
                    Text(verbatim: Self.symbols(String(parts.2)))
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: Self.symbols(source))
            }
        }
        .font(.system(.body, design: .serif))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 3)
    }

    private static func symbols(_ source: String) -> String {
        let commands = [
            "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "theta": "θ",
            "lambda": "λ", "mu": "μ", "pi": "π", "sigma": "σ", "omega": "ω",
            "times": "×", "cdot": "·", "pm": "±", "infty": "∞",
            "leq": "≤", "geq": "≥", "neq": "≠", "to": "→", "sum": "∑", "int": "∫"
        ]
        let matches = source.matches(of: #/\\([A-Za-z]+)/#)
        var result = source
        for match in matches.reversed() {
            if let symbol = commands[String(match.1)] {
                result.replaceSubrange(match.range, with: symbol)
            }
        }
        return result
            .replacingOccurrences(of: "^2", with: "²")
            .replacingOccurrences(of: "^3", with: "³")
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
        VStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(accent.color)
                .frame(width: 54, height: 54)
                .background(accent.surface, in: Circle())
                .accessibilityHidden(true)
            Text("両儀式")
                .font(.title3.weight(.semibold))
            Text("今天想聊些什么？")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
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

private struct ComposerView: View {
    let accent: ThemeAccent
    let onSend: (String, Bool, Data?) -> Void
    @State private var text = ""
    @State private var requestAttachment = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var photo: Data?
    @State private var loadingPhoto = false
    @State private var photoError = false

    private var canSend: Bool {
        !loadingPhoto && (photo != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    TextField("说点什么…", text: $text)
                        .accessibilityHint("轻点后可选择 Apple Watch 系统听写")

                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label(photo == nil ? "添加照片" : "更换照片", systemImage: "photo")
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

                    Toggle("请求文本附件", isOn: $requestAttachment)
                        .font(.subheadline)

                    Button {
                        onSend(text, requestAttachment, photo)
                    } label: {
                        Label("发送", systemImage: "arrow.up")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(canSend ? Color.black : Color.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(canSend ? accent.color : Color(white: 0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                }
                .padding(.horizontal, 4)
            }
            .navigationTitle("输入消息")
        }
        .tint(accent.color)
        .task(id: selectedPhoto) {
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
        .background(Color.black.ignoresSafeArea())
    }
}
