import Foundation

enum LocalHistory {
    private static let maximumMessages = 40
    private static let maximumConversations = 50

    static func load(agent: Bool = false) -> ConversationArchive {
        let archiveFileURL = archiveURL(agent: agent)
        if let data = try? Data(contentsOf: archiveFileURL),
           let archive = try? JSONDecoder().decode(ConversationArchive.self, from: data) {
            return normalized(archive)
        }

        guard !agent, let legacyData = try? Data(contentsOf: legacyFileURL),
              let legacyMessages = try? JSONDecoder().decode([Message].self, from: legacyData),
              !legacyMessages.isEmpty else {
            return ConversationArchive(activeConversationID: nil, conversations: [])
        }

        let recent = Array(legacyMessages.suffix(maximumMessages))
        var conversation = Conversation(createdAt: recent.first?.createdAt ?? Date())
        recent.forEach { conversation.append($0) }
        return ConversationArchive(
            activeConversationID: conversation.id,
            conversations: [conversation],
            pendingRequest: nil
        )
    }

    static func save(_ archive: ConversationArchive, agent: Bool = false) {
        let archiveFileURL = archiveURL(agent: agent)
        let archive = normalized(archive)
        guard let data = try? JSONEncoder().encode(archive) else { return }
        do {
            try FileManager.default.createDirectory(
                at: archiveFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: archiveFileURL, options: .atomic)
        } catch {
            // Chat remains usable if local persistence is temporarily unavailable.
        }
    }

    private static func normalized(_ archive: ConversationArchive) -> ConversationArchive {
        let conversations = archive.conversations
            .map { conversation -> Conversation in
                var conversation = conversation
                conversation.messages = Array(conversation.messages.suffix(maximumMessages))
                return conversation
            }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(maximumConversations)

        let retained = Array(conversations)
        let activeID = archive.activeConversationID.flatMap { requestedID in
            retained.contains(where: { $0.id == requestedID }) ? requestedID : nil
        } ?? retained.first?.id
        let pendingRequest: PendingRequest? = archive.pendingRequest.flatMap { request in
            guard retained.contains(where: { conversation in
                conversation.id == request.conversationID &&
                conversation.messages.contains(where: { $0.id == request.messageID })
            }) else {
                return nil
            }
            return request
        }
        return ConversationArchive(
            activeConversationID: activeID,
            conversations: retained,
            pendingRequest: pendingRequest
        )
    }

    private static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("RyougiWatch", isDirectory: true)
    }

    private static func archiveURL(agent: Bool) -> URL {
        applicationSupportDirectory.appendingPathComponent(agent ? "agent-conversations.json" : "conversations.json")
    }

    private static var legacyFileURL: URL {
        applicationSupportDirectory.appendingPathComponent("recent-messages.json")
    }
}

enum ErrorHistory {
    private static let maximumEntries = 20

    static func load(agent: Bool = false) -> [ErrorHistoryEntry] {
        let historyFileURL = historyURL(agent: agent)
        guard let data = try? Data(contentsOf: historyFileURL),
              let entries = try? JSONDecoder().decode([ErrorHistoryEntry].self, from: data) else {
            return []
        }
        return Array(entries.sorted { $0.timestamp > $1.timestamp }.prefix(maximumEntries))
    }

    static func save(_ entries: [ErrorHistoryEntry], agent: Bool = false) {
        let historyFileURL = historyURL(agent: agent)
        let retained = Array(entries.sorted { $0.timestamp > $1.timestamp }.prefix(maximumEntries))
        guard let data = try? JSONEncoder().encode(retained) else { return }
        do {
            try FileManager.default.createDirectory(
                at: historyFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: historyFileURL, options: .atomic)
        } catch {
            // Diagnostics must never prevent chat or retry from working.
        }
    }

    private static func historyURL(agent: Bool) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("RyougiWatch", isDirectory: true)
            .appendingPathComponent(agent ? "agent-errors.json" : "recent-errors.json")
    }
}
