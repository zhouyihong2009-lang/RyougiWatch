import SwiftUI

struct AgentModeGate: View {
    @ObservedObject var preferences: WatchPreferences

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(preferences.themeAccent.color)
                Text("RyougiCodex")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Toggle("开启 Agent 模式", isOn: $preferences.agentEnabled)
                    .font(.footnote.weight(.semibold))
                    .padding(9)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                Text("OpenClaw 可以按服务器权限运行命令、编辑文件和联网。请确认任务范围后再发送。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct AgentToolbar: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var preferences: WatchPreferences
    @Binding var ready: Bool
    @State private var showWorkspace = false
    @State private var status: String?
    @State private var supportsSearch = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Label("RyougiCodex", systemImage: "chevron.left.forwardslash.chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(preferences.themeAccent.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button {
                    showWorkspace = true
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .frame(minWidth: 36, minHeight: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("会话与扩展")
            }
            if let status {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !ready {
                    Button("重新连接") { Task { await connect() } }
                        .buttonStyle(.plain)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(preferences.themeAccent.color)
                        .frame(minHeight: 30)
                }
            }
        }
        .padding(.horizontal, 8)
        .task { await connect() }
        .sheet(isPresented: $showWorkspace) {
            AgentWorkspaceView(viewModel: viewModel, preferences: preferences, ready: ready,
                               supportsSearch: supportsSearch)
        }
    }

    private func connect() async {
        do {
            let health = try await viewModel.bridgeHealth(refresh: true)
            ready = health.supportsAgentMode
            supportsSearch = health.supportsBridgeWebSearch
            status = ready ? nil : "Bridge 尚未配置 Agent 模式。"
        } catch {
            guard !Task.isCancelled else { return }
            ready = false
            supportsSearch = false
            status = "无法连接 Bridge。"
        }
    }
}

private struct AgentWorkspaceView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var preferences: WatchPreferences
    @Environment(\.dismiss) private var dismiss
    let ready: Bool
    let supportsSearch: Bool

    var body: some View {
        NavigationStack {
            List {
                Section("会话") {
                    Button {
                        viewModel.newConversation()
                        dismiss()
                    } label: {
                        Label("新建任务", systemImage: "square.and.pencil")
                    }
                    .disabled(viewModel.isSending)
                    ForEach(viewModel.conversations.filter { !$0.messages.isEmpty }) { conversation in
                        Button {
                            viewModel.selectConversation(conversation.id)
                            dismiss()
                        } label: {
                            Label(conversation.title, systemImage: conversation.id == viewModel.activeConversationID
                                  ? "checkmark.circle.fill" : "bubble.left")
                                .lineLimit(2)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                viewModel.deleteConversation(conversation.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            .disabled(viewModel.pendingRequest?.conversationID == conversation.id && viewModel.isSending)
                        }
                    }
                }
                Section("选项") {
                    NavigationLink {
                        AgentExtensionsView(viewModel: viewModel)
                    } label: {
                        Label(viewModel.selectedAgentExtension?.name ?? "插件与技能", systemImage: "puzzlepiece.extension")
                    }
                    .disabled(!ready)
                    Toggle("Bridge 联网搜索", isOn: $preferences.bridgeWebSearch)
                        .disabled(!supportsSearch && !preferences.bridgeWebSearch)
                    Button {
                        dismiss()
                        preferences.agentEnabled = false
                    } label: {
                        Label("关闭 Agent 模式", systemImage: "power")
                    }
                }
            }
            .navigationTitle("RyougiCodex")
        }
    }
}

private struct AgentExtensionsView: View {
    @ObservedObject var viewModel: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var inventory: AgentExtensionInventory?
    @State private var failed = false
    @State private var loading = false

