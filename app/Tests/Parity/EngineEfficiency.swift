import Foundation

@MainActor func engineEfficiencyParity() {
    let tools = Browser.tools + Terminals.tools + SessionTools.tools
    let names = Set(tools.compactMap { $0["name"] as? String })
    let expected: Set<String> = ["navigate", "read_page", "find", "click", "type", "press_key", "scroll", "screenshot",
                                 "run_in_terminal", "read_terminal", "list_terminal_tabs", "send_keys",
                                 "list_sessions", "read_session", "ask_session", "check_reply"]
    let send = tools.first { $0["name"] as? String == "ask_session" }
    let schema = send?["inputSchema"] as? [String: Any]
    check("Engine tools · all tools available and sending still requires explicit inputs", names == expected &&
          (send?["annotations"] as? [String: Bool])?["readOnlyHint"] == false &&
          schema?["required"] as? [String] == ["app", "id", "message"], "")
    let shortened = ClaudeEngine.reminder(for: "Graph and screenshot tomorrow", includeChart: false) ?? ""
    check("Grok · time and picture reminders share one block", shortened.contains("User time") &&
          shortened.contains("defaultScale 2") && !shortened.contains("```chart") &&
          shortened.components(separatedBy: "<system-reminder>").count == 2, "")
    let charts = Markdown.parse(ClaudeEngine.displayNote).compactMap { block -> ChartSpec? in
        if case .chart(let chart) = block { return chart }
        return nil
    }
    let tasks = Markdown.parse(ClaudeEngine.scheduleNote).compactMap { block -> ScheduleSpec? in
        if case .schedule(let task) = block { return task }
        return nil
    }
    check("Engine notes · inline examples render", charts.count == 1 && charts.first?.series.first?.values.count == charts.first?.x.count &&
          tasks.count == 2 && tasks[0].prompt == nil && !tasks[0].here && tasks[1].here && tasks[1].prompt != nil && tasks[1].repeats == .every15,
          "Keep a readable chart, reminder and repeating check-in")
    check("Engine notes · chart reminders", ["Graph this", "two graphs", "a bar chart", "plot sales"].allSatisfy(ClaudeEngine.wantsChart) &&
          !ClaudeEngine.wantsChart("Edit the paragraph about typography"), "Ordinary prose does not ask for a chart")

    let engine = CodexEngine(sessionId: "chat", model: "gpt", effort: "high", folder: URL(fileURLWithPath: "/tmp")) { _ in }
    let note = engine.briefing.launchNote()
    let examples = Markdown.parse(CodexEngine.desktopNote)
    check("Codex · session safety rules fit the deferred tool description",
          SessionTools.instructions.utf8.count <= 240 && SessionTools.instructions.contains("never reroute"), "")
    check("Codex · compact chart and schedule examples render",
          examples.contains { if case .chart = $0 { true } else { false } } &&
          examples.contains { if case .schedule = $0 { true } else { false } }, "")
    check("Codex · fewer standing bytes, same personal context", note.utf8.count < ClaudeEngine.systemNote.utf8.count &&
          note.hasSuffix(SharedMemory.shared.note) && (UserProfile.instructions().isEmpty || note.contains(UserProfile.instructions())), "")
    check("Codex · ordered calls preserve verification and approval boundaries",
          note.contains("one exec") && note.contains("only on success") && note.contains("approval") &&
          note.contains("read-only") && note.contains("no tools"), "")
    let id = UUID().uuidString
    defer { Told.store(id, nil) }
    let grok = GrokEngine(sessionId: id, model: "grok-4.7", effort: "high", folder: URL(fileURLWithPath: "/tmp")) { _ in }
    let rules = grok.briefing.launchNote()
    check("Grok · compact native rules preserve user context, safeguards and rendering",
          rules.utf8.count < ClaudeEngine.systemNote.utf8.count && rules.hasSuffix(SharedMemory.shared.note) &&
          rules.contains("no tools") && rules.contains("approvals") && !rules.contains("apply_patch") &&
          rules.contains(Told.formats) && (UserProfile.instructions().isEmpty || rules.contains(UserProfile.instructions())), "")
    Told.store(id, Told.now())
    let migration = grok.briefing.news(for: id)
    grok.briefing.confirm()
    check("Grok · old sessions receive only changed rules once", migration?.contains(GrokEngine.desktopNote) == true &&
          migration?.contains(SharedMemory.howTo) == false && grok.briefing.news(for: id) == nil, "")
    Told.store(id, Told.now())
    let upgrade = engine.briefing.news(for: id)
    check("Codex · existing chats get only the changed guidance once", upgrade?.contains("one exec") == true &&
          upgrade?.contains(SharedMemory.howTo) == false && engine.briefing.news(for: id) == nil, "")
    let past = "<conversation_so_far>Show me a screenshot tomorrow</conversation_so_far>\nExplain this code."
    check("Codex · previous turns don't trigger reminders", CodexEngine.reminders(past).isEmpty &&
          CodexEngine.reminders("Show me a screenshot tomorrow").count == 2, "")
    func start(_ id: String) {
        _ = engine.notification("turn/started", ["turn": ["id": id]])
    }
    func report(_ total: Int, _ turn: String, thread: String = "chat") {
        let last = ["inputTokens": 110, "cachedInputTokens": 90, "outputTokens": 10, "reasoningOutputTokens": 4, "totalTokens": 120]
        _ = engine.notification("thread/tokenUsage/updated", [
            "threadId": thread, "turnId": turn, "tokenUsage": ["last": last, "total": ["totalTokens": total]]
        ])
    }
    func finish(_ id: String) -> TokenUse? {
        for event in engine.notification("turn/completed", ["turn": ["id": id]]) {
            if case .turnTokens(let usage) = event { return usage }
        }
        return nil
    }
    start("a")
    report(120, "a")
    report(120, "a")
    report(240, "a")
    report(120, "a")
    check("Codex · replayed usage", finish("a") == TokenUse(read: 220, cached: 180, written: 20, thought: 8),
          "Two real calls with the same size and two repeated notifications")
    report(240, "a")
    start("b")
    report(120, "a")
    report(480, "b", thread: "another")
    report(360, "b")
    check("Codex · usage belongs to the active turn", finish("b") == TokenUse(read: 110, cached: 90, written: 10, thought: 4),
          "Late reports and other threads do not count toward the current reply")

    @discardableResult
    func event(_ id: String, _ usage: [String: Any], _ identity: String? = nil) -> [EngineEvent] {
        var params: [String: Any] = ["threadId": "chat", "turnId": id, "tokenUsage": usage]
        params["usageId"] = identity
        return engine.notification("thread/tokenUsage/updated", params)
    }
    func late(_ events: [EngineEvent], _ id: String) -> TokenUse? {
        for case let .lateUsage(thread, turn, use) in events where thread == "chat" && turn == id { return use }
        return nil
    }
    func counts(_ n: Int) -> [String: Int] {
        ["inputTokens": n - 3, "outputTokens": 3, "cachedInputTokens": 5,
         "reasoningOutputTokens": 1, "cacheWriteInputTokens": 2, "totalTokens": n]
    }

    event("early", ["last": counts(16051), "total": counts(16411)])
    start("early")
    let first = finish("early")
    start("normal")
    event("normal", ["last": counts(17286), "total": counts(33697)])
    let second = finish("normal")
    start("late")
    let unknown = finish("late")
    start("following")
    let delayed: [String: Any] = ["last": counts(17652), "total": counts(51349)]
    let third = late(event("late", delayed), "late")
    let replay = event("late", delayed)
    let stale = engine.notification("turn/completed", ["threadId": "chat", "turn": ["id": "late"]])
    check("Codex · usage before start, in turn and after completion",
          unknown == nil && [first, second, third].compactMap { $0?.total }.reduce(0, +) == 50989 &&
          third?.made == 2 && replay.isEmpty && stale.isEmpty && finish("following") == nil,
          "Synthetic ordering with audit totals. The next reply must not inherit any of them.")

    start("delta")
    let snapshot = ["inputTokens": 51346 + 80, "cachedInputTokens": 10, "outputTokens": 10,
                    "cacheWriteInputTokens": 3, "reasoningOutputTokens": 5, "totalTokens": 51436]
    event("delta", ["total": snapshot])
    event("delta", ["total": snapshot])
    check("Codex · cumulative snapshots count only the new consumption",
          finish("delta") == TokenUse(read: 80, cached: 5, written: 7, made: 1, thought: 4), "")
    start("calls")
    for id in ["one", "two", "one"] { event("calls", ["last": counts(51)], id) }
    check("Codex · identified increments of equal size both count, a replay does not", finish("calls")?.total == 102, "")

    start("zero")
    event("zero", ["last": ["inputTokens": 0, "cachedInputTokens": 0, "outputTokens": 0]])
    check("Codex · explicit zero differs from missing usage", finish("zero")?.total == 0, "")
    start("cancelled")
    event("cancelled", ["last": counts(41)], "model-call")
    let stopped = engine.notification("turn/completed", ["threadId": "chat", "turn": ["id": "cancelled", "status": "interrupted"]])
    let corrected = late(event("cancelled", ["last": counts(15)], "final"), "cancelled")
    check("Codex · cancelled turn accepts a late increment",
          stopped.contains { if case let .turnTokens(t) = $0 { return t.total == 41 }; return false } &&
          corrected?.total == 56 && corrected?.partial == true, "")
    start("counter-replay")
    event("counter-replay", ["total": snapshot])
    check("Codex · stale cumulative usage is not a measured zero", finish("counter-replay") == nil, "")

    let result = CodexSessions.execution(Data("""
    {"type":"thread.started","thread_id":"11111111-1111-1111-1111-111111111111"}
    {"type":"turn.started"}
    {"type":"item.completed","item":{"type":"agent_message","text":"Answer"}}
    {"type":"turn.completed","usage":{"input_tokens":16048,"cached_input_tokens":1024,"output_tokens":3}}
    {"type":"turn.completed","usage":{"input_tokens":16048,"cached_input_tokens":1024,"output_tokens":3}}
    """.utf8))
    check("Codex · read-only exec reviewer captures one final usage",
          result.thread == "11111111-1111-1111-1111-111111111111" &&
          result.use == TokenUse(read: 16048, cached: 1024, written: 3), "")

    let previous = TokenUse(read: 16048, cached: 1024, written: 3, made: 0, thought: 1)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    let counter = #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":16048,"cached_input_tokens":1024,"cache_write_input_tokens":0,"output_tokens":3,"reasoning_output_tokens":1}}}}"#
    let bytes = counter + "\n" + String(repeating: "x", count: 65530) + "\n" +
        #"{"type":"event_msg","payload":{"type":"token_count","info":null}}"#
    try? Data(bytes.utf8).write(to: file)
    let baseline = CodexUsage.baseline(file)
    let total = previous + previous
    check("Codex · restored read-only usage subtracts the exact native thread baseline",
          baseline == previous &&
          CodexUsage.execUse(total, resuming: "a", returned: "a", baseline: baseline) == previous &&
          CodexUsage.execUse(total, resuming: "a", returned: "other", baseline: baseline) == nil &&
          CodexUsage.execUse(total, resuming: "a", returned: "a", baseline: nil) == nil,
          "A 32,102-token lifetime snapshot represents a 16,051-token second turn")
}
