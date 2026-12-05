import SwiftUI

struct ChatView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var selectedPage = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $selectedPage) {
                HistoryPage(viewModel: viewModel, selectedPage: $selectedPage)
                    .tag(0)

                ChatPage(viewModel: viewModel, preferences: viewModel.preferences)
                    .tag(1)
            }
            .tabViewStyle(.page)
        }
    }
}

private struct ChatPage: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var preferences: WatchPreferences
    @State private var isComposerPresented = false
    @State private var selectedError: AppRequestError?

    private let bottomID = "chat-bottom"

    var body: some View {
        let showsLiveReply = preferences.replyDisplay != .complete && viewModel.isDisplayingLiveReply
        let messages = showsLiveReply ? viewModel.messages : (viewModel.activeConversation?.messages ?? [])
        let liveReplyID = showsLiveReply ? viewModel.pendingRequest?.jobID : nil
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollViewReader { proxy in
                VStack(spacing: 4) {
                    if viewModel.serverMode == .legacy {
                        Text("Legacy Server Mode")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.yellow)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 5)
                    }

                    ScrollView {
                        LazyVStack(spacing: 5) {
                            if messages.isEmpty {
                                EmptyConversationView()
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
                                    error: requestError,
                                    canRetry: requestError?.isRetryable ?? true,
                                    onRetry: {
                                        viewModel.retry(messageID: message.id)
                                    },
                                    onShowDetails: {
                                        selectedError = viewModel.diagnosticError(for: message)
                                    }
                                )
                                .id(message.id)
                                .onAppear {
                                    if hasNewReply { viewModel.replyRevealDidStart(message.id) }
                                }
                                .onChange(of: hasNewReply) { isNew in
                                    if isNew { viewModel.replyRevealDidStart(message.id) }
                                }
                            }

                            if viewModel.isSending && !showsLiveReply {
                                HStack(spacing: 5) {
                                    ProgressView()
                                        .tint(Color(red: 0.58, green: 0.08, blue: 0.10))
                                    Text("两仪式正在回复…")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 5)
                            }

                            Color.clear.frame(height: 1).id(bottomID)
                        }
                        .padding(.horizontal, 4)
                    }

                    Button {
                        isComposerPresented = true
                    } label: {
                        Label("输入 / 语音", systemImage: "mic.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
                            .background(
                                Color(red: 0.48, green: 0.05, blue: 0.08),
                                in: RoundedRectangle(cornerRadius: 10)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isSending)
                    .opacity(viewModel.isSending ? 0.45 : 1)
                    .accessibilityHint("打开 Apple Watch 系统输入，可使用听写")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .sheet(isPresented: $isComposerPresented) {
                    ComposerView { text in
                        isComposerPresented = false
                        viewModel.send(text)
                    }
                }
                .sheet(item: $selectedError) { error in
                    ErrorDetailView(error: error)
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
    @Binding var selectedPage: Int
    @State private var pendingDeletion: Conversation?

    var body: some View {
        NavigationStack {
            List {
                Button {
                    viewModel.newConversation()
                    selectedPage = 1
                } label: {
                    Label("New Chat", systemImage: "square.and.pencil")
                        .foregroundStyle(Color(red: 0.82, green: 0.18, blue: 0.22))
                }
                .disabled(viewModel.isSending)

                NavigationLink {
                    WatchSettingsView(viewModel: viewModel, preferences: viewModel.preferences)
                } label: {
                    Label("设置", systemImage: "gearshape")
                }

                Section("聊天历史") {
                    ForEach(viewModel.conversations) { conversation in
                        HStack(spacing: 5) {
                            Button {
                                viewModel.selectConversation(conversation.id)
                                selectedPage = 1
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 3) {
                                        if conversation.id == viewModel.activeConversationID {
                                            Circle()
                                                .fill(Color(red: 0.75, green: 0.12, blue: 0.16))
                                                .frame(width: 5, height: 5)
                                        }
                                        Text(conversation.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)

                                        Spacer(minLength: 2)

                                        Text(formatted(conversation.updatedAt))
                                            .font(.system(size: 9))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Text(preview(for: conversation))
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                pendingDeletion = conversation
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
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
    @State private var thinkingLevels: [ThinkingLevel]?

    var body: some View {
        List {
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
                if let thinkingLevels, thinkingLevels.count > 1 {
                    Picker("思考强度", selection: Binding(
                        get: { thinkingLevels.contains(preferences.thinkingLevel) ? preferences.thinkingLevel : .off },
                        set: { preferences.thinkingLevel = $0 }
                    )) {
                        ForEach(thinkingLevels, id: \.self) { level in
                            Text(level.title).tag(level)
                        }
                    }
                } else {
                    LabeledContent("思考强度", value: thinkingLevels == nil ? "检查中…" : "当前不可用")
                }
            } header: {
                Text("模型")
            } footer: {
                Text("档位用于新请求。开启思考后，正文可能接近生成完成才出现。")
            }
            Section("通知") {
                Toggle("回复完成提醒", isOn: $preferences.replyNotificationsEnabled)
                if preferences.replyNotificationsEnabled {
                    Toggle("显示回复摘要", isOn: $preferences.notificationPreview)
                }
            }
            Section("诊断与关于") {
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
            thinkingLevels = (try? await viewModel.fetchThinkingLevels()) ?? []
        }
        .onChange(of: preferences.replyNotificationsEnabled) { enabled in
            if enabled {
                Task { await notificationManager.configureForLaunch() }
            }
        }
    }
}

private struct MessageRow: View {
    let message: Message
    let startsTyping: Bool
    let replyDisplay: ReplyDisplay
    let typingSpeed: TypingSpeed
    let textSize: ChatTextSize
    let error: AppRequestError?
    let canRetry: Bool
    let onRetry: () -> Void
    let onShowDetails: () -> Void
    @ScaledMetric(relativeTo: .body) private var largerSize = 20.0
    @ScaledMetric(relativeTo: .body) private var largestSize = 23.0

    private var messageFont: Font {
        switch textSize {
        case .system: return .body
        case .larger: return .system(size: largerSize)
        case .largest: return .system(size: largestSize)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(message.role == .user ? "你" : "两仪式")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(message.role == .user ? Color.gray : Color(red: 0.82, green: 0.18, blue: 0.22))

            Group {
                if replyDisplay == .typewriter && message.role == .assistant {
                    MessageText(text: message.text, startsTyping: startsTyping, speed: typingSpeed)
                } else {
                    Text(message.text)
                }
            }
                .font(messageFont)
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if message.role == .user && message.deliveryState == .sending {
                HStack(spacing: 4) {
                    ProgressView()
                        .tint(Color(red: 0.72, green: 0.14, blue: 0.18))
                        .scaleEffect(0.7)
                    Text("发送中")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if message.role == .user && message.deliveryState == .failed {
                VStack(alignment: .leading, spacing: 3) {
                    Text("⚠️ \(error?.title ?? "请求失败")")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color(red: 0.96, green: 0.42, blue: 0.44))

                    Text(error?.userMessage ?? "请求未能完成，可以查看详情")
                        .font(.system(size: 9))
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
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(message.role == .user ? Color(white: 0.13) : Color(red: 0.16, green: 0.035, blue: 0.045))
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }
}

private struct MessageText: View {
    private struct Update: Equatable {
        let text: String
        let speed: TypingSpeed
    }

    let text: String
    let speed: TypingSpeed
    @State private var reveal: ReplyTextReveal
    @State private var lastCharacterAt = ContinuousClock.now

    init(text: String, startsTyping: Bool, speed: TypingSpeed) {
        self.text = text
        self.speed = speed
        _reveal = State(initialValue: ReplyTextReveal(text: text, isLive: startsTyping))
    }

    var body: some View {
        Text(reveal.visibleText)
            .task(id: Update(text: text, speed: speed)) { await revealCharacters() }
    }

    private func revealCharacters() async {
        guard !Task.isCancelled else { return }
        reveal.updateTarget(text)
        let clock = ContinuousClock()
        while reveal.hasPendingCharacters {
            // A new snapshot can restart this task while a character is waiting.
            let deadline = lastCharacterAt + reveal.characterInterval(for: speed)
            do {
                try await clock.sleep(until: deadline)
                try Task.checkCancellation()
            } catch {
                return
            }
            reveal.advance()
            lastCharacterAt = clock.now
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
        let standard: Int64 = remaining.count >= 24 ? 18 : (remaining.count >= 8 ? 28 : 40)
        switch speed {
        case .slow: return .milliseconds(standard + 20)
        case .standard: return .milliseconds(standard)
        case .fast: return .milliseconds(max(17, standard - 12))
        }
    }

    mutating func updateTarget(_ text: String) {
        guard visibleText != text else {
            remaining = []
            return
        }
        let characters = Array(text)
        let sharedPrefix = zip(visibleText, characters).prefix { $0 == $1 }.count
        if sharedPrefix < visibleText.count {
            visibleText = String(characters.prefix(sharedPrefix))
        }
        remaining = characters.dropFirst(sharedPrefix)
    }

    mutating func advance() {
        guard let character = remaining.popFirst() else { return }
        visibleText.append(character)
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
    var body: some View {
        VStack(spacing: 6) {
            Text("両儀式")
                .font(.headline)
                .foregroundStyle(Color(red: 0.75, green: 0.12, blue: 0.16))
            Text("点击下方按钮开始对话\n系统输入中可直接使用听写")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 16)
    }
}

private struct ComposerView: View {
    let onSend: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(spacing: 8) {
            Text("输入消息")
                .font(.headline)

            TextField("说点什么…", text: $text)
                .accessibilityHint("轻点后可选择 Apple Watch 系统听写")

            Button("发送") {
                onSend(text)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.48, green: 0.05, blue: 0.08))
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button("取消", role: .cancel) { dismiss() }
        }
        .padding(.horizontal, 5)
        .background(Color.black.ignoresSafeArea())
    }
}