    var body: some View {
        List {
            Section {
                Button {
                    viewModel.selectedAgentExtension = nil
                    dismiss()
                } label: {
                    Label("自动选择", systemImage: viewModel.selectedAgentExtension == nil ? "checkmark.circle.fill" : "wand.and.stars")
                }
                Button {
                    Task { await reload() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(loading)
                if loading { ProgressView() }
                if failed { Text("无法读取扩展，请重试。").foregroundStyle(.secondary) }
                if let inventory, !inventory.pluginsComplete || !inventory.skillsComplete {
                    Text("当前 Gateway 只返回了部分扩展。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if let inventory {
                entries("技能", rows: inventory.rows.filter { $0.kind == "skill" })
                entries("插件", rows: inventory.rows.filter { $0.kind == "plugin" })
                if inventory.rows.isEmpty { Text("OpenClaw 未返回可列出的扩展。").font(.caption2) }
            }
        }
        .navigationTitle("插件与技能")
        .task {
            await reload()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(25)) }
                catch { return }
                await reload()
            }
        }
    }

    private func entries(_ title: String, rows: [AgentExtension]) -> some View {
        Section(title) {
            ForEach(rows, id: \.rowID) { row in
                Button {
                    viewModel.selectedAgentExtension = row
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.name)
                        if !row.available {
                            Text("当前不可用").font(.caption2).foregroundStyle(.secondary)
                        } else if row == viewModel.selectedAgentExtension {
                            Text("已选择").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!row.available)
            }
        }
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        failed = false
        defer { loading = false }
        do {
            let result = try await viewModel.agentExtensions()
            guard !Task.isCancelled else { return }
            inventory = result
            if let selected = viewModel.selectedAgentExtension {
                let sourceComplete = selected.kind == "skill" ? result.skillsComplete : result.pluginsComplete
                if sourceComplete && !result.rows.contains(where: { $0.rowID == selected.rowID && $0.available }) {
                    viewModel.selectedAgentExtension = nil
                }
            }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

struct AgentActivityView: View {
    let activity: [AgentActivity]
    let summary: String?
    @State private var expanded = false

    var body: some View {
        if !activity.isEmpty || summary != nil {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack {
                        Label("执行记录", systemImage: "list.bullet.rectangle")
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "已展开" : "已折叠")
                if expanded {
                    if let summary {
                        Text("思考摘要").font(.caption2.weight(.semibold))
                        Text(verbatim: summary).foregroundStyle(.secondary)
                    }
                    ForEach(activity) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(entry.title, systemImage: icon(for: entry))
                                .font(.system(.caption2, design: .monospaced).weight(.medium))
                            if let detail = entry.detail {
                                Text(verbatim: detail)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.caption2)
        }
    }

    private func icon(for entry: AgentActivity) -> String {
        switch entry.phase {
        case "start": return "play.circle"
        case "result": return "checkmark.circle"
        case "error": return "exclamationmark.circle"
        default: return "list.bullet"
        }
    }
}

struct PersonaSettingsView: View {
    @ObservedObject var preferences: WatchPreferences
    @State private var draft = ""

    var body: some View {
        List {
            Section {
                TextField("例如：简洁、冷静，先给结论", text: $draft)
                    .onChange(of: draft) { value in
                        if value.utf8.count <= 4096 { preferences.persona = value }
                    }
                if !draft.isEmpty {
                    Button("清除", role: .destructive) { draft = "" }
                }
            } footer: {
                Text(draft.utf8.count > 4096 ? "设定超过 4 KiB，已保留原设定。" : "适用于外接模型。可以设定性格、称呼和回答风格。")
            }
        }
        .navigationTitle("角色设定")
        .onAppear { draft = preferences.persona }
    }
}

struct ModelEffortPicker: View {
    let model: ManagedModel
    @ObservedObject var preferences: WatchPreferences
    let manual: Bool
    @State private var showCustomValue = false
    @State private var draft = ""

    var body: some View {
        let saved = preferences.modelEfforts[model.id]
        let fallback = model.provider == "DeepSeek" ? ProviderProtocol.deepseek.efforts : ProviderProtocol.compatible.efforts
        let available = model.efforts.isEmpty && manual ? fallback : model.efforts
        let custom = saved.flatMap { model.efforts.isEmpty && manual && !available.contains($0) ? $0 : nil }
        let options = available + (custom.map { [$0] } ?? [])
        if options.isEmpty {
            LabeledContent("思考强度", value: "上游默认")
        } else {
            Picker("思考强度", selection: Binding(
                get: { saved.flatMap { options.contains($0) ? $0 : nil } ?? "default" },
                set: { preferences.modelEfforts[model.id] = $0 == "default" ? nil : $0 }
            )) {
                Text("上游默认").tag("default")
                ForEach(options, id: \.self) { level in Text(verbatim: level).tag(level) }
            }
        }
        if model.efforts.isEmpty && manual {
            Button("输入其他档位") {
                draft = saved ?? ""
                showCustomValue = true
            }
            Text("上游未公布档位。请按供应商文档选择，模型可能拒绝不支持的档位。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            .sheet(isPresented: $showCustomValue) {
                NavigationStack {
                    List {
                        TextField("reasoning_effort", text: $draft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("使用此档位") {
                            preferences.modelEfforts[model.id] = sanitized
                            showCustomValue = false
                        }
                        .disabled(sanitized == "default" || sanitized.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.-]{0,31}/) == nil)
                    }
                    .navigationTitle("自定义档位")
                }
            }
        }
    }

    private var sanitized: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct RegenerateReplyView: View {
    let viewModel: ChatViewModel
    @ObservedObject var preferences: WatchPreferences
    let reply: Message
    @Environment(\.dismiss) private var dismiss
    @State private var health: BridgeHealth?
    @State private var selectedModel: String?

    var body: some View {
        NavigationStack {
            List {
                if !viewModel.agentMode {
                    Picker("使用模型", selection: $selectedModel) {
                        Text("OpenClaw").tag(Optional<String>.none)
                        ForEach(health?.supportedDirectModels ?? [], id: \.self) { route in
                            Text(health?.modelDetails(for: route)?.name ?? route).tag(Optional(route))
                        }
                        if let selectedModel, health?.supportedDirectModels.contains(selectedModel) != true {
                            Text(selectedModel).tag(Optional(selectedModel))
                        }
                    }
                    if let model = health?.modelDetails(for: selectedModel) {
                        ModelEffortPicker(model: model, preferences: preferences, manual: health?.supportsManualEffort == true)
                    }
                } else {
                    Text("重新发送会启动新的 Agent 任务，OpenClaw 可能再次执行操作。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    viewModel.regenerate(reply, model: selectedModel)
                    dismiss()
                } label: {
                    Label("重新回复", systemImage: "arrow.clockwise")
                }
            }
            .navigationTitle("重新回复")
            .onAppear { selectedModel = preferences.directModel }
        }
        .task {
            if !viewModel.agentMode { health = try? await viewModel.bridgeHealth(refresh: true) }
        }
    }
}
