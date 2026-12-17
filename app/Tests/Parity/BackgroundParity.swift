import Foundation

@MainActor func backgroundParity() {
    let connected: [Provider] = [.openai, .grok, .claude]
    let s = Session(record: SessionRecord(id: UUID(), title: "Fixture", updated: Date(), messages: [],
                                          claudeSessionId: nil, model: "opus", effort: "medium", folder: "/tmp", unread: false))
    check("background: connected Claude only", BackgroundWork.canUseHaiku(s, connected: connected) &&
          !BackgroundWork.canUseHaiku(s, connected: [.openai, .grok]), "")
    let guest = Member(model: "opus", effort: "medium", role: .reviewer, access: .plan, once: true)
    s.members = [guest]
    s.speaker = guest.id
    check("background: temporary guest cannot route a summary", !BackgroundWork.canUseHaiku(s, connected: connected), "")
    s.members = []
    s.speaker = nil
    for model in ["gpt-6.3-astra", "grok-4.7"] {
        s.model = model
        check("background: \(model) stays local", !BackgroundWork.canUseHaiku(s, connected: connected), "")
    }
    var reply = ChatMessage(author: .claude, text: "Work is complete. Extra details.", thinking: "Private thought")
    let summary = BackgroundWork.extract([reply])
    check("background: extract only visible words", summary?.text == "Work is complete." && summary?.done == [], "")
    reply.error = "private error detail"
    check("background: never report a failed reply as done", BackgroundWork.extract([reply])?.text == "The last reply didn’t finish.", "")
    let args = Titler.arguments()
    check("background: no tools or saved session", args.contains("--strict-mcp-config") &&
          args.contains("--no-session-persistence") && args.contains("--safe-mode") &&
          args.firstIndex(of: "--tools").map { args[$0 + 1].isEmpty } == true, "")
}
