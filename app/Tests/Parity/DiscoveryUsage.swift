import Foundation

/// Counting guards for turns where tool discovery adds model calls. No tool is started.
/// `discoveryUsageParity` holds on the 0.3.3 baseline. `discoveryUsageGapParity` needs the accounting fix.
private let newest = "gpt-6.3-astra"

private func claudeRow(_ id: String, plain: Int, read: Int, made: Int, output: Int = 1, parent: String? = nil,
                       snapshot: Bool = false) -> [String: Any] {
    // The nested breakdowns repeat the flat counters. Only the flat ones may count.
    let usage: [String: Any] = ["input_tokens": plain, "cache_read_input_tokens": read,
                                "cache_creation_input_tokens": made, "output_tokens": output,
                                "cache_creation": ["ephemeral_5m_input_tokens": made, "ephemeral_1h_input_tokens": 0],
                                "server_tool_use": ["web_search_requests": 0]]
    let message: [String: Any] = ["id": id, "model": "claude-sonnet", "usage": usage, "content": [[String: Any]]()]
    var row: [String: Any] = snapshot ? ["type": "assistant", "message": message]
        : ["type": "stream_event", "event": ["type": "message_start", "message": message]]
    if let parent { row["parent_tool_use_id"] = parent }
    return row
}

private func claudeDelta(_ output: Int, parent: String? = nil) -> [String: Any] {
    var row: [String: Any] = ["type": "stream_event", "event": ["type": "message_delta", "usage": ["output_tokens": output]]]
    if let parent { row["parent_tool_use_id"] = parent }
    return row
}

private func claudeResult(plain: Int, read: Int, made: Int, output: Int, error: Bool = false) -> [String: Any] {
    ["type": "result", "is_error": error,
     "usage": ["input_tokens": plain, "cache_read_input_tokens": read, "cache_creation_input_tokens": made,
               "output_tokens": output, "cache_creation": ["ephemeral_5m_input_tokens": made]] as [String: Any]]
}

/// The same two steps ClaudeEngine takes for each row it reads.
private func claudeEvents(_ rows: [[String: Any]], _ stream: ClaudeStreamUsage) -> [EngineEvent] {
    rows.flatMap { row in
        stream.observe(row)
        return ClaudeEngine.parse(row, stream: stream)
    }
}

private func spent(_ events: [EngineEvent]) -> [TokenUse] {
    events.compactMap { if case let .turnTokens(t) = $0 { t } else { nil } }
}

private func codexReport(_ turn: String?, call: Int?, total: Int?, thread: String = "chat") -> [String: Any] {
    func counts(_ n: Int) -> [String: Any] {
        ["inputTokens": n - 10, "cachedInputTokens": 20, "cacheWriteInputTokens": 5, "outputTokens": 10,
         "reasoningOutputTokens": 4, "totalTokens": n]
    }
    var usage: [String: Any] = [:]
    if let call { usage["last"] = counts(call) }
    if let total { usage["total"] = counts(total) }
    var params: [String: Any] = ["threadId": thread, "tokenUsage": usage]
    if let turn { params["turnId"] = turn }
    return params
}

@MainActor private func codexEngine(_ thread: String?) -> CodexEngine {
    CodexEngine(sessionId: thread, model: newest, effort: "low", folder: URL(fileURLWithPath: "/tmp")) { _ in }
}

@MainActor private func codexTurn(_ engine: CodexEngine, _ id: String, _ reports: [[String: Any]],
                                  status: String = "completed") -> [EngineEvent] {
    let start = engine.notification("turn/started", ["turn": ["id": id]])
    let during = reports.flatMap { engine.notification("thread/tokenUsage/updated", $0) }
    return start + during + engine.notification("turn/completed", ["turn": ["id": id, "status": status]])
}

@MainActor private func usageChat(_ model: String) -> (Session, Ear) {
    let app = AppModel.shared
    let s = Session(record: SessionRecord(id: UUID(), title: "Usage", updated: Date(), messages: [], model: model,
                                          effort: "medium", folder: app.scratch.path, unread: false, access: .plan))
    let ear = Ear()
    ear.model = model
    ear.sessionId = "chat"
    s.engine = ear
    s.claudeSessionId = "chat"
    s.gitRoot = ""
    app.sessions.append(s)
    return (s, ear)
}

@MainActor private func working(_ s: Session) {
    s.state = .working(since: Date(), activity: "Test")
    s.beginMeter(Meter(ready: true))
}

