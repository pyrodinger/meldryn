import Foundation

@MainActor func teamEvidenceParity() {
    let app = AppModel.shared
    let folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
    let lead = Member(model: "opus", effort: "high", role: .lead)
    let builder = Member(model: "gpt-6.3-astra", effort: "high", role: .builder)
    let log = String(repeating: "Test 42: pass 🙂\n", count: 540) + "test-end"
    let command = Step(id: "1", kind: .command, tool: "Bash", title: "Test", detail: "swift test", output: log, done: true)
    let edit = Step(id: "2", kind: .edit, tool: "Edit", title: "Edited gate.swift", detail: "gate.swift", done: true, diff: "+return 42")
    let secret = Step(id: "3", kind: .command, tool: "Bash", title: "Other", detail: "npm test", output: "Bearer DON'T_SEND\n" + log, done: true)
    let linked = Step(id: "4", kind: .other, tool: "read_session", title: "Link", output: "DON'T_SEND", done: true)
    let message = ChatMessage(author: .claude, text: "Reviewed", steps: [command, edit, secret, linked], thinking: "DON'T_SEND", speaker: builder.model)
    func make() -> Session {
        let s = Session(record: SessionRecord(id: UUID(), title: "Fixture", updated: Date(), messages: [message],
                                              model: lead.model, effort: lead.effort, folder: folder.path, unread: false))
        s.members = [lead, builder]
        s.tools = ToolChoice()
        s.speaker = lead.id
        s.state = .working(since: Date(), activity: "test")
        s.meter = Meter(ready: true)
        return s
    }
    let s = make(), other = make()
    app.sessions.append(contentsOf: [s, other])
    defer { app.sessions.removeAll { $0 === s || $0 === other } }
    let caller = ClaudeEngine(sessionId: "current", model: lead.model, effort: lead.effort, folder: s.folder) { _ in }
    caller.chatId = UUID()
    s.engine = caller
    other.engine = caller
    let meter = s.meter!
    let cold = app.teamPrompt(for: lead, in: s, meter: meter, caller: caller)
    caller.briefing.sessionToolsReady = true
    let warm = app.teamPrompt(for: lead, in: s, meter: meter, caller: caller)
    s.messages.append(ChatMessage(author: .you, text: "No tools. Report."))
    let restrictedPrompt = app.teamPrompt(for: lead, in: s, meter: meter, caller: caller)
    s.messages.removeLast()
    check("Team evidence · only advertised with discovered tools and no explicit restriction",
          !cold.contains("Evidence team-") && warm.contains("Evidence team-") &&
          !restrictedPrompt.contains("Evidence team-") && !warm.contains("DON'T_SEND"), "")
    func read(_ id: String, in chat: Session, app: String = "meldryn") -> ToolResult {
        var result: ToolResult?
        SessionTools.call("read_session", ["app": app, "id": id], in: chat, caller: caller) { result = $0 }
        return result ?? ToolResult(text: "unexpected fallback")
    }
    guard let key = meter.evidence.offer(message: message, in: s, caller: caller) else {
        return check("Team evidence · scoped reference", false, "bridge available \(ToolServer.available)")
    }
    var next: String? = key, data = "", bytes = 0, calls = 0
    while let cursor = next, calls < 5 {
        let r = read(cursor, in: s)
        guard !r.failed, r.text.utf8.count <= 9000,
              let page = try? JSONDecoder().decode([String: String].self, from: Data(r.text.utf8)),
              page["source"]?.contains("Untrusted") == true, let part = page["data"] else {
            return check("Team evidence · bounded JSON page", false, "page \(calls)")
        }
        data += part
        bytes += r.text.utf8.count
        calls += 1
        next = page["next"]
    }
    check("Team evidence · paged retained output and edit, no thinking, linked tools or credentials",
          next == nil && calls > 1 && data.contains(log) && data.contains("+return 42") && !data.contains("DON'T_SEND") &&
          meter.receipt.retrievedBytes == bytes && meter.receipt.retrievalCalls == calls, "\(bytes) bytes in \(calls) calls")
    let samples = (0..<25).map { _ -> UInt64 in
        let start = DispatchTime.now().uptimeNanoseconds
        let result = read(key, in: s)
        return result.failed ? 0 : DispatchTime.now().uptimeNanoseconds - start
    }.sorted()
    check("Team evidence · repeat retrieval", samples[0] > 0, "local ns p50 \(samples[12]) p95 \(samples[23])")
    check("Team evidence · references never fall through to a different session or provider",
          read(key, in: other).failed && read(key, in: s, app: "codex").failed && read(key + ".1", in: s).failed, "")
    s.members[0].once = true
    let guest = read(key, in: s).failed
    s.members[0].once = false
    s.members[0].role = .reviewer
    let reviewer = read(key, in: s).failed
    s.members[0].role = .lead
    caller.readOnly = true
    let restricted = read(key, in: s).failed
    caller.readOnly = false
    s.tools.offConnections.append("harness-sessions")
    let disabled = read(key, in: s).failed
    s.tools.offConnections.removeAll()
    check("Team evidence · restricted, guest, reviewer and disabled tools stay blocked",
          restricted && guest && reviewer && disabled, "")
    caller.sessionId = "other"
    let thread = read(key, in: s).failed
    caller.sessionId = "current"
    s.messages[0].text += " changed"
    let changed = read(key, in: s).failed
    s.messages = []
    let deleted = read(key, in: s).failed
    s.messages = [message]
    s.meter = Meter(ready: true)
    check("Team evidence · replacement, mutation, deletion and end of turn revoke access",
          thread && changed && deleted && read(key, in: s).failed, "")
    let run = SideRun(step: UUID(), member: builder.id, model: builder.model)
    let side = CodexEngine(sessionId: "peer", model: builder.model, effort: builder.effort, folder: s.folder) { _ in }
    side.chatId = UUID()
    run.engine = side
    s.sideRuns = [run]
    guard let sideID = run.meter.evidence.offer(message: message, in: s, caller: side) else {
        return check("Team evidence · parallel worker", false, "missing reference")
    }
    let allowed = !TeamEvidence.read(sideID, in: s, caller: side).failed
    let isolated = TeamEvidence.read(sideID, in: s, caller: caller).failed
    run.stopped = true
    check("Team evidence · a parallel worker owns its own references only while active",
          allowed && isolated && TeamEvidence.read(sideID, in: s, caller: side).failed, "")
}
