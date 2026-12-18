import Foundation

@MainActor func usageNoticeParity(_ app: AppModel) {
    let reset = 2_000_000_000.0
    func session() -> Session {
        Session(record: SessionRecord(id: UUID(), title: "Usage fixture", updated: Date(), messages: [],
                                      model: "grok-4.7", effort: "medium", folder: "/tmp", unread: false))
    }
    func gpt(_ percent: Double, _ at: Double) -> [EngineEvent] {
        CodexEngine.limitEvents(["rateLimits": [
            "primary": ["windowDurationMins": 300.0, "usedPercent": percent, "resetsAt": at],
            "secondary": ["windowDurationMins": 10080.0, "usedPercent": percent, "resetsAt": at]
        ]])
    }
    func warnings(_ events: [EngineEvent]) -> [EngineEvent] {
        events.filter { if case .usageNotice = $0 { return true }; return false }
    }
    let claude = ClaudeEngine.parse(["type": "rate_limit_event", "rate_limit_info": [
        "status": "allowed_warning", "unifiedWindows": [
            "five_hour": ["utilization": 0.76, "resetsAt": reset]
        ] as [String: Any]
    ] as [String: Any]])
    let notices = warnings(gpt(76, reset))
    check("Usage · threshold leaves account readings intact",
          warnings(gpt(74, reset)).isEmpty && gpt(74, reset).first?.isPlanReading == true &&
          notices.count == 2 && warnings(claude).count == 1, "")
    let s = session()
    let member = Member(model: "gpt-6.3-astra", effort: "medium", role: .reviewer)
    let parked = Ear()
    parked.model = member.model
    s.members = [member]
    s.engines[member.id] = parked
    app.hear(notices, from: parked, in: s)
    let side = SideRun(step: UUID(), member: UUID(), model: "sonnet")
    app.sideEvents(warnings(claude), run: side, in: s)
    guard s.messages.count == 3 else { return check("Usage · three separate notices", false, "\(s.messages.count)") }
    let first = s.messages[0], weekly = s.messages[1], other = s.messages[2]
    check("Usage · parked and side limits retain their origin",
          first.text.contains("ChatGPT") && weekly.text.contains("ChatGPT") && other.text.contains("Claude") &&
          first.usageNotice?.percent == 76 && first.usageNotice?.window == "5-hour" &&
          weekly.usageNotice?.window == "weekly" && other.usageNotice?.provider == .claude, "")
    s.messages.append(ChatMessage(author: .you, text: "Continue"))
    let ids = s.messages.map(\.id)
    s.chatState.anchor = first.id
    app.dismissUsageNotice(first, in: s)
    do {
        let loaded = Session(record: try JSONDecoder().decode(SessionRecord.self, from: JSONEncoder().encode(s.record)))
        app.handle(warnings(gpt(87, reset)), in: loaded)
        check("Usage · dismissal survives relaunch and preserves message indices",
              loaded.isDismissed(first) && !loaded.isDismissed(weekly) && !loaded.isDismissed(other) &&
              loaded.chatState.anchor == nil && loaded.messages.map(\.id) == ids &&
              loaded.visibleMessages.map(\.id) == Array(ids.dropFirst()) &&
              loaded.messages[1].usageNotice?.percent == 87, "")
        app.handle(warnings(gpt(80, reset + 3600)), in: loaded)
        let next = loaded.messages.suffix(2)
        check("Usage · next period shows again", loaded.messages.count == 6 &&
              next.allSatisfy { $0.isUsageNotice && !loaded.isDismissed($0) }, "")
    } catch { check("Usage · session record", false, error.localizedDescription) }
    let legacy = ChatMessage(author: .notice, text: "76% of your weekly limit used · resets 1:20 PM", warn: true)
    let hardLimit = ChatMessage(author: .claude, text: "", error: "Usage limit reached", limit: "weekly")
    let unrelated = ChatMessage(author: .notice, text: "Connection lost", warn: true)
    let second = session()
    second.messages = [legacy, hardLimit, unrelated]
    for message in second.messages { app.dismissUsageNotice(message, in: second) }
    app.handle(notices, in: second)
    check("Usage · only advisory notices dismiss, legacy provider stays unknown",
          legacy.usageNotice == nil && second.isDismissed(legacy) && !second.isDismissed(hardLimit) &&
          !second.isDismissed(unrelated) && second.messages.suffix(2).allSatisfy { !second.isDismissed($0) }, "")
    let trailing = session()
    trailing.messages = [hardLimit, legacy]
    trailing.chatState.bookmarks = [legacy.id]
    trailing.chatState.firstUnread = legacy.id
    app.dismissUsageNotice(legacy, in: trailing)
    check("Usage · trailing warnings preserve retry and navigation",
          trailing.lastNonAdvisory?.id == hardLimit.id && trailing.chatState.firstUnread == hardLimit.id &&
          trailing.bookmarks.isEmpty, "")

    let saved = app.sessions
    defer { app.sessions = saved }
    let empty = session(), partial = session(), old = session(), finished = session()
    let prompt = ChatMessage(author: .you, text: "Check the diff")
    app.sessions = [empty, partial, old, finished]
    for chat in app.sessions {
        chat.messages = [prompt]
        if chat === old || chat === finished { chat.messages.append(legacy) }
        if chat !== empty {
            var draft = ChatMessage(author: .claude, text: "Checking", error: Trouble.closedWords)
            draft.after = chat.messages.last?.id
            Store.shared.save(draft, to: app.draftFile(chat), backup: false)
        }
        if chat === finished { chat.messages.append(ChatMessage(author: .claude, text: "Done")) }
        app.handle(notices, in: chat)
    }
    Store.shared.flush()
    app.pickUpUnfinished()
    app.pickUpUnfinished()
    check("Usage · warnings preserve interrupted work and never resurrect a finished draft",
          empty.messages.last?.error == Trouble.closedWords &&
          [partial, old].allSatisfy { chat in
              chat.messages.last?.text == "Checking" && chat.messages.filter { $0.author == .claude }.count == 1
          } && finished.lastNonAdvisory?.text == "Done", "")
}
