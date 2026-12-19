import Combine
import Foundation

struct FeedbackDraft: Equatable {
    enum Category: String, CaseIterable {
        case bug = "Bug", idea = "Idea", feedback = "Feedback"
    }

    var category: Category = .feedback
    var message = ""
    var email = ""
    var report: String?

    private var body: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var contact: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    var empty: Bool { body.isEmpty }
    var issue: String? {
        if body.count > 4000 { return "Use up to 4,000 characters." }
        if !contact.isEmpty && (contact.utf8.count > 254 || contact.range(of: #"\A[^\s@]+@[^\s@]+\.[^\s@]+\z"#, options: .regularExpression) == nil) {
            return "Enter a valid email or leave it blank."
        }
        return nil
    }

    var copy: String {
        [category.rawValue, body, contact.isEmpty ? nil : contact, report].compactMap { $0 }.joined(separator: "\n\n")
    }
}

/// A single completed API survey. No analytics identity, chat state or provider details.
struct FeedbackSurvey {
    private static let fields = ["Category", "Message", "Email", "Diagnostic report"]
    private let id: String
    private let questions: [String]

    init?(id: String?, questions: [String]) {
        guard let id, UUID(uuidString: id) != nil, questions.count == Self.fields.count,
              Set(questions.compactMap(UUID.init(uuidString:))).count == Self.fields.count else { return nil }
        self.id = id
        self.questions = questions
    }

    func properties(for draft: FeedbackDraft, submission: UUID) -> [String: Any]? {
        guard !draft.empty, draft.issue == nil else { return nil }
        var values: [String: Any] = [
            "$survey_id": id, "$survey_completed": true, "$survey_submission_id": submission.uuidString,
            "$survey_questions": zip(questions, Self.fields).map { ["id": $0, "question": $1] }
        ]
        let answers = [draft.category.rawValue, draft.message, draft.email, draft.report ?? ""]
        for (key, raw) in zip(questions, answers) {
            let answer = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !answer.isEmpty { values["$survey_response_" + key] = answer }
        }
        return values
    }
}

/// No local outbox. Only the open sheet retains a failed submission for manual retry.
final class FeedbackForm: ObservableObject {
    struct Request {
        let id, sender: UUID
        let properties: [String: Any]
        let created = Date()
        var batch = UUID()
        var attempt = 1

        func submit(to endpoint: PostHogEndpoint) async throws {
            let event = PostHogEndpoint.Event(name: "survey sent", id: id, at: created, properties: properties)
            let result = try await endpoint.post([event], distinctID: sender, requestID: batch,
                                                 attempt: attempt, created: created)
            try result.confirm(id)
        }
    }

    enum State { case editing, sending, submitted }
    @Published private(set) var state = State.editing
    @Published var notice = ""
    @Published var draft = FeedbackDraft() {
        didSet {
            if oldValue != draft {
                pending = nil
                if !notice.isEmpty { notice = "" }
            }
        }
    }
    private var pending: Request?

    func begin(_ survey: FeedbackSurvey?) -> Request? {
        guard state == .editing, let survey else { return nil }
        if pending == nil {
            let id = UUID()
            guard let properties = survey.properties(for: draft, submission: id) else { return nil }
            pending = Request(id: id, sender: UUID(), properties: properties)
        } else if pending?.attempt == PostHogEndpoint.maxAttempts {
            // Further user-initiated attempts keep the original event identity.
            pending?.batch = UUID()
            pending?.attempt = 1
        } else {
            pending?.attempt += 1
        }
        state = .sending
        notice = ""
        return pending
    }

    func finish(accepted: Bool) {
        guard state == .sending else { return }
        state = accepted ? .submitted : .editing
        if !accepted { notice = "Couldn’t confirm delivery. Try again or copy your feedback." }
    }
}
