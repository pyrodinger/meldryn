/// Only product actions belong here. A model attempt is measured separately by Meter.
enum UsageEvent: String, CaseIterable, Codable {
    case activeDay = "active_day"
    case firstSeen = "first_seen"
    case setupStarted = "setup_started"
    case setupCompleted = "setup_completed"
    case providerConnected = "provider_connected"
    case versionAdopted = "version_adopted"
    case firstSuccess = "first_success"
    case chatStarted = "chat_started"
    case messageSubmitted = "message_submitted"
    case modelInvited = "model_invited"
    case guestInvited = "guest_invited"
    case delegationRequested = "delegation_requested"
    case delegationReturned = "delegation_returned"
    case planStarted = "plan_started"
    case planCompleted = "plan_completed"
    case parallelStepStarted = "parallel_step_started"
    case reviewStarted = "review_started"
    case chatContinued = "chat_continued"
    case updateStarted = "update_started"
    case updateReady = "update_ready"
    case updateFailed = "update_failed"

    /// Only called at the composer. Sending a queued message, retrying, and
    /// scheduled prompts all share AppModel.send but aren't new submissions.
    static func submission(in session: Session) -> [UsageEvent] {
        guard !session.deleted else { return [] }
        let fresh = session.chatState.continuedFrom == nil && session.chatState.editedFrom == nil &&
            session.queued.isEmpty && !session.isWorking &&
            session.messages.allSatisfy { $0.author == .notice }
        return fresh ? [.chatStarted, .messageSubmitted] : [.messageSubmitted]
    }
}
