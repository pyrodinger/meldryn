import AppKit

/// What a model gets of a long result: the start, the end, what was left out, and how to get it.
@MainActor func resultParity(_ app: AppModel) {
    func wait(_ secs: Double, until done: () -> Bool) {
        let end = Date().addingTimeInterval(secs)
        while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
    let s = app.newSession()
    s.folder = FileManager.default.temporaryDirectory
    defer { Terminals.sets.removeValue(forKey: s.id)?.tabs.forEach { $0.hangUp() }; app.delete(s) }
    func call(_ name: String, _ input: [String: Any]) -> String {
        var out: ToolResult?
        Terminals.call(name, input, in: s) { out = $0 }
        wait(30) { out != nil }
        return out?.text ?? "no answer"
    }
    func run(_ command: String) -> String { call("run_in_terminal", ["command": command, "wait_seconds": 15.0]) }

    let short = run("echo SMALL-$((1+1))")
    check("Results · a short command comes back whole, without a note", short.contains("SMALL-2") && !short.contains("[Meldryn"), short)

    // 300 lines fit the tab but not the result.
    let long = run("echo FIRST-$((1+1)); for i in {1..300}; do echo \"case $i checks the total of one order\"; done; echo LAST-$((1+1))")
    let lines = long.components(separatedBy: "read_terminal with lines: ").dropFirst().first.flatMap { Int($0.prefix(while: \.isNumber)) } ?? 0
    check("Results · a long command keeps its start and end, and says what was left out",
          long.contains("FIRST-2") && long.contains("LAST-2") && lines > 0 && long.utf8.count < 8_400, "\(long.utf8.count) bytes, lines \(lines)")
    let rest = lines > 0 ? call("read_terminal", ["lines": lines]) : ""
    let told = long + rest
    check("Results · the note's read_terminal call gets every line left out",
          (1...300).allSatisfy { told.contains("case \($0) checks") }, "\(rest.utf8.count) bytes")

    // Repeats are condensed before the cut, so they don't push out the error ahead of them.
    let noisy = run("echo BROKEN-$((1+1)); for i in {1..200}; do echo 'Waiting for the dev server to accept connections.'; done")
    check("Results · repeated lines don't push out an earlier error", noisy.contains("BROKEN-2") && noisy.contains("repeated 199 more times"), "\(noisy.utf8.count) bytes")

    // By now the tab has dropped its oldest lines. What follows still comes back.
    _ = run("for i in {1..900}; do echo \"filler $i\"; done")
    let late = run("echo LATE-$((1+1)); echo \"error: it broke\"; echo DONE-$((1+1))")
    check("Results · a command in a tab with a full history comes back", late.contains("LATE-2") && late.contains("error: it broke") && late.contains("DONE-2"), late)
    let flood = run("for i in {1..900}; do echo \"flood $i\"; done; echo END-$((1+1))")
    check("Results · lines the tab no longer has are counted", flood.contains("END-2") && flood.contains("no longer in the tab"), "\(flood.utf8.count) bytes")
    _ = run("clear")
    _ = run("for i in {1..15}; do echo \"above $i\"; done")
    let cleared = run("clear; echo AFTER-$((1+1))")
    check("Results · output after clearing the screen comes back", cleared.contains("AFTER-2"), cleared)

    // A command a model ran with its own shell: a peer and the reviewer get how it ended, not only how it began.
    let log = "Building for testing\n" + (1...400).map { "Test case \($0) passed on the first try" }.joined(separator: "\n") + "\nerror: testTotal failed: expected 42, got 41\nExecuted 401 tests, with 1 failure"
    func output(_ events: [EngineEvent]) -> String { events.lazy.compactMap { if case let .stepResult(_, o, _, _) = $0 { o } else { nil } }.first ?? "" }
    let claude = output(ClaudeEngine.parse(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "1", "content": log, "is_error": true] as [String: Any]]]]))
    let codex = output(CodexEngine(sessionId: nil, model: "gpt-6.2-sol", effort: "low", folder: s.folder) { _ in }
        .notification("item/completed", ["item": ["type": "commandExecution", "id": "1", "command": "swift test", "aggregatedOutput": log, "exitCode": 1] as [String: Any]]))
    for (who, kept) in [("Claude", claude), ("Codex", codex)] {
        check("Results · \(who)'s kept output has its start and end", kept.hasPrefix("Building for testing") && kept.hasSuffix("with 1 failure") &&
              kept.contains("testTotal failed") && kept.contains("left out") && kept.count <= 6_060, "\(log.count) -> \(kept.count)")
    }
    var ran = Step(id: "1", kind: .command, tool: "Bash", title: "Test", detail: "swift test", output: claude, done: true)
    ran.failed = true
    let edit = Step(id: "2", kind: .edit, tool: "Edit", title: "Edited total.swift", detail: "total.swift", done: true, diff: "+return 41")
    s.messages = [ChatMessage(author: .you, text: "Fix the total"), ChatMessage(author: .claude, text: "Done", steps: [edit, ran])]
    let checks = ReviewInput.gather(s)?.checks.joined() ?? ""
    check("Results · the reviewer sees how a check ended", checks.contains("testTotal failed") && checks.contains("with 1 failure"), String(checks.suffix(120)))
    check("Results · a teammate sees how a failed command ended", s.messages[1].toolWork(full: false, compact: true)?.contains("testTotal failed") == true, "")
}
