import SwiftUI

struct ChatView: View {
    @ObservedObject var viewModel: ChatViewModel
    @EnvironmentObject private var themeManager: ThemeManager
    @State private var selectedPage = 1

    var body: some View {
        ZStack {
            themeManager.theme.resolvedBackgroundColor.ignoresSafeArea()

            TabView(selection: $selectedPage) {
                HistoryPage(viewModel: viewModel, selectedPage: $selectedPage)
                    .tag(0)

                ChatPage(viewModel: viewModel)
                    .tag(1)
            }
            .tabViewStyle(.page)
        }
    }
}

private struct ChatPage: View {
    @ObservedObject var viewModel: ChatViewModel
    @EnvironmentObject private var themeManager: ThemeManager
    @State private var isComposerPresented = false
    @State private var selectedError: AppRequestError?

    private let bottomID = "chat-bottom"

    var body: some View {
        ZStack {
            themeManager.theme.resolvedBackgroundColor.ignoresSafeArea()

            ScrollViewReader { proxy in
                VStack(spacing: 4) {
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            if viewModel.messages.isEmpty {
                                EmptyConversationView()
                            }

                            ForEach(viewModel.messages) { message in
                                let requestError = viewModel.error(for: message)
                                MessageRow(
                                    message: message,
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
                            }

                            if viewModel.isSending {
                                HStack(spacing: 5) {
                                    ProgressView()
                                        .tint(themeManager.theme.resolvedAccentColor)
                                    Text("\(themeManager.theme.assistantName) 正在回复…")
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
                                themeManager.theme.resolvedAccentColor,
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
                .onChange(of: viewModel.messages.count) { _ in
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
    @EnvironmentObject private var themeManager: ThemeManager
    @State private var pendingDeletion: Conversation?

    var body: some View {
        NavigationStack {
            List {
                Button {
                    viewModel.newConversation()
                    selectedPage = 1
                } label: {
                    Label("New Chat", systemImage: "square.and.pencil")
                        .foregroundStyle(themeManager.theme.resolvedAccentColor)
                }
                .disabled(viewModel.isSending)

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
                                                .fill(themeManager.theme.resolvedAccentColor)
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
                            .disabled(viewModel.isSending)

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

                Section {
                    NavigationLink {
                        ThemeSettingsView()
                    } label: {
                        Label("外观与名称", systemImage: "paintpalette")
                    }

                    NavigationLink {
                        ConfigurationView()
                    } label: {
                        Label("Bridge 设置", systemImage: "gearshape")
                    }

                    NavigationLink {
                        DiagnosticsView(viewModel: viewModel)
                    } label: {
                        Label("Diagnostics", systemImage: "stethoscope")
                    }
                }
            }
            .navigationTitle(themeManager.theme.appName)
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

private struct ThemeSettingsView: View {
    @EnvironmentObject private var themeManager: ThemeManager
    @State private var preset: ThemePreset = .defaultTheme
    @State private var appName = ""
    @State private var assistantName = ""
    @State private var accentColor = ""
    @State private var backgroundColor = ""
    @State private var userBubbleColor = ""
    @State private var assistantBubbleColor = ""
    @State private var avatar = ""
    @State private var statusMessage: String?

    var body: some View {
        Form {
            Section("Theme") {
                Picker("Preset", selection: $preset) {
                    ForEach(ThemePreset.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .onChange(of: preset) { selected in
                    guard selected != themeManager.selectedPreset else { return }
                    themeManager.apply(selected)
                    load(themeManager.theme)
                }
            }

            Section("Customization") {
                TextField("App Name", text: $appName)
                TextField("Assistant Name", text: $assistantName)
                TextField("Accent #RRGGBB", text: $accentColor)
                    .textInputAutocapitalization(.characters)
                TextField("Background #RRGGBB", text: $backgroundColor)
                    .textInputAutocapitalization(.characters)
                TextField("User Bubble #RRGGBB", text: $userBubbleColor)
                    .textInputAutocapitalization(.characters)
                TextField("Assistant Bubble #RRGGBB", text: $assistantBubbleColor)
                    .textInputAutocapitalization(.characters)
                TextField("SF Symbol Avatar", text: $avatar)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button("Save as Custom") { saveCustom() }
            }

            Section("Preview") {
                HStack(spacing: 6) {
                    Image(systemName: themeManager.theme.avatar)
                        .foregroundStyle(themeManager.theme.resolvedAccentColor)
                    VStack(alignment: .leading) {
                        Text(themeManager.theme.appName)
                            .font(.caption.weight(.semibold))
                        Text(themeManager.theme.assistantName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Theme")
        .onAppear {
            preset = themeManager.selectedPreset
            load(themeManager.theme)
        }
    }

    private func load(_ theme: ThemeConfig) {
        appName = theme.appName
        assistantName = theme.assistantName
        accentColor = theme.accentColor
        backgroundColor = theme.backgroundColor
        userBubbleColor = theme.userBubbleColor
        assistantBubbleColor = theme.assistantBubbleColor
        avatar = theme.avatar
        statusMessage = nil
    }

    private func saveCustom() {
        themeManager.saveCustom(
            ThemeConfig(
                theme: ThemePreset.custom.rawValue,
                appName: appName,
                assistantName: assistantName,
                accentColor: accentColor,
                backgroundColor: backgroundColor,
                userBubbleColor: userBubbleColor,
                assistantBubbleColor: assistantBubbleColor,
                avatar: avatar
            )
        )
        preset = .custom
        load(themeManager.theme)
        statusMessage = "Custom theme saved locally."
    }
}

private struct ConfigurationView: View {
    @State private var baseURL = AppConfiguration.savedBaseURL
    @State private var token = ""
    @State private var hasStoredToken = AppConfiguration.hasStoredToken
    @State private var statusMessage: String?
    @State private var isError = false

    var body: some View {
        Form {
            Section("Bridge") {
                TextField("https://your-bridge.example.invalid", text: $baseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                SecureField(hasStoredToken ? "Token 已安全保存（留空保持不变）" : "Bridge Token", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button("保存") { save() }
                    .disabled(baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if hasStoredToken {
                    Label("Token 已存储在 Keychain", systemImage: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.caption2)
                        .foregroundStyle(isError ? Color.red : Color.green)
                }
            }

            Section {
                Button("清除本机配置", role: .destructive) { clear() }
            }
        }
        .navigationTitle("设置")
    }

    private func save() {
        do {
            try AppConfiguration.save(baseURL: baseURL, token: token)
            token = ""
            hasStoredToken = true
            isError = false
            statusMessage = "配置已保存。"
        } catch {
            isError = true
            statusMessage = (error as? LocalizedError)?.errorDescription ?? "无法保存配置。"
        }
    }

    private func clear() {
        do {
            try AppConfiguration.clear()
            baseURL = ""
            token = ""
            hasStoredToken = false
            isError = false
            statusMessage = "本机配置已清除。"
        } catch {
            isError = true
            statusMessage = (error as? LocalizedError)?.errorDescription ?? "无法清除配置。"
        }
    }
}

private struct MessageRow: View {
    let message: Message
    let error: AppRequestError?
    let canRetry: Bool
    let onRetry: () -> Void
    let onShowDetails: () -> Void
    @EnvironmentObject private var themeManager: ThemeManager

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                if message.role == .assistant {
                    Image(systemName: themeManager.theme.avatar)
                }
                Text(message.role == .user ? "You" : themeManager.theme.assistantName)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(message.role == .user ? Color.gray : themeManager.theme.resolvedAccentColor)

            Text(message.text)
                .font(.body)
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if message.role == .user && message.deliveryState == .sending {
                HStack(spacing: 4) {
                    ProgressView()
                        .tint(themeManager.theme.resolvedAccentColor)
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
        .background(
            message.role == .user
                ? themeManager.theme.resolvedUserBubbleColor
                : themeManager.theme.resolvedAssistantBubbleColor
        )
        .clipShape(RoundedRectangle(cornerRadius: 9))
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
    @EnvironmentObject private var themeManager: ThemeManager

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
        .background(themeManager.theme.resolvedBackgroundColor.ignoresSafeArea())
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
    @EnvironmentObject private var themeManager: ThemeManager

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: themeManager.theme.avatar)
                .font(.title3)
                .foregroundStyle(themeManager.theme.resolvedAccentColor)
            Text(themeManager.theme.assistantName)
                .font(.headline)
                .foregroundStyle(themeManager.theme.resolvedAccentColor)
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
    @EnvironmentObject private var themeManager: ThemeManager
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
            .tint(themeManager.theme.resolvedAccentColor)
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button("取消", role: .cancel) { dismiss() }
        }
        .padding(.horizontal, 5)
        .background(themeManager.theme.resolvedBackgroundColor.ignoresSafeArea())
    }
}
