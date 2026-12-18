import SwiftUI
import UniformTypeIdentifiers

struct WatchTextReader: View {
    private nonisolated static let maximumBytes = 256 * 1024
    private let name: String
    private let url: URL?
    @State private var contents: String?
    @State private var failure: String?

    init(name: String, text: String) {
        self.name = name
        url = nil
        _contents = State(initialValue: text)
    }

    init(url: URL) {
        name = url.lastPathComponent
        self.url = url
    }

    static func supports(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["md", "markdown", "mdown", "txt", "text", "log", "csv", "tsv", "json", "jsonl", "xml",
                "yaml", "yml", "toml", "ini", "conf", "rst"].contains(ext) ||
            UTType(filenameExtension: ext)?.conforms(to: .plainText) == true
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                Text(verbatim: name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let contents {
                    let markdown = ["md", "markdown", "mdown"].contains((name as NSString).pathExtension.lowercased())
                    if markdown, let rendered = try? AttributedString(markdown: contents,
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                        Text(rendered)
                    } else {
                        Text(verbatim: contents)
                            .font(.system(.caption, design: .monospaced))
                    }
                } else if let failure {
                    Text(failure).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .navigationTitle("阅读")
        .task(id: url) {
            guard let url else { return }
            do {
                let text = try await Task.detached(priority: .userInitiated) { try Self.read(url) }.value
                if !Task.isCancelled { contents = text }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private nonisolated static func read(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw ReaderError.tooLarge }
        let encoding: String.Encoding = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            ? .utf16 : .utf8
        guard let text = String(data: data, encoding: encoding), !text.contains("\0") else {
            throw ReaderError.encoding
        }
        return text
    }

    private enum ReaderError: LocalizedError {
        case tooLarge, encoding

        var errorDescription: String? {
            switch self {
            case .tooLarge: return "阅读器支持不超过 256 KiB 的文本。"
            case .encoding: return "无法读取此文本编码。请使用 UTF-8 或带 BOM 的 UTF-16。"
            }
        }
    }
}
