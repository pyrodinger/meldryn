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

    let villages = ChatMessage(author: .you, text: "List 100 fictional village names.")
    let names = (1...100).map { "\($0). Village \($0)" }.joined(separator: "\n")
    let list = ChatMessage(author: .claude, text: names)
    let summaryList = BackgroundWork.extract([villages, list])?.text ?? ""
    check("background: counts delivered names, not punctuation", summaryList == "Generated 100 fictional village names.", summaryList)
    var partial = ChatMessage(author: .claude, text: "1. First\n2. Second\n3. Third\n4.")
    let incomplete = BackgroundWork.extract([villages, partial])?.text ?? ""
    check("background: a partial list isn't a complete one", incomplete.contains("3 of 100"), incomplete)
    let irregular = ChatMessage(author: .claude, text: "1. First\n1. First again\n3. Third")
    check("background: skipped and duplicated ordinals cannot imply completion",
          BackgroundWork.extract([villages, irregular])?.text.contains("irregular") == true, "")
    partial.stopped = true
    check("background: an interrupted list stays interrupted", BackgroundWork.extract([villages, partial])?.text.contains("stopped") == true, "")
    let question = ChatMessage(author: .you, text: "No tools. Reply with only the result of 37 times 19.")
    let number = ChatMessage(author: .claude, text: "703")
    let addRequest = ChatMessage(author: .you, text: "Add 41 to the previous result.")
    let result = ChatMessage(author: .claude, text: "744")
    let numeric = BackgroundWork.extract([question, number, addRequest, result])?.text ?? ""
    check("background: retain the objective and verify arithmetic", numeric.contains("37 times 19") &&
          numeric.contains("Added 41 to the previous result of 703, producing 744."), numeric)
    let formatted = ChatMessage(author: .claude, text: "37 × 19 = **703**")
    check("background: read a formatted arithmetic answer", BackgroundWork.extract([question, formatted, addRequest, result])?.text == numeric, numeric)
    let mismatch = BackgroundWork.extract([question, number, addRequest, ChatMessage(author: .claude, text: "745")])?.text ?? ""
    check("background: no invented operation for an incorrect answer", !mismatch.contains("Added") && mismatch.contains("745"), mismatch)
    let review = ChatMessage(author: .you, text: "Review this code.")
    let finding = #"{"findings":[{"issue":"Authorization allows either permission","fix":"Replace OR with AND"}]}"#
    let ticks = String(repeating: "\u{60}", count: 3)
    let fenced = ticks + "json\n" + finding + "\n" + ticks
    for answer in [finding, fenced, "Review:\n\n" + fenced] {
        let response = ChatMessage(author: .claude, text: answer)
        let report = BackgroundWork.extract([review, response])
        let line = report?.text ?? ""
        check("background: structured review presents a proposal", line.contains("Authorization") &&
              line.contains("Suggested fix") && line.contains("Replace OR with AND") && !line.contains("{") && report?.done.isEmpty == true, line)
    }
    for (answer, expected) in [(ticks + "swift\nlet x = 1\n" + ticks, "code sample"),
                               ("| Key | Value |\n|---|---|\n| a | b |\n| b | c |", "table with 2 rows"),
                               ("**Done.** All good.", "Done."), ("...", "No clear"), ("Yes", "Review this code.")] {
        let line = BackgroundWork.extract([review, ChatMessage(author: .claude, text: answer)])?.text ?? ""
        check("background: \(expected)", line.contains(expected) && !line.contains(ticks) && !line.contains("|"), line)
    }
    let transfer = ChatMessage(author: .notice, text: "", pass: PlanPass(from: "opus", to: "grok-4.7", step: "Review the plan"))
    let pending = ChatMessage(author: .claude, text: "Ready.", planned: true)
    check("background: delegation and proposed work aren't completion",
          BackgroundWork.extract([review, transfer])?.text.contains("Delegated") == true &&
          BackgroundWork.extract([review, pending])?.text.contains("awaiting approval") == true, "")
    let restored = Session(record: SessionRecord(id: UUID(), title: "New session", updated: Date(),
        messages: [ChatMessage(author: .notice, text: "Joined"), villages, list],
        model: "opus", effort: "high", folder: "/tmp", unread: false))
    restored.summary = Summary(text: "1.", done: [], at: Date(), messages: 3)
    BackgroundWork.refresh(restored, restoring: true)
    check("background: repair placeholders with an initial notice", restored.title == villages.text && restored.summary?.text == summaryList, restored.title)
    restored.title = "My notes"
    restored.titled = true
    restored.messages[2] = partial
    BackgroundWork.refresh(restored)
    check("background: same-length history refresh preserves custom title",
          restored.title == "My notes" && restored.summary?.text.contains("stopped") == true, "")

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
