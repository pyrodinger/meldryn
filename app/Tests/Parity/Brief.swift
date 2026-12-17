import Foundation

@MainActor func briefParity() {
    func chat(_ messages: [ChatMessage]) -> Session {
        Session(record: SessionRecord(id: UUID(), title: "Checkout", updated: Date(), messages: messages,
                                      model: "opus", effort: "high", folder: "/tmp", unread: false))
    }
    let original = chat([
        ChatMessage(author: .you, text: "Simplify the checkout."),
        ChatMessage(author: .you, text: "Keep the Pay button. Ask me before publishing."),
        ChatMessage(author: .claude, text: "We chose native controls.\nChanged the layout.", steps: [
            Step(id: "a", kind: .edit, tool: "Edit", title: "Edited", detail: "/tmp/cart.swift", done: true, diff: "PRIVATE_DIFF"),
            Step(id: "b", kind: .command, tool: "Command", title: "Ran", detail: "PRIVATE_COMMAND", output: "PRIVATE_OUTPUT", done: true),
            Step(id: "c", kind: .edit, tool: "Edit", title: "Failed", detail: "PRIVATE_FAILED", failed: true, done: true)
        ], thinking: "PRIVATE_THOUGHT"),
        ChatMessage(author: .you, text: "Try a wider card.", files: ["/tmp/design.md"]),
        ChatMessage(author: .you, text: "Check the new spacing."),
        ChatMessage(author: .you, text: "Actually, use the compact card."),
        ChatMessage(author: .you, text: "PRIVATE_LINK", linked: true),
        ChatMessage(author: .you, text: "PRIVATE_SCHEDULE", checkIn: UUID()),
        ChatMessage(author: .claude, text: "The compact card is done. Remaining work is keyboard navigation.")
    ])
    original.draftText = "PRIVATE_DRAFT"
    original.summary = Summary(text: "Checkout overview", done: ["Contrast tested"], at: Date(), messages: 3)
    let first = ContinuationBrief.make(original)
    check("Automatic brief", first.contains("Simplify the checkout") && first.contains("We chose native controls.") && first.contains("Ask me before publishing") &&
          first.contains("use the compact card") && first.contains("keyboard navigation") &&
          first.contains("Checkout overview") && first.contains("Contrast tested"), "Retain scope, constraints, progress and latest correction")
    check("Handoff files", first.contains("/tmp/design.md") && first.contains("/tmp/cart.swift") &&
          !first.contains("PRIVATE_"), "Carry paths without drafts, linked requests, tool data or private thinking")

    let report = TeamReport(final: false, done: [.init(model: "opus", text: "Tab order tested")],
                            decided: [.init(model: "opus", text: "One primary button")],
                            asks: [.init(model: "opus", text: "Which accent?")], minutes: 2, stepsDone: 1, stepsTotal: 2)
    let second = chat([ChatMessage(author: .notice, text: "Update from the team", report: report)])
    second.chatState.continuedFrom = original.id
    second.chatState.handoff = first
    let recap = ContinuationBrief.read(second)?.recap ?? []
    check("Recap before a reply", recap.map(\.label) == ["Goal", "Decision", "Progress"] &&
          recap.first?.text == "Simplify the checkout." && recap.last?.text.contains("keyboard navigation") == true &&
          !recap.contains { $0.text.contains("PRIVATE_") || $0.text.contains(original.id.uuidString) },
          "Use the saved handoff without leaking draft data or routing identifiers")
    let next = ContinuationBrief.make(second)
    check("Team handoff", next.contains("One primary button") && next.contains("Tab order tested") &&
          next.contains("Which accent?") && next.contains("Simplify the checkout"), "Retain prior scope and current team status")
    let third = chat([ChatMessage(author: .you, text: "Use blue."), ChatMessage(author: .claude, text: "All checks passed.")])
    third.chatState.continuedFrom = second.id
    third.chatState.handoff = next
    let restored = Session(record: third.record)
    let savedRecap = ContinuationBrief.read(restored)?.recap ?? []
    check("Reopen with team recap", savedRecap.map(\.text) == ["Simplify the checkout.", "One primary button",
          "Tab order tested", "Which accent?"], "Show earlier decisions and open questions independently of new replies")
    restored.chatState.handoff = "invalid"
    check("Unreadable handoff", ContinuationBrief.read(restored) == nil && ContinuationBrief.read(original) == nil,
          "Never display raw handoff data or add a recap to ordinary chats")
    for _ in 0..<8 { third.chatState.handoff = ContinuationBrief.make(third) }
    let final = ContinuationBrief.make(third)
    check("Repeated handoff", final.components(separatedBy: "Simplify the checkout").count == 2 &&
          final.contains("One primary button") && final.contains("Use blue.") && final.contains("All checks passed.") &&
          !final.contains("Which accent?") && !final.contains("keyboard navigation") && final.utf8.count < 8192,
          "Merge earlier decisions without nesting, stale questions or superseded reply text")

    let interrupted = chat([ChatMessage(author: .you, text: "Fix layout"),
                            ChatMessage(author: .claude, text: "Misleading success", stopped: true)])
    check("Incomplete reply", !ContinuationBrief.make(interrupted).contains("Misleading success"), "Do not mark stopped work as done")
    let long = String(repeating: "例", count: 30_000)
    let padding = String(repeating: "Layout details. ", count: 40)
    let restricted = chat([ChatMessage(author: .you, text: padding + "Please do not edit billing.swift without asking. " + padding)])
    check("Handoff preserves a restriction in the middle of a long request",
          ContinuationBrief.make(restricted).contains("do not edit billing.swift without asking"),
          "The goal excerpt alone omits the protected file")
    let large = chat([ChatMessage(author: .you, text: "Begin " + long + " end of request"),
                      ChatMessage(author: .claude, text: "Start " + long + " pending tests")])
    let compressed = ContinuationBrief.make(large)
    check("Bounded brief", compressed.utf8.count < 8192 && compressed.contains("end of request") &&
          compressed.contains("pending tests") && !compressed.contains("�"), "Keep both ends of long Unicode messages")
}
