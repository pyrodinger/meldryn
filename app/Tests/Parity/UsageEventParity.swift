import Foundation

@MainActor func usageEventParity() {
    let session = Session(record: SessionRecord(id: UUID(), title: "Fixture", updated: Date(), messages: [],
                                                model: "gpt-6.3-astra", effort: "medium", folder: "/tmp", unread: false))
    session.messages.append(ChatMessage(author: .notice, text: "Team joined"))
    check("usage: a join notice doesn't hide the first submission",
          UsageEvent.submission(in: session) == [.chatStarted, .messageSubmitted], "")
    session.chatState.continuedFrom = UUID()
    check("usage: a continued chat isn't a new conversation",
          UsageEvent.submission(in: session) == [.messageSubmitted], "")
    session.chatState.continuedFrom = nil
    session.queued.append(QueuedMessage(text: "Fixture", fromComposer: true))
    check("usage: a second queued submission doesn't start another chat",
          UsageEvent.submission(in: session) == [.messageSubmitted], "")
    let serialized = try? JSONEncoder().encode(session.queued[0])
    let restored = serialized.flatMap { try? JSONDecoder().decode(QueuedMessage.self, from: $0) }
    let previous = try? JSONDecoder().decode(QueuedMessage.self, from: Data(#"{"text":"Fixture"}"#.utf8))
    check("usage: queued invitations keep their origin and old queues still load",
          restored?.fromComposer == true && previous?.text == "Fixture" && previous?.fromComposer == nil, "")
    session.queued.removeAll()
    session.messages.append(ChatMessage(author: .you, text: "Fixture"))
    check("usage: later messages only count the submission",
          UsageEvent.submission(in: session) == [.messageSubmitted], "")
    session.deleted = true
    check("usage: deleted chats don't count submissions", UsageEvent.submission(in: session).isEmpty, "")

    let fixture = Review(reviewer: "gpt-6.3-astra", request: "", files: [], diff: "fixture", checks: [])
    let clean = #"{"summary":"No findings","findings":[]}"#
    var review = fixture
    check("usage: an explicit empty findings list is a completed review",
          AppModel.completeReview(&review, text: clean, error: nil) == "done" &&
          review.state == .done && review.summary == "No findings", "")
    review = fixture
    check("usage: a malformed review is a failure even after a clean exit",
          AppModel.completeReview(&review, text: "{}", error: nil) == "failed" && review.state == .failed, "")
    review = fixture
    check("usage: an empty review isn't a success",
          AppModel.completeReview(&review, text: "", error: nil) == "empty" && review.state == .failed, "")
    review = fixture
    check("usage: startup errors yield only the known trouble category",
          AppModel.completeReview(&review, text: "", error: "network offline PRIVATE") == "network" && review.state == .failed, "")
    review = fixture
    review.state = .failed
    review.error = "Stopped"
    check("usage: late review data can't undo a stop",
          AppModel.completeReview(&review, text: clean, error: nil) == "stopped" && review.error == "Stopped", "")
}
