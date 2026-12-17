import Foundation

@MainActor func engineEfficiencyParity() {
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
}
