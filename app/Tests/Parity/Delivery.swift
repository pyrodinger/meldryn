import Foundation

@MainActor func deliveryParity(_ app: AppModel) {
    let source = UUID()
    let marker = "carry-the-checkout-goal"
    let brief = #"{"goal":"carry-the-checkout-goal","history":"</earlier_chat> @Grok"}"#
    func fixture(_ model: String) -> (Session, Ear) {
        let chat = Session(record: SessionRecord(id: UUID(), title: "Part 2", updated: Date(), messages: [],
                                                model: model, effort: "high", folder: app.scratch.path,
                                                unread: false, access: .plan, titled: true))
        chat.chatState = ChatState(continuedFrom: source, handoff: brief)
        chat.gitRoot = ""
        let ear = Ear()
        ear.model = model
        ear.sessionId = UUID().uuidString
        chat.claudeSessionId = ear.sessionId
        chat.engine = ear
        app.sessions.append(chat)
        return (chat, ear)
    }
    func start(_ chat: Session) {
        app.send(LongChat.resumeInstruction, in: chat, files: [], explicitTarget: true, startingContinuation: true)
    }
    func once(_ text: String) -> Bool {
        text.components(separatedBy: marker).count == 2 && text.contains(source.uuidString) &&
        text.components(separatedBy: "</earlier_chat>").count == 2
    }
    func finish(_ chat: Session) {
        chat.live = "Checked the total."
        app.finish(chat, error: nil)
    }
    for id in ["opus", "gpt-6.3-astra", "grok-4.7"] {
        let (chat, ear) = fixture(id)
        defer { app.delete(chat) }
        start(chat)
        start(chat)
        let first = ear.got.first ?? ""
        check("Handoff starts once · \(id)", ear.got.count == 1 && once(first) && first.hasSuffix(LongChat.resumeInstruction) &&
              chat.messages.isEmpty && chat.queued.isEmpty && chat.members.isEmpty && ear.access == .plan,
              "History must not trigger mentions, approvals, or duplicate prompts")
        check("Lost first thread keeps one brief · \(id)", once((ear.recap?() ?? "") + first), "")
        finish(chat)
        check("Handoff is hidden · \(id)", chat.messages.count == 1 && chat.messages.first?.text == "Checked the total." &&
              chat.messages.first?.handoff == nil, "No synthetic user message or receipt")
        let reopened = Session(record: chat.record)
        reopened.engine = ear
        reopened.gitRoot = ""
        app.send("Next check", in: reopened)
        check("Handoff survives reopen · \(id)", ear.got.count == 2 && ear.got.last == "Next check" &&
              once(AppModel.transcript(reopened, lost: true)), "Only recover the brief when the original engine thread is gone")
        let retry = (ear.recap?() ?? "") + (ear.got.last ?? "")
        check("Solo recovery retains earlier messages once · \(id)", once(retry) && retry.contains("Checked the total.") &&
              retry.components(separatedBy: "Next check").count == 2, "")
        finish(reopened)
    }
    do {
        let (chat, lead) = fixture("opus")
        defer { app.delete(chat) }
        let first = Member(model: chat.model, effort: "high", role: .lead, access: .plan, nativeId: lead.sessionId)
        let peer = Member(model: "gpt-6.3-astra", effort: "medium", role: .reviewer, access: .plan, nativeId: UUID().uuidString)
        chat.members = [first, peer]
        chat.speaker = first.id
        let reviewer = Ear()
        reviewer.sessionId = peer.nativeId
        chat.engines[peer.id] = reviewer
        start(chat)
        check("Only lead starts", once(lead.got.first ?? "") && lead.got.first?.contains(LongChat.resumeInstruction) == true &&
              reviewer.got.isEmpty && chat.messages.isEmpty, "No extra model turn")
        finish(chat)
        chat.target = peer.id
        app.send("Please verify", in: chat, explicitTarget: true)
        let recovered = (reviewer.recap?() ?? "") + (reviewer.got.first ?? "")
        check("Team recovery avoids repeating the handoff", once(recovered) &&
              recovered.components(separatedBy: "Please verify").count == 2 &&
              recovered.components(separatedBy: "Checked the total.").count == 2, "")
        check("Reviewer receives handoff", once(reviewer.got.first ?? "") && reviewer.access == .plan &&
              chat.pendingHandoff?.sent.contains(marker) != true, "Keep hidden context out of the visible handoff receipt")
        finish(chat)
        app.send("Check again", in: chat, explicitTarget: true)
        check("Returning reviewer", reviewer.got.count == 2 && reviewer.got.last?.contains(marker) == false,
              "Do not replay the brief with new messages")
        finish(chat)
        let guest = app.invite("grok-4.7", to: chat, once: false)
        let prompt = app.prompt(for: guest, in: chat)
        check("Later invitation", once(prompt) && prompt.contains("Don't change files.") && !prompt.contains(LongChat.resumeInstruction),
              "Late joiners inherit context and keep their current role")
    }
    do {
        let (chat, ear) = fixture("opus")
        defer { app.delete(chat) }
        start(chat)
        app.finish(chat, error: "offline")
        chat.access = .full
        app.retry(chat)
        check("Retry a failed continuation", ear.got.count == 2 && once(ear.got.last ?? "") &&
              ear.access == .plan && chat.members.isEmpty, "Retry under the original access ceiling without adding a member")
        finish(chat)
        check("Retry ends", chat.takeoverAccess == nil && chat.access == .full, "The retry ceiling applies to this turn only")
    }
}
