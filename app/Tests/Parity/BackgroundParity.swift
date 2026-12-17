import Foundation

@MainActor func backgroundParity() {
    var reply = ChatMessage(author: .claude, text: "Work is complete. Extra details.", thinking: "Private thought")
    let summary = BackgroundWork.extract([reply])
    check("background: extract only visible words", summary?.text == "Work is complete." && summary?.done == [], "")
    reply.error = "private error detail"
    check("background: never report a failed reply as done", BackgroundWork.extract([reply])?.text == "The last reply didn’t finish.", "")

    let edits = [
        Step(id: "1", kind: .edit, tool: "Edit", title: "Edited Cart.swift", detail: "private path", output: "private content", done: true),
        Step(id: "2", kind: .edit, tool: "Edit", title: "Failed edit", failed: true, done: true),
        Step(id: "3", kind: .command, tool: "Bash", title: "private command", done: true),
        Step(id: "4", kind: .edit, tool: "Edit", title: "Unfinished edit")
    ]
    let report = TeamReport(final: false, done: [.init(model: "opus", text: "Fixed checkout")], decided: [],
                            asks: [.init(model: "opus", text: "Which layout?")], minutes: 1, stepsDone: 1, stepsTotal: 2)
    let update = ChatMessage(author: .notice, text: "Team report", report: report)
    let team = BackgroundWork.extract([update])
    check("background: the team's open question and completed work", team?.text == "Which layout?" && team?.done == ["Fixed checkout"], "")
    let final = ChatMessage(author: .claude, text: "I'll check it.\n\nAll checks passed.", steps: edits, thinking: "private thought")
    let linked = ChatMessage(author: .claude, text: "Linked reply", linked: true)
    let progress = BackgroundWork.extract([update, final, final, linked])
    check("background: latest outcome and distinct edits after a report",
          progress?.text == "All checks passed." && progress?.done == ["Fixed checkout", "Edited Cart.swift"],
          "Keep the outcome without passing along tool output, thoughts, or linked replies")

    let app = AppModel.shared
    for model in ["opus", "gpt-6.3-astra", "grok-4.7"] {
        let s = Session(record: SessionRecord(id: UUID(), title: "Fixture", updated: Date(), messages: [],
                                              model: model, effort: "medium", folder: "/tmp", unread: false))
        s.background = TokenUse(read: 16, written: 5)
        let previous = s.background
        var current = true
        for i in 1...20 {
            s.messages.append(ChatMessage(author: .you, text: "Next step"))
            s.messages.append(ChatMessage(author: .claude, text: "Finished step \(i)."))
            app.summarize(s)
            current = current && s.summary?.text == "Finished step \(i)." && s.summary?.messages == s.messages.count
        }
        check("background: \(model) updates locally", current && s.background == previous,
              "20 current summaries without changing previous token totals")
    }

    let memory = SharedMemory.shared
    let id = UUID().uuidString
    let first = memory.add("Use metric units.\n" + String(repeating: "Style guide. ", count: 300), by: "Test")!
    let briefing = Briefing()
    briefing.opening(new: true)
    briefing.named(id, was: nil)
    let addition = memory.add("Show dates in UTC.", by: "Test")!
    defer {
        memory.remove(first.id)
        memory.remove(addition.id)
        Told.store(id, nil)
    }
    let reopened = Briefing()
    reopened.opening(new: false)
    let delta = reopened.news(for: id) ?? ""
    check("background: only new facts after reopening", delta.contains(addition.text) &&
          !delta.contains("Style guide") && delta.utf8.count < 256 && reopened.news(for: id) == nil,
          "\(delta.utf8.count) bytes for the memory update")
    reopened.compacted(id, rewrites: false)
    let full = reopened.news(for: id) ?? ""
    check("background: compaction restores all facts", full.contains(first.text) && full.contains(addition.text),
          "Missing context gets the full list")
    memory.update(first.id, "Use miles.")
    let extra = memory.add("Prefer local files.", by: "Test")!
    defer { memory.remove(extra.id) }
    let replacement = reopened.news(for: id) ?? ""
    check("background: an edit plus an addition replaces the list", replacement.contains("Use miles.") &&
          replacement.contains(addition.text) && replacement.contains(extra.text) && !replacement.contains("Style guide"),
          "An edited prefix cannot be treated as unchanged")
}
