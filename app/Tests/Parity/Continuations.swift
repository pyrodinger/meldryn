import Foundation

@MainActor func continuationParity() {
    func fixture(_ title: String) -> Session {
        let messages = [210_000, 235_000, 311_000].flatMap { count in [
            ChatMessage(author: .you, text: "Build"),
            ChatMessage(author: .claude, text: "Done", tokens: TokenUse(read: count))
        ] }
        return Session(record: SessionRecord(id: UUID(), title: title, updated: Date(), messages: messages,
                                             model: "opus", effort: "high", folder: "/tmp", unread: false, access: .plan))
    }

    let original = fixture("Roadmap")
    let reading = LongChat.suggestion(original)
    check("Continuation measurements", reading?.read == 235_000 && reading?.lastRead == 311_000,
          "Keep the threshold separate from the last reply’s actual input")
    let other = fixture("Separate")
    other.messages[5].tokens = nil
    other.contextUsed = 80_000
    other.contextWindow = 100_000
    let fallback = LongChat.suggestion(other)
    check("Continuation context fallback", fallback?.lastRead == nil && fallback?.context == 0.8 &&
          fallback?.caption.contains("tokens") == false, "Avoid a token claim without a reported count")
    let before = original.record
    guard let second = LongChat.continuation(original) else {
        check("Continuation", false, "Could not create part 2")
        return
    }
    let child = Session(record: second)
    let app = AppModel.shared
    let saved = app.sessions
    app.sessions = [child]
    app.pickUpUnfinished()
    check("Reopen before first reply", child.messages.isEmpty && child.chatState.handoff != nil, "No review or fake message")
    var interrupted = second
    interrupted.interruptedAccess = .plan
    let recovered = Session(record: interrupted)
    app.sessions = [recovered]
    app.pickUpUnfinished()
    app.pickUpUnfinished()
    check("Interrupted start", recovered.messages.count == 1 && recovered.messages.first?.error == Trouble.closedWords
          && recovered.messages.first?.retryAccess == .plan, "Report the interruption once without resending")
    app.sessions = saved
    child.messages = [ChatMessage(author: .claude, text: "Second part", steps: [
        Step(id: "edit", kind: .edit, tool: "Edit", title: "Changed layout", detail: "/tmp/layout.swift", done: true)
    ])]
    check("Review continued work", ReviewInput.gather(child)?.request == "Build", "The first reply still has a goal")
    guard let third = LongChat.continuation(child) else {
        check("Continuation", false, "Could not create part 3")
        return
    }
    let grandchild = Session(record: third)
    let handoff = child.chatState.handoff ?? ""
    let legacy = "First part\n\nEarlier Meldryn session: " + original.id.uuidString
    check("Continuation context", handoff.contains("Build") && third.chatState?.handoff?.contains("Build") == true &&
          LongChat.visibleSummary(legacy, parent: original.id) == "First part" &&
          LongChat.visibleSummary(legacy, parent: other.id) == legacy &&
          !handoff.contains(original.id.uuidString), "Separate routing from the user's text")
    let request = ChatMessage(author: .you, text: "Inspect")
    child.messages.append(request)
    let edit = LongChat.edited(child, before: request.id, text: "Check")
    check("Continuation edit", edit?.chatState?.handoff == handoff && edit?.chatState?.handoffSource == original.id &&
          edit?.chatState?.continuedFrom == nil, "Keep history without making a second continuation")
    check("Continuation titles", child.title == "Part 2 · Roadmap" && grandchild.title == "Part 3 · Roadmap",
          "Avoid repeating the old part number")
    var index = WorkspaceIndex()
    let chats = [grandchild, other, child, original]
    func tree() -> ContinuationTree { ContinuationTree(chats, index: index) }
    let all = tree().others
    check("Continuation groups", all.map(\.id) == [original.id, child.id, grandchild.id, other.id] &&
          all.map(\.depth) == [0, 1, 2, 0] && all.map(\.hasChildren) == [true, true, false, false],
          "A recent continuation brings its group to the top")
    index.toggleChat(child.id)
    check("Fold a continuation", tree().others.map(\.id) == [original.id, child.id, other.id], "Hide only descendants")
    index.toggleChat(original.id)
    check("Fold the root", tree().others.map(\.id) == [original.id, other.id], "No orphaned descendants")
    index.reveal(grandchild.id, in: chats)
    check("Reveal a continuation", tree().others.map(\.id) == all.map(\.id), "Open all ancestors on selection")
    let orphans = ContinuationTree([grandchild, child], index: index).others
    check("Missing parent", orphans.map(\.id) == [child.id, grandchild.id] && orphans.map(\.depth) == [0, 1],
          "Archiving or deleting a parent leaves the continuation accessible")
    let project = ChatProject(title: "Existing")
    index.projects = [project]
    index.move(original.id, to: project.id)
    check("Separate projects", tree().others.map(\.depth) == [0, 1, 0, 0], "Respect explicit moves")
    index.move(child.id, to: project.id)
    index.move(grandchild.id, to: project.id)
    check("Nested in project", tree().others.map(\.depth) == [0, 1, 2, 0], "Nest within an existing project")
    child.pinned = true
    check("Pinned continuation", tree().pinned.map(\.id) == [child.id, grandchild.id] &&
          tree().others.map(\.id) == [other.id, original.id], "Honor a pin without duplicating chats")
    check("Source untouched", before.messages == original.messages && before.title == original.title &&
          before.updated == original.updated, "Grouping leaves source content and timestamp intact")
    child.pinned = false
    original.chatState.continuedFrom = grandchild.id
    let cycle = tree().others
    check("Malformed links", cycle.count == chats.count && Set(cycle.map(\.id)) == Set(chats.map(\.id)),
          "Never loop, duplicate, or drop a chat")
}