@MainActor private func sideStep(_ s: Session, _ member: Member) -> SideRun {
    let step = TeamPlan.Step(text: "Check", owner: member.id, state: .working)
    var plan = s.plan ?? TeamPlan(goal: "Ship", steps: [], phase: .paused)
    plan.steps.append(step)
    s.plan = plan
    let run = SideRun(step: step.id, member: member.id, model: member.model)
    s.sideRuns.append(run)
    return run
}

@MainActor func discoveryUsageParity() {
    let app = AppModel.shared

    // Claude: look for a tool, call it, answer. Each content block repeats the call's counters.
    let stream = ClaudeStreamUsage()
    let search = [claudeRow("search", plain: 7, read: 1000, made: 200), claudeRow("search", plain: 7, read: 1000, made: 200, snapshot: true),
                  claudeRow("search", plain: 7, read: 1000, made: 200, snapshot: true), claudeDelta(11)]
    let use = [claudeRow("use", plain: 5, read: 1200, made: 300), claudeRow("use", plain: 5, read: 1200, made: 300, snapshot: true), claudeDelta(13)]
    let reply = [claudeRow("answer", plain: 3, read: 1500, made: 40), claudeDelta(17)]
    let whole = TokenUse(read: 4255, cached: 3700, written: 41, made: 540)
    let found = spent(claudeEvents(search + use + reply + [claudeResult(plain: 15, read: 3700, made: 540, output: 41)], stream))
    check("Discovery · Claude counts search, call and answer once", found == [whole], "\(found)")
    var message = ChatMessage(author: .claude, text: "Done")
    message.tokens = found.first
    let panel = UsageTotals([message])
    check("Discovery · Claude plain input, cache reads and cache writes add up to the input",
          panel.input.value == 4255 && panel.cached.value == 3700 && panel.created.value == 540 &&
          (panel.uncached.value ?? 0) - (panel.created.value ?? 0) == 15 && panel.total.exact == 4296.formatted(), "")

    let stopped = spent(claudeEvents(search + [use[0], claudeResult(plain: 0, read: 0, made: 0, output: 0, error: true)], stream))
    check("Discovery · Stop inside the call after a search keeps both measured calls",
          stopped == [TokenUse(read: 2712, cached: 2200, written: 12, made: 500, partial: true)], "\(stopped)")

    let compacted = search + [["type": "system", "subtype": "status", "status": "compacting"],
                              ["type": "system", "subtype": "compact_boundary"]] + use + reply
    let after = spent(claudeEvents(compacted + [claudeResult(plain: 15, read: 3700, made: 540, output: 41)], stream))
    check("Discovery · Claude compaction inside a turn neither resets nor repeats counters", after.count == 1 &&
          after[0].read == whole.read && after[0].cached == whole.cached && after[0].made == whole.made && after[0].written == whole.written, "\(after)")

    var replay = claudeRow("old", plain: 900, read: 900, made: 900, output: 900, snapshot: true)
    replay["isReplay"] = true
    let lower = claudeRow("search", plain: 1, read: 2, made: 3, snapshot: true)
    _ = claudeEvents([replay] + search + [lower], stream)
    check("Discovery · Claude replayed rows and late lower snapshots change nothing",
          stream.finish() == TokenUse(read: 1207, cached: 1000, written: 11, made: 200, partial: true), "")

    let helpers = [claudeRow("main", plain: 1, read: 100, made: 10), claudeRow("h1", plain: 2, read: 20, made: 3, parent: "one"),
                   claudeRow("h2", plain: 4, read: 40, made: 5, parent: "two"), claudeDelta(50, parent: "one"),
                   claudeDelta(70, parent: "two"), claudeDelta(9)]
    let aside = claudeEvents(helpers, stream)
    check("Discovery · interleaved Claude helpers keep their own output",
          stream.finish() == TokenUse(read: 185, cached: 160, written: 129, made: 18, partial: true) &&
          aside.filter { if case .context = $0 { true } else { false } }.count == 1, "A helper must not move the main context gauge")

    let bare = TokenUse(claude: ["input_tokens": 12, "output_tokens": 3])
    message.tokens = bare
    let unreported = UsageTotals([message])
    check("Discovery · unreported cache counters stay unknown", unreported.total.value == 15 &&
          [unreported.cached, unreported.uncached, unreported.created].allSatisfy { $0.exact == "—" }, "")

    // GPT, reopened: the resumed thread repeats its last record, then repeats it under the new turn.
    let resumed = codexEngine("chat")
    let history = resumed.notification("thread/tokenUsage/updated", codexReport("before", call: 500, total: 90_000))
    let next = spent(codexTurn(resumed, "now", [codexReport("now", call: 500, total: 90_000),
                                                codexReport("now", call: 600, total: 90_600), codexReport("now", call: 700, total: 91_300)]))
    check("Discovery · a resumed GPT thread charges only the new calls",
          history.isEmpty && next == [TokenUse(read: 1280, cached: 40, written: 20, made: 10, thought: 8)], "\(next)")
    let shuffled = spent(codexTurn(resumed, "shuffled", [codexReport("shuffled", call: 300, total: 92_000),
                                                         codexReport("shuffled", call: 400, total: 91_700),
                                                         codexReport("shuffled", call: 300, total: 92_000)]))
    check("Discovery · GPT records out of order each count once", shuffled.first?.total == 700, "\(shuffled)")
    let cumulative = spent(codexTurn(resumed, "cumulative", [codexReport("cumulative", call: nil, total: 92_900),
                                                             codexReport("cumulative", call: nil, total: 92_400)]))
    check("Discovery · an older GPT running total adds nothing", cumulative.first?.total == 900, "\(cumulative)")
    check("Discovery · a GPT turn without a record is unknown", spent(codexTurn(resumed, "silent", [])).isEmpty, "")
    resumed.sessionId = "other"
    let moved = spent(codexTurn(resumed, "now", [codexReport("now", call: 600, total: 90_600, thread: "other")]))
    check("Discovery · another GPT thread starts its own counters", moved.first?.total == 600, "\(moved)")

    // Parallel side steps beside the speaker, each with its own record, or none.
    let (team, lead) = usageChat("opus")
    defer { app.delete(team) }
    let peer = Member(model: newest, effort: "low", role: .builder, nativeId: "peer"), other = Member(model: "grok-4.7", effort: "low", role: .reviewer)
    team.members = [Member(model: "opus", effort: "medium", role: .lead), peer, other]
    team.speaker = team.members[0].id
    working(team)
    let first = sideStep(team, peer), second = sideStep(team, other)
    app.sideEvents([.text("A"), .turnTokens(TokenUse(read: 100, cached: 10, written: 5))], run: first, in: team)
    app.hear([.text("Lead"), .turnTokens(TokenUse(read: 1000, cached: 900, written: 50, made: 60))], from: lead, in: team)
    app.sideEvents([.turnTokens(TokenUse(read: 200, cached: 20, written: 7)), .usageIdentity(thread: "peer", turn: "t1"),
                    .turnDone(error: nil)], run: first, in: team)
    app.sideEvents([.text("B"), .turnDone(error: nil)], run: second, in: team)
    let late = EngineEvent.lateUsage(thread: "peer", turn: "t1", use: TokenUse(read: 400, cached: 30, written: 20))
    app.hear([late, late], from: lead, in: team)
    let sides = team.countedReplies
    let side = UsageTotals(sides)
    check("Discovery · parallel steps keep their own counters and late correction",
          sides.first { $0.speaker == newest }?.tokens?.total == 420 && team.turnTokens?.total == 1050 && team.isWorking, "")
    check("Discovery · a side step without a record makes the total a lower bound",
          sides.first { $0.speaker == "grok-4.7" }.map { $0.tokens == nil } == true && side.total.exact == "≥420" &&
          TokensBlock.rows(sides, background: nil).first { $0.id == .grok }?.sums.total.exact == "—", side.total.exact)
    app.hear([.turnDone(error: nil)], from: lead, in: team)
    check("Discovery · the speaker is counted once beside its side steps", UsageTotals(team.countedReplies).total.value == 1470, "")

    // Replies with nothing to show, started by you.
    let (quiet, ear) = usageChat(newest)
    defer { app.delete(quiet) }
    working(quiet)
    app.hear([.usageIdentity(thread: "chat", turn: "q1"), .turnTokens(TokenUse(read: 30, cached: 0, written: 2)), .turnDone(error: nil)], from: ear, in: quiet)
    working(quiet)
    app.hear([.usageIdentity(thread: "chat", turn: "q2"), .turnDone(error: nil)], from: ear, in: quiet)
    let silent = Session(record: quiet.record)
    check("Discovery · empty replies keep a count, or stay unknown", silent.messages.isEmpty && silent.countedReplies.count == 2 &&
          UsageTotals(silent.countedReplies).total.exact == "≥32", UsageTotals(silent.countedReplies).total.exact)
    app.hear([.lateUsage(thread: "chat", turn: "q2", use: TokenUse(read: 40, cached: 0, written: 1))], from: ear, in: quiet)
    check("Discovery · a late record fills in a reply with nothing to show", UsageTotals(quiet.countedReplies).total.exact == "73", "")

    // A guest asked once, whose record arrives after it has left.
    let (host, speaker) = usageChat("opus")
    defer { app.delete(host) }
    let id = app.invite(newest, to: host, once: true).id
    let guest = Ear()
    guest.model = newest
    host.engines[id] = guest
    host.engines[host.members[0].id] = speaker
    if let m = host.members.first(where: { $0.id == id }) { app.load(m, in: host) }
    working(host)
    app.hear([.text("Guest"), .usageIdentity(thread: "guest", turn: "g1"), .turnDone(error: nil)], from: guest, in: host)
    let gone = !host.members.contains { $0.id == id }
    app.hear([.lateUsage(thread: "guest", turn: "g1", use: TokenUse(read: 80, cached: 8, written: 4))], from: guest, in: host)
    check("Discovery · a guest's late record lands on its own reply", gone && host.countedReplies.count == 1 &&
          host.countedReplies.first?.role == "Asked once" && host.countedReplies.first?.tokens?.total == 84 && host.turnTokens == nil, "")
}

