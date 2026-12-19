import Foundation

enum OrcaActivity: Equatable {
    case needsInput, finished

    var symbol: String {
        switch self {
        case .needsInput: return "questionmark.bubble.fill"
        case .finished: return "checkmark.circle.fill"
        }
    }

    var label: String {
        switch self {
        case .needsInput: return "Need input"
        case .finished: return "Done"
        }
    }
}

/// The first list establishes a baseline. An unanswered request stays one
/// request if Orca switches its state between waiting and blocked.
struct OrcaActivityMonitor {
    private var previous: [String: OrcaChat]?

    mutating func update(_ list: OrcaList) -> [(OrcaChat, OrcaActivity)] {
        let current = Dictionary(uniqueKeysWithValues: list.chats.map { ($0.id, $0) })
        defer {
            if list.truncated, let previous {
                self.previous = previous.merging(current) { _, latest in latest }
            } else {
                previous = current
            }
        }
        guard let previous else { return [] }
        return list.chats.compactMap { chat in
            let before = previous[chat.id]
            if chat.status.needsInput {
                return before?.status.needsInput == true ? nil : (chat, .needsInput)
            }
            guard chat.status == .done, let before else { return nil }
            if before.status == .working || before.status.needsInput {
                return (chat, .finished)
            }
            // A short turn can start and finish between snapshots. A title
            // edit alone is not evidence of a reply.
            if before.status == .done, chat.updatedAt != before.updatedAt,
               let reply = chat.lastAssistantMessage, !reply.isEmpty,
               reply != before.lastAssistantMessage {
                return (chat, .finished)
            }
            return nil
        }
    }
}
