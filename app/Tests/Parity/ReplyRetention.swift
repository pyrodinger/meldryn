import Foundation

/// Drive Codex notifications through the normal transcript without opening a process.
@MainActor func replyRetentionParity(_ app: AppModel, work: URL) {
    let model = "gpt-6.3-astra"
    let engine = CodexEngine(sessionId: "fixture", model: model, effort: "medium", folder: work) { _ in }
    let s = Session(record: SessionRecord(id: UUID(), title: "Reply fixture", updated: Date(),
                                          messages: [], model: model, effort: "medium", folder: work.path, unread: false))
    s.engine = engine
    defer { engine.shutdown() }
    var turn = ""
    func feed(_ method: String, _ fields: [String: Any]) {
        let events = engine.notification(method, fields.merging(["threadId": "fixture", "turnId": turn]) { old, _ in old })
        if !events.isEmpty { app.handle(events, in: s) }
    }
    func start(_ id: String) {
        turn = id
        s.state = .working(since: Date(), activity: "Writing")
        feed("turn/started", ["turn": ["id": id]])
    }
    func item(_ id: String, final: String? = nil) {
        var message = ["id": id, "type": "agentMessage"]
        message["text"] = final
        feed(final == nil ? "item/started" : "item/completed", ["item": message])
    }
    func words(_ id: String, _ text: String) {
        feed("item/agentMessage/delta", ["itemId": id, "delta": text])
    }
    func finish(_ status: String = "completed") {
        feed("turn/completed", ["turn": ["id": turn, "status": status]])
    }

    start("typing")
    item("progress")
    words("progress", "Read both")
    item("progress")
    words("progress", " files.")
    app.flushLive(s)
    s.draftText = "Please check the tests"
    item("answer")
    check("Replies · an overlapping start keeps the progress text", s.live == "Read both files.", s.live)
    item("progress", final: "Read both files.")
    item("answer", final: "Found a bug.")
    item("answer", final: "Found a bug.")
    finish()
    check("Replies · progress and a snapshot-only answer survive typing",
          s.messages.last?.text == "Read both files.\n\nFound a bug." && s.draftText == "Please check the tests",
          s.messages.last?.text ?? "")

    start("retry")
    item("a")
    words("a", "Checked the file")
    feed("error", ["willRetry": true])
    item("b")
    words("b", "Checked")
    app.flushLive(s)
    check("Replies · a replay never blanks or shortens the visible prefix", s.live == "Checked the file", s.live)
    words("b", " the file again")
    item("b", final: "Checked the file again.")
    finish()
    check("Replies · replay and missing final delta appear once", s.messages.last?.text == "Checked the file again.", "")

    start("interrupt")
    item("partial")
    words("partial", "Only one test passed.")
    feed("error", ["willRetry": true])
    item("replacement")
    s.stopping = true
    finish("interrupted")
    check("Replies · an interrupted restart retains partial output",
          s.messages.last?.text == "Only one test passed." && s.messages.last?.stopped == true, "")

    start("steer")
    item("same")
    words("same", "Already checked.")
    let sent = app.steer("Check the other one too", [], in: s)
    words("same", " All")
    item("same", final: "Already checked. All clear.")
    finish()
    check("Replies · steering keeps buffered text on the correct side of the user message",
          sent && s.messages.suffix(3).map(\.text) == ["Already checked.", "Check the other one too", "All clear."], "")

    let count = s.messages.count
    words("same", "Late text")
    item("same", final: "Already checked. All clear.")
    check("Replies · a delayed completion cannot start a second reply", !s.isWorking && s.messages.count == count && s.live.isEmpty, "")
}
