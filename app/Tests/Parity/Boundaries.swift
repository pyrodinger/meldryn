import Foundation

@MainActor func boundaries(_ app: AppModel, work: URL) {
    func chat(_ access: Access) -> (Session, Ear) {
        let s = app.newSession(), e = Ear()
        s.titled = true
        s.messages = [ChatMessage(author: .you, text: "Earlier")]
        s.folder = work
        s.gitRoot = ""
        s.engine = e
        e.chatId = s.id
        app.setAccess(s, access)
        return (s, e)
    }
    func wait(_ until: () -> Bool) {
        let end = Date().addingTimeInterval(3)
        while !until(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    let (source, caller) = chat(.plan), (target, listener) = chat(.full)
    defer { app.delete(source) }
    var reply: ToolResult?
    func ask() {
        reply = nil
        let before = listener.got.count
        ToolServer.handle(["id": 1, "method": "tools/call", "params": ["name": "ask_session", "arguments": [
            "app": "meldryn", "id": target.id.uuidString, "message": "What did you find?"
        ]]], session: caller.chatId, kind: "sessions") { r in
            let d = r["result"] as? [String: Any]
            reply = ToolResult(text: (d?["content"] as? [[String: Any]])?.first?["text"] as? String ?? "", failed: d?["isError"] as? Bool ?? true)
        }
        wait { listener.got.count > before || reply != nil }
    }
    let memory = SharedMemory.shared
    let marker = UUID().uuidString
    memory.add("keep " + marker, by: "Test")
    defer { memory.remove(text: "keep " + marker); memory.remove(text: marker) }
    ask()
    let a = Approval(id: "1", tool: "Bash", summary: "test", input: Data())
    target.allowedThisSession.insert(target.allowKey(a.tool))
    app.handle([.approval(a)], in: target)
    app.send("Private follow-up", in: target)
    app.handle([.text("Linked answer\n<memory>\(marker)</memory>\n<forget>keep \(marker)</forget>"), .turnDone(error: nil)], in: target)
    wait { listener.got.count == 2 }
    app.handle([.text("Private answer"), .turnDone(error: nil)], in: target)
    wait { reply != nil }
    check("links: only the requested turn goes back", reply?.text.contains("Linked answer") == true && reply?.text.contains("Private") == false, reply?.text ?? "missing")
    check("links: next prompt has its own access", listener.accesses == [.plan, .full], "\(listener.accesses)")
    check("links: read only ignores cached grants", listener.answers == [false], "\(listener.answers)")
    check("links: read only keeps memory intact", memory.facts.contains { $0.text == "keep " + marker } && !memory.facts.contains { $0.text == marker }, "")
    let id = app.invite("gpt-6.2-sol", to: source, once: false).id
    source.engines[id] = caller
    caller.chatId = UUID()
    source.engine = Ear()
    app.setAccess(source, .full)
    ask()
    check("links: parked reviewer keeps its own permissions", target.isWorking && listener.access == .plan, reply?.text ?? listener.access.name)
    if target.isWorking { app.finish(target, error: nil, stopped: true); wait { reply != nil } }
    source.engines[id] = nil
    ask()
    check("links: a retired engine cannot call tools", reply?.failed == true && !target.isWorking, "")
    if target.isWorking { app.finish(target, error: nil, stopped: true); wait { reply != nil } }
    source.engine = caller
    caller.chatId = source.id
    app.setAccess(source, .plan)
    ask()
    app.finish(target, error: "offline")
    let attempts = listener.got.count
    app.retry(target)
    check("links: only the source can resend a linked question", !target.isWorking && attempts == listener.got.count, "")
    if target.isWorking { app.finish(target, error: nil, stopped: true) }
    ask()
    app.delete(target)
    wait { reply != nil }
    Store.shared.flush()
    let file = app.scratch.deletingLastPathComponent().appendingPathComponent("Sessions/\(target.id).json")
    check("links: deleting an answering chat sticks", reply?.failed == true && !FileManager.default.fileExists(atPath: file.path), "")
}
