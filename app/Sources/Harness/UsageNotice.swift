import Foundation

/// A plan window belongs to the reporting provider, even after the chat changes speakers.
struct UsageNotice: Codable, Equatable {
    let provider: Provider
    let window: String
    let percent: Int
    let resetsAt: Date

    init?(_ provider: Provider, window: String, used: Double?, resetsAt: Date?) {
        guard let used, used.isFinite, used >= 0.75,
              let resetsAt, resetsAt.timeIntervalSince1970.isFinite else { return nil }
        self.provider = provider
        self.window = window
        self.percent = Int(min(used, 1) * 100)
        self.resetsAt = resetsAt
    }

    var reset: String {
        resetsAt.formatted(date: window == "weekly" ? .abbreviated : .omitted, time: .shortened)
    }
    var text: String { "\(provider.name) · \(percent)% of \(window) limit used · resets \(reset)" }

    func sameWindow(as other: UsageNotice) -> Bool {
        provider == other.provider && window == other.window && resetsAt == other.resetsAt
    }
}

extension EngineEvent {
    var isPlanReading: Bool {
        switch self { case .usage, .usageNotice: true; default: false }
    }
}

extension ChatMessage {
    var isUsageNotice: Bool {
        guard author == .notice, warn == true else { return false }
        // Old records saved only the sentence. Allow dismissal without inventing a provider.
        return usageNotice != nil || text.firstMatch(of: #/^\d+% of your (?:5-hour|weekly) limit used · resets /#) != nil
    }
}

extension Session {
    // A late plan reading must not displace a reply's retry or recovery actions.
    var lastNonAdvisory: ChatMessage? { messages.last { !$0.isUsageNotice } }

    var visibleMessages: [ChatMessage] {
        guard let hidden = chatState.dismissedUsageNotices, !hidden.isEmpty else { return messages }
        return messages.filter { !hidden.contains($0.id) }
    }

    func isDismissed(_ message: ChatMessage) -> Bool {
        chatState.dismissedUsageNotices?.contains(message.id) == true
    }
}

extension AppModel {
    func dismissUsageNotice(_ message: ChatMessage, in s: Session) {
        guard !s.deleted, !s.isDismissed(message),
              s.messages.contains(where: { $0.id == message.id && $0.isUsageNotice }) else { return }
        s.chatState.dismissedUsageNotices = (s.chatState.dismissedUsageNotices ?? []).union([message.id])
        s.chatState.bookmarks?.remove(message.id)
        if s.chatState.anchor == message.id { s.chatState.anchor = nil }
        if s.chatState.firstUnread == message.id { s.chatState.firstUnread = s.lastNonAdvisory?.id }
        save(s)
    }

    func showUsageNotice(_ notice: UsageNotice, in s: Session) {
        guard !s.deleted else { return }
        // Keep a single stable row per window across reloads. Removing messages
        // would shift the delivery and recovery cursors for other team members.
        if let i = s.messages.lastIndex(where: { $0.usageNotice?.sameWindow(as: notice) == true }) {
            guard !s.isDismissed(s.messages[i]), s.messages[i].usageNotice != notice else { return }
            s.messages[i].usageNotice = notice
            s.messages[i].text = notice.text
        } else {
            s.messages.append(ChatMessage(author: .notice, text: notice.text, warn: true, usageNotice: notice))
        }
        save(s)
    }
}
