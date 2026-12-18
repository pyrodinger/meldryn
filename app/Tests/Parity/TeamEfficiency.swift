import Foundation

@MainActor
func teamEfficiencyParity() {
    let app = AppModel.shared
    let lead = Member(model: "opus", effort: "high", role: .lead, access: .auto)
    let builder = Member(model: "gpt-6.3-astra", effort: "high", role: .builder, access: .auto)
    let reviewer = Member(model: "grok-4.7", effort: "high", role: .reviewer, access: .plan)
    let goal = "Check checkout in both themes."
    let chat = Session(record: SessionRecord(id: UUID(), title: "Checkout", updated: Date(),
        messages: [ChatMessage(author: .you, text: goal)], claudeSessionId: nil,
        model: lead.model, effort: lead.effort, folder: "/tmp", unread: false))
    chat.members = [lead, builder, reviewer]
    chat.speaker = lead.id
    chat.guests = [Member(model: "fable", effort: "low", role: .reviewer, access: .plan, once: true)]

    let literal = "Use `@GPT` in examples. Contact billing@grok.com.\n```swift\n@Grok\n```\n> @Fable, check this."
    var reply = ChatMessage(author: .claude, text: literal)
    let ignored = app.handedTo(by: reply, from: lead, in: chat)
    app.noteOwed(lead, reply: literal, to: [builder.id], in: chat)
    check("team: examples, addresses and quotes don't start turns or returns",
          ignored.members.isEmpty && ignored.guests.isEmpty && chat.owed.isEmpty, "")
    check("team: examples can't promote a reviewer to builder",
          AppModel.roles(in: "Example: `Grok is the builder`\n> @Grok is the builder", for: chat).isEmpty &&
          AppModel.roles(in: "Grok is the builder", for: chat).first?.0 == reviewer.id, "")
    reply.steps = [Step(id: "edit", kind: .edit, tool: "Edit", title: "File")]
    check("team: an edit still triggers review",
          app.handedTo(by: reply, from: lead, in: chat).members == [reviewer.id], "")
    let request = ChatMessage(author: .claude, text: literal + "\n**@GPT**, fix spacing. @Fable, check it.")
    let asked = app.handedTo(by: request, from: lead, in: chat)
    check("team: genuine tags after examples still reach members and guests",
          asked.members == [builder.id] && asked.guests == ["fable"], "")
    check("team: only an actual broadcast sends to all",
          app.order(for: "Explain `@everyone`", in: chat) == [lead.id] &&
          app.order(for: "Thoughts, @Everyone?", in: chat) == [lead.id, builder.id, reviewer.id], "")

    let prompts = chat.members.map { app.prompt(for: $0, in: chat) }
    chat.plan = TeamPlan(goal: goal, steps: [
        .init(text: "Fix spacing", owner: builder.id, state: .done, done: "Fixed spacing"),
        .init(text: "Check both themes", owner: reviewer.id, state: .working),
        .init(text: "Review and summarize", owner: lead.id)
    ], phase: .running)
    let step = app.prompt(for: reviewer, in: chat)
    check("team: each member sees the request, plan format and read-only rules reach the right roles",
          prompts.allSatisfy { $0.contains(goal) } && prompts[0].contains("```plan") &&
          prompts[2].contains("Don't change files.") && prompts[2].contains("PASS") &&
          [goal, "Fixed spacing", "Your step: Check both themes", "Review and summarize", "```step", "Don't change files."].allSatisfy { step.contains($0) },
          "Lead, builder, reviewer, step prompt bytes \((prompts + [step]).map { $0.utf8.count })")

    check("team: future plan steps alone do not request the current time", !ClaudeEngine.wantsTime(step), "")
    chat.plan = nil
    let original = String(repeating: "abc ", count: 300) + "end-of-original"
    chat.messages = [ChatMessage(author: .you, text: original)] +
        (1...12).map { ChatMessage(author: .you, text: "request-\($0).") }
    let retry = AppModel.teamRecovery(for: builder, in: chat)
    let pending = app.prompt(for: builder, in: chat)
    chat.messages.append(ChatMessage(author: .you, text: "later-message"))
    let restored = retry() + pending
    check("team: retain complete original instructions and restore without duplicating the recent tail",
          pending.contains(original) && restored.components(separatedBy: original).count == 2 && !restored.contains("later-message") &&
          restored.components(separatedBy: "request-12.").count == 2, "")

    var returning = builder
    returning.seen = 1
    var previous = ChatMessage(author: .claude, text: "my-earlier-reply")
    previous.speaker = builder.model
    previous.role = builder.role.name
    chat.messages.insert(previous, at: 1)
    let resume = AppModel.teamRecovery(for: returning, in: chat)() + app.prompt(for: returning, in: chat)
    check("team: lost thread restores a returning member's skipped reply",
          [original, "my-earlier-reply", "request-12."].allSatisfy { resume.components(separatedBy: $0).count == 2 }, "")
}