/// Work that ends outside a reply. Fails on the 0.3.3 baseline, where its count is dropped.
@MainActor func discoveryUsageGapParity() {
    let app = AppModel.shared

    // Codex 0.177.4 answers /compact at once, then runs it as a turn of its own. That turn reports
    // the new context size with no input or output, and the running total doesn't move.
    func estimate(_ turn: String, size: Int, total: Int) -> [String: Any] {
        var report = codexReport(turn, call: nil, total: total)
        var usage = report["tokenUsage"] as? [String: Any] ?? [:]
        usage["last"] = ["inputTokens": 0, "cachedInputTokens": 0, "outputTokens": 0, "reasoningOutputTokens": 0, "totalTokens": size]
        report["tokenUsage"] = usage
        return report
    }
    let (chat, _) = usageChat(newest)
    defer { app.delete(chat) }
    let codex = codexEngine("chat")
    chat.engine = codex
    working(chat)
    app.hear([.text("One")] + codexTurn(codex, "one", [codexReport("one", call: 800, total: 800)]), from: codex, in: chat)
    working(chat)
    app.hear([.notice("Conversation compacted", warn: false, key: "compact"), .turnDone(error: nil)], from: codex, in: chat)
    app.hear(codexTurn(codex, "compact", [estimate("compact", size: 300, total: 800)]), from: codex, in: chat)
    let packed = UsageTotals(Session(record: chat.record).countedReplies).total.exact
    check("Discovery gap · GPT /compact is unknown, never free", packed == "≥800" && !chat.isWorking, packed)
    let midway = codexTurn(codex, "midway", [codexReport("midway", call: 900, total: 1700), estimate("midway", size: 400, total: 1700),
                                             codexReport("midway", call: 700, total: 2400)])
    check("Discovery gap · a GPT compaction inside a turn makes it a lower bound",
          spent(midway).first?.total == 1600 && spent(midway).first?.partial == true &&
          midway.contains { if case .context(used: 400, _) = $0 { true } else { false } }, "\(spent(midway))")
    check("Discovery gap · a GPT context estimate alone is not a measured zero",
          spent(codexTurn(codex, "cut", [estimate("cut", size: 400, total: 2400)], status: "interrupted")).isEmpty, "")

    // Claude Code 2.1.347 reports zero for /compact. Only the thread's running total has its call.
    func lifetime(_ result: [String: Any], plain: Int, read: Int, made: Int, output: Int) -> [String: Any] {
        var row = result
        row["modelUsage"] = ["claude-sonnet": ["inputTokens": plain, "cacheReadInputTokens": read,
                                               "cacheCreationInputTokens": made, "outputTokens": output]]
        return row
    }
    let boundary: [String: Any] = ["type": "system", "subtype": "compact_boundary"]
    let nothing = claudeResult(plain: 0, read: 0, made: 0, output: 0)
    let kept = ClaudeStreamUsage()
    let before = spent(claudeEvents([claudeRow("one", plain: 1, read: 1000, made: 100), claudeDelta(10),
                                     lifetime(claudeResult(plain: 1, read: 1000, made: 100, output: 10), plain: 1, read: 1000, made: 100, output: 10)], kept))
    let compact = spent(claudeEvents([boundary, lifetime(nothing, plain: 3, read: 3000, made: 300, output: 30)], kept))
    let local = spent(claudeEvents([lifetime(nothing, plain: 3, read: 3000, made: 300, output: 30)], kept))
    check("Discovery gap · Claude /compact counts its own call", before.first?.total == 1111 &&
          compact == [TokenUse(read: 2202, cached: 2000, written: 20, made: 200)] && local.first?.total == 0, "\(compact)")
    let reopened = spent(claudeEvents([boundary, lifetime(nothing, plain: 3, read: 3000, made: 300, output: 30)], ClaudeStreamUsage()))
    check("Discovery gap · Claude /compact after reopening is unknown, not zero or the whole thread", reopened.isEmpty, "\(reopened)")
    let within = [claudeRow("two", plain: 2, read: 20, made: 0), claudeDelta(5), boundary,
                  claudeResult(plain: 2, read: 20, made: 0, output: 5)]
    check("Discovery gap · a Claude compaction without a running total is a lower bound",
          spent(claudeEvents(within, ClaudeStreamUsage())) == [TokenUse(read: 22, cached: 20, written: 5, made: 0, partial: true)], "")

    // Claude picks work up by itself and has nothing to say, then helpers finish as its process closes.
    let (solo, claude) = usageChat("opus")
    defer { app.delete(solo) }
    let stream = ClaudeStreamUsage()
    app.hear(claudeEvents([claudeRow("bg", plain: 2, read: 50, made: 8), claudeDelta(3),
                           claudeResult(plain: 2, read: 50, made: 8, output: 3)], stream), from: claude, in: solo)
    check("Discovery gap · quiet Claude background work is counted", UsageTotals(solo.countedReplies).total.exact == "63" && !solo.isWorking,
          UsageTotals(solo.countedReplies).total.exact)
    _ = claudeEvents([claudeRow("helper", plain: 1, read: 20, made: 0, parent: "task"), claudeDelta(6, parent: "task")], stream)
    app.hear([stream.finish().map { .turnTokens($0) }, .exited].compactMap { $0 }, from: claude, in: solo)
    check("Discovery gap · a helper cut off after the reply is a lower bound", UsageTotals(solo.countedReplies).total.exact == "≥90",
          UsageTotals(solo.countedReplies).total.exact)
    app.hear([.turnTokens(TokenUse()), .turnDone(error: nil)], from: claude, in: solo)
    check("Discovery gap · an empty record adds no row", solo.countedReplies.count == 2, "\(solo.countedReplies.count)")

    // A member with nothing to say while another speaks.
    let (team, lead) = usageChat("opus")
    defer { app.delete(team) }
    let peer = Member(model: newest, effort: "low", role: .builder, nativeId: "peer")
    team.members = [Member(model: "opus", effort: "medium", role: .lead), peer]
    team.speaker = team.members[0].id
    let parked = Ear()
    parked.model = newest
    team.engines[peer.id] = parked
    working(team)
    let report: [EngineEvent] = [.usageIdentity(thread: "peer", turn: "b1"), .turnTokens(TokenUse(read: 70, cached: 0, written: 5)), .turnDone(error: nil)]
    app.hear(report, from: parked, in: team)
    app.hear([.text("Lead"), .turnTokens(TokenUse(read: 10, cached: 0, written: 1)), .turnDone(error: nil)], from: lead, in: team)
    let rows = TokensBlock.rows(team.countedReplies, background: nil)
    check("Discovery gap · a parked member's quiet work is counted on its own provider",
          rows.first { $0.id == .openai }?.sums.total.value == 75 && rows.first { $0.id == .claude }?.sums.total.value == 11, "")
    app.hear([.text("More")], from: parked, in: team)
    app.hear([.turnTokens(TokenUse(read: 90, cached: 0, written: 9)), .turnDone(error: nil)], from: parked, in: team)
    check("Discovery gap · visible background work still counts once", UsageTotals(team.countedReplies).total.value == 185,
          UsageTotals(team.countedReplies).total.exact)

    // A stopped step reports after its plan was replaced.
    let run = sideStep(team, peer)
    app.sideEvents([.turnTokens(TokenUse(read: 33, cached: 0, written: 2, partial: true))], run: run, in: team)
    run.stopped = true
    team.plan = TeamPlan(goal: "New", steps: [.init(text: "Other", owner: peer.id)], phase: .proposed)
    app.sideEvents([.turnDone(error: nil)], run: run, in: team)
    check("Discovery gap · a side step outlives its plan", UsageTotals(team.countedReplies).total.value == 220 &&
          team.hiddenUsage.contains { $0.stopped && $0.tokens?.total == 35 }, UsageTotals(team.countedReplies).total.exact)
}
