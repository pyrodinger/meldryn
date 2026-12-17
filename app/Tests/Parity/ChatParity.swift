import Foundation

@MainActor func chatParity() {
    let now = Date()
    func fixture(_ model: String, _ tokens: TokenUse?) -> Session {
        let messages = (0..<3).flatMap { _ in [
            ChatMessage(author: .you, text: "Goal", date: now),
            ChatMessage(author: .claude, text: "Done", date: now, tokens: tokens)
        ] }
        return Session(record: SessionRecord(id: UUID(), title: "Test", updated: now, messages: messages,
                                             claudeSessionId: "private-thread", model: model,
                                             effort: "high", folder: "/tmp", unread: false, access: .plan))
    }

    for provider in ["opus", "gpt-6", "grok-build"] {
        let s = fixture(provider, TokenUse(read: 230_000))
        check("Long chat · \(provider)", LongChat.suggestion(s, now: now) != nil, "Two reported high reads")
        let unknown = fixture(provider, nil)
        check("Unknown measurements · \(provider)", LongChat.suggestion(unknown) == nil, "No estimated counts")
        unknown.contextUsed = 75
        check("Missing context limit · \(provider)", LongChat.suggestion(unknown) == nil, "No assumed context size")
        unknown.contextWindow = 100
        check("Context pressure · \(provider)", LongChat.suggestion(unknown) != nil, "Reported used and limit")
    }

    let s = fixture("opus", TokenUse(read: 140_000, cached: 136_000))
    check("Warm cache", LongChat.suggestion(s, now: now) == nil, "Moderate read and high cache share")
    check("Returning after a break", LongChat.suggestion(s, now: now.addingTimeInterval(3601)) != nil, "Inactivity rule")
    let weak = fixture("opus", TokenUse(read: 140_000, cached: 50_000))
    check("Low cache", LongChat.suggestion(weak, now: now) != nil, "Positive cache readings")
    let unknown = fixture("opus", TokenUse(read: 140_000))
    check("Missing cache", LongChat.suggestion(unknown, now: now) == nil, "No estimate")
    let cold = TokenUse(claude: ["input_tokens": 140_000, "cache_read_input_tokens": 0])
    let coldChat = fixture("opus", cold)
    check("Explicit zero cache", LongChat.suggestion(coldChat, now: now) != nil &&
          Meter(ready: true).reading(coldChat, coldChat.messages.last, outcome: "done").cached == 0,
          "Reported zero counts as a cold cache")
    let missing = TokenUse(claude: ["input_tokens": 70_000])
    let known = TokenUse(read: 70_000, cached: 20_000)
    let partial = fixture("gpt-6", known + missing)
    check("Partial cache total", LongChat.suggestion(partial, now: now) == nil &&
          Meter(ready: true).reading(partial, partial.messages.last, outcome: "done").cached == nil,
          "A missing step leaves the cache share unknown")
    let complete = fixture("gpt-6", TokenUse() + known + TokenUse(read: 70_000, cached: 0))
    check("Complete cache total", LongChat.suggestion(complete, now: now) != nil &&
          Meter(ready: true).reading(complete, complete.messages.last, outcome: "done").cached == 20_000,
          "All steps reported")
    let old = try? JSONDecoder().decode(TokenUse.self, from: Data(#"{"read":140000,"cached":0,"written":1}"#.utf8))
    check("Legacy cache zero", old?.total == 140_001 && LongChat.suggestion(fixture("grok-build", old), now: now) == nil,
          "Older releases stored zero for unknown readings")
    let team = fixture("opus", TokenUse(read: 250_000))
    team.state = .working(since: now, activity: "")
    check("Quiet while running", LongChat.suggestion(team) == nil, "Reply")
    team.state = .idle
    team.approvals = [Approval(id: "1", tool: "read", summary: "", input: Data())]
    check("Quiet during approval", LongChat.suggestion(team) == nil && LongChat.continuation(team, summary: "draft") == nil,
          "Recheck even after preview opens")
    team.approvals = []
    team.questions = [Question(id: "q", items: [], input: Data())]
    check("Quiet during question", LongChat.suggestion(team) == nil, "Pending question")
    team.questions = []
    team.plan = TeamPlan(goal: "", steps: [], phase: .running)
    check("Quiet during plan", LongChat.suggestion(team) == nil, "Running plan")
    team.plan = nil
    team.queued = [QueuedMessage(text: "waiting", held: true)]
    check("Quiet with a queue", LongChat.suggestion(team) == nil, "Even while held")
    team.queued = []
    team.members = [
        Member(model: team.model, effort: team.effort, role: .lead, access: team.access, nativeId: "old", seen: 2),
        Member(model: "gpt-6", effort: "medium", role: .reviewer, access: .plan, nativeId: "other", seen: 1)
    ]
    team.speaker = team.members[0].id
    team.chatState.dismissal = LongChat.suggestion(team)
    check("Team dismissal", team.chatState.dismissal != nil && LongChat.suggestion(team) == nil, "Team follows the same rule")
    let more = ChatMessage(author: .claude, text: "new", tokens: TokenUse(read: 380_000))
    team.messages += [more, more]
    check("Discreet after dismissal", LongChat.suggestion(team) == nil, "Fewer than three new replies")
    team.messages.append(more)
    check("Reconsider after growth", LongChat.suggestion(team) != nil, "Three replies and 50% growth")
    team.summary = Summary(text: "Existing overview", done: ["Finished task"], at: now, messages: 3)
    team.draftText = "private draft"
    team.allowedThisSession = ["old grant"]
    team.bookmarks = [team.messages[0].id]
    let original = team.record
    let fresh = LongChat.continuation(team, summary: "Edited overview")
    check("Review summary", LongChat.summary(team).contains("Existing overview") && fresh?.messages.count == 1 &&
           fresh?.messages.first?.text.contains("Edited overview") == true, "Carry approved text only")
    check("Link and defaults", fresh?.chatState?.continuedFrom == team.id && fresh?.folder == team.folder.path &&
           fresh?.model == team.model && fresh?.access == .plan && fresh?.effort == team.effort, "Preserve the setup")
    check("Team roles", fresh?.members?.last?.role == .reviewer && fresh?.members?.last?.effort == "medium" &&
           fresh?.members?.last?.access == .plan && fresh?.members?.last?.model == "gpt-6", "Roster and restrictions")
    check("Fresh threads", fresh?.claudeSessionId == nil && fresh?.allowed == nil &&
           fresh?.members?.allSatisfy { $0.nativeId == nil && $0.seen == 0 } == true && fresh?.chatState?.draft == nil,
          "No grants, drafts or engine references")
    let solo = LongChat.continuation(s, summary: "Only this")
    check("Solo carryover", solo?.leadSeen == 0 && solo?.members == nil && solo?.claudeSessionId == nil, "Supply summary on first send")
    let edit = LongChat.edited(team, before: team.messages[2].id, text: "Edited")
    check("Safe edit", edit?.messages.count == 2 && edit?.chatState?.draft == "Edited" &&
          edit?.chatState?.editedFrom == team.id, "Fresh draft with earlier context")
    check("Original unchanged", team.messages == original.messages && team.synced == original.members &&
           team.chatState.draft == original.chatState?.draft && team.claudeSessionId == original.claudeSessionId &&
           team.updated == original.updated, "No change to the source")
    if let data = try? JSONEncoder().encode(original), let r = try? JSONDecoder().decode(SessionRecord.self, from: data) {
        let restored = Session(record: r)
        check("Chat state round trip", restored.draftText == team.draftText && restored.bookmarks == team.bookmarks &&
              restored.chatState.dismissal?.replies == 3, "Draft, bookmark and dismissal survive closing")
    } else { check("Chat state round trip", false, "Record failed to encode or decode") }
}
