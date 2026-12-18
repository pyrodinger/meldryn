import Foundation

extension Session {
    // PASS and empty failed attempts disappear from the conversation. Their cost remains.
    func retainUsage(_ reply: ChatMessage) {
        guard reply.inherited != true, reply.receipt != nil || reply.tokens != nil else { return }
        var row = ChatMessage(author: .claude, text: "", modelName: reply.modelName, stopped: reply.stopped,
                              speaker: reply.speaker, role: reply.role)
        row.id = reply.id
        row.step = reply.step
        row.date = reply.date
        row.tokens = reply.tokens
        row.receipt = reply.receipt
        row.receipt?.tools = reply.steps?.count
        row.receipt?.handoffEstimate = reply.handoff?.tokens
        hiddenUsage.append(row)
    }

    var countedReplies: [ChatMessage] {
        messages.filter { $0.inherited != true && $0.author == .claude && ($0.part != true || $0.tokens != nil) } + hiddenUsage
    }

    func beginMeter(_ meter: Meter, handoff: Bool = false) {
        meter.receipt.provider = provider.rawValue
        meter.receipt.retry = retrying
        retrying = false
        if handoff, let end = lastProviderEnd {
            meter.resumeGap = max(0, meter.start.timeIntervalSince(end))
        }
        lastProviderEnd = nil
        self.meter = meter
        pendingMark = nil
        turnTokens = nil
    }
}

extension AppModel {
    /// A turn can end with no reply open to carry its use: a compaction, background work with
    /// nothing to say, a helper cut off at exit. An identity without a count stays unknown.
    func retainQuietUsage(_ events: [EngineEvent], model: String, in s: Session) {
        var row = ChatMessage(author: .claude, text: "", speaker: model)
        var receipt = TurnReceipt(provider: Provider.of(model).rawValue)
        for event in events {
            switch event {
            case let .usageIdentity(thread, turn): receipt.thread = thread; receipt.turn = turn
            case let .turnTokens(t): row.tokens = row.tokens.map { $0 + t } ?? t
            default: break
            }
        }
        guard !s.deleted, receipt.turn != nil || (row.tokens?.total ?? 0) > 0 else { return }
        row.receipt = receipt
        s.retainUsage(row)
        save(s)
    }

    /// A completed reply can belong to an engine parked behind another speaker.
    /// Never attach a correction to the active speaker or to the last row by position.
    func correctedUsage(_ event: EngineEvent, in s: Session) -> Bool {
        guard case let .lateUsage(thread, turn, use) = event else { return false }
        guard !s.deleted, !thread.isEmpty, !turn.isEmpty else { return true }
        func matches(_ m: ChatMessage) -> Bool {
            m.receipt?.thread == thread && m.receipt?.turn == turn
        }
        let reply: ChatMessage
        if let i = s.messages.lastIndex(where: matches) {
            guard s.messages[i].tokens != use else { return true }
            s.messages[i].tokens = use
            reply = s.messages[i]
        } else if let i = s.hiddenUsage.lastIndex(where: matches) {
            guard s.hiddenUsage[i].tokens != use else { return true }
            s.hiddenUsage[i].tokens = use
            reply = s.hiddenUsage[i]
        } else { return true }
        if let id = reply.receipt?.id { Readings.correct(id, use: use) }
        save(s)
        return true
    }
}

extension ChatMessage {
    /// Retain history and rewind marks in a fork without charging its original turns twice.
    var inheritedCopy: Self {
        var copy = self
        if author == .claude {
            copy.inherited = true
            copy.receipt = nil
            copy.tokens = nil
            copy.handoff = nil
        }
        return copy
    }
}
