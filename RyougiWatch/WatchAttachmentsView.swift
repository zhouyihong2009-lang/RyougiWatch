import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

struct WatchAttachment: Codable, Identifiable, Equatable, Transferable {
    static let maximumBytes = 4096
    static let requestFormat = """
    请将要发送给手表的小型 UTF-8 文本文件放在独立的 Markdown 围栏内。开头写 ```file:文件名.txt，最后另起一行写 ```。文件内容最多 4 KiB。如果正文含有三反引号，使用更长的围栏。文件名使用文字、数字、点、空格、连字符或下划线。
    """

    let id: UUID
    let name: String
    let text: String

    init(name: String, text: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.utf8.count <= 96, name.first != ".",
              let extensionStart = name.lastIndex(of: "."),
              !name[name.index(after: extensionStart)...].isEmpty,
              name.allSatisfy({ $0.isLetter || $0.isNumber || " .-_".contains($0) }) else {
            throw WatchAttachmentError.invalidName
        }
        guard !text.isEmpty, text.utf8.count <= Self.maximumBytes,
              !text.unicodeScalars.contains(where: {
                  ($0.value < 32 && ![9, 10, 13].contains($0.value)) || $0.value == 127
              }) else {
            throw WatchAttachmentError.invalidText
        }
        self.id = UUID()
        self.name = name
        self.text = text
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { attachment in
            Data(attachment.text.utf8)
        }
        .suggestedFileName { $0.name }
    }

    func message(instruction: String) throws -> String {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard instruction.utf8.count <= 512 else { throw WatchAttachmentError.instructionTooLong }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = try encoder.encode(["filename": name, "content": text])
        let request = instruction.isEmpty ? "请阅读这份文本附件。" : instruction
        return request + "\n附件（UTF-8，JSON 格式）\n" + String(decoding: json, as: UTF8.self)
    }
}

enum WatchAttachmentError: LocalizedError {
    case invalidName, invalidText, instructionTooLong, storageFull

    var errorDescription: String? {
        switch self {
        case .invalidName: return "请输入有效的文件名，例如 笔记.txt。"
        case .invalidText: return "请输入 UTF-8 文本，文件大小需在 1 字节至 4 KiB 之间。"
        case .instructionTooLong: return "发送说明最多 512 字节。"
        case .storageFull: return "附件列表已满。删除一个附件后再保存。"
        }
    }
}

struct WatchAttachmentStore {
    let directory: URL

    static var local: Self {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return Self(directory: base.appendingPathComponent("RyougiWatch", isDirectory: true))
    }

    private var archive: URL { directory.appendingPathComponent("attachments.json") }

    func load() throws -> [WatchAttachment] {
        guard FileManager.default.fileExists(atPath: archive.path) else { return [] }
        return try JSONDecoder().decode([WatchAttachment].self, from: Data(contentsOf: archive))
    }

    func save(_ attachment: WatchAttachment) throws {
        var attachments = try load()
        if attachments.contains(where: { $0.name == attachment.name && $0.text == attachment.text }) { return }
        guard attachments.count < 40 else { throw WatchAttachmentError.storageFull }
        attachments.insert(attachment, at: 0)
        try write(attachments)
    }

    func remove(_ attachment: WatchAttachment) throws {
        try write(load().filter { $0.id != attachment.id })
    }

    private func write(_ attachments: [WatchAttachment]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(attachments).write(to: archive, options: .atomic)
    }
}

struct WatchAttachmentsView: View {
    let canSend: Bool
    let onSend: (String) -> Void
    @State private var attachments: [WatchAttachment] = []
    @State private var failure: String?
    @State private var creating = false

    private let store = WatchAttachmentStore.local

    var body: some View {
        List {
            Button {
                creating = true
            } label: {
                Label("新建文本", systemImage: "plus")
            }
            if attachments.isEmpty {
                Text("聊天中的文本附件可以保存到这里。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(attachments) { attachment in
                NavigationLink {
                    AttachmentDetail(attachment: attachment, canSend: canSend, onSend: onSend)
                } label: {
                    Label {
                        Text(verbatim: attachment.name)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    } icon: {
                        Image(systemName: "doc.text")
                    }
                    .frame(minHeight: 44)
                }
                .swipeActions {
                    Button(role: .destructive) {
                        do {
                            try store.remove(attachment)
                            reload()
                        } catch {
                            failure = error.localizedDescription
                        }
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("附件")
        .onAppear(perform: reload)
        .sheet(isPresented: $creating, onDismiss: reload) {
            NewAttachmentView()
        }
        .alert("附件读取或删除失败", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func reload() {
        do {
            attachments = try store.load()
        } catch {
            failure = error.localizedDescription
        }
    }
}

struct ReceivedAttachmentView: View {
    let attachment: WatchAttachment
    @State private var reading = false
    @State private var saved = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label {
                Text(verbatim: attachment.name)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            } icon: {
                Image(systemName: "doc.text")
            }
            .font(.caption.weight(.semibold))
            Text(verbatim: attachment.text)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            if let failure {
                Text(failure).font(.caption2).foregroundStyle(.red)
            }
            Button {
                reading = true
            } label: {
                Label("打开阅读", systemImage: "book")
            }
            .font(.caption2)
            .sheet(isPresented: $reading) {
                NavigationStack { WatchTextReader(name: attachment.name, text: attachment.text) }
            }
            Button(saved ? "已保存" : "保存附件") {
                do {
                    try WatchAttachmentStore.local.save(attachment)
                    saved = true
                    failure = nil
                } catch {
                    failure = error.localizedDescription
                }
            }
            .font(.caption2)
            .frame(minHeight: 36)
            .disabled(saved)
            ShareLink(item: attachment, preview: SharePreview(attachment.name)) {
                Label("分享附件", systemImage: "square.and.arrow.up")
            }
            .font(.caption2)
            .frame(minHeight: 36)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        }
    }
}

private struct NewAttachmentView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var contents = ""
    @State private var failure: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                TextField("文件名，例如 笔记.txt", text: $name)
                TextField("文本内容", text: $contents, axis: .vertical)
                    .lineLimit(3...6)
                if let failure {
                    Text(failure).font(.caption).foregroundStyle(.red)
                }
                Button("保存") {
                    do {
                        let filename = name.contains(".") ? name : name.trimmingCharacters(in: .whitespacesAndNewlines) + ".txt"
                        try WatchAttachmentStore.local.save(WatchAttachment(name: filename, text: contents))
                        dismiss()
                    } catch {
                        failure = error.localizedDescription
                    }
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || contents.isEmpty)
                Button("取消", role: .cancel) { dismiss() }
            }
            .padding(.horizontal, 4)
        }
    }
}

private struct AttachmentDetail: View {
    let attachment: WatchAttachment
    let canSend: Bool
    let onSend: (String) -> Void
    @State private var instruction = ""
    @State private var failure: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: attachment.name)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                NavigationLink {
                    WatchTextReader(name: attachment.name, text: attachment.text)
                } label: {
                    Label("打开阅读", systemImage: "book")
                }
                TextField("发送说明（可选）", text: $instruction)
                if let failure {
                    Text(failure).font(.caption).foregroundStyle(.red)
                }
                Button("发给 OpenClaw") {
                    do {
                        onSend(try attachment.message(instruction: instruction))
                    } catch {
                        failure = error.localizedDescription
                    }
                }
                .disabled(!canSend)
                ShareLink(item: attachment, preview: SharePreview(attachment.name)) {
                    Label("分享附件", systemImage: "square.and.arrow.up")
                }
            }
        }
        .navigationTitle("附件详情")
    }
}
