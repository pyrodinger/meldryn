import Foundation

/// Used only by the isolated preview. Respond through the real turn lifecycle.
final class ContinuationEngine: ModelEngine {
    static let priorProgress = "The total is next to Pay and contrast passes in both themes. Keyboard order still needs checking."
    weak var session: Session?
    var sessionId: String? = UUID().uuidString
    var model: String
    var effort: String
    var access: Access
    var folder: URL
    var recap: (() -> String)?
    var chatId: UUID?
    private(set) var sends = 0
    private(set) var receivedContext = false

    init(_ s: Session) {
        session = s
        model = s.model
        effort = s.effort
        access = s.turnAccess
        folder = s.folder
    }

    func send(_ text: String, attachments: [URL]) throws {
        guard let s = session else { return }
        sends += 1
        if let source = s.chatState.continuedFrom {
            receivedContext = text.contains(source.uuidString) && text.contains("simplify the checkout") &&
                text.contains("keyboard order") && text.contains(LongChat.resumeInstruction) && attachments.isEmpty
        }
        let reply = receivedContext
            ? "I checked the keyboard order. Tab moves from the total to Pay, then Help."
            : "This local preview uses sample replies."
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak s] in
            guard let self, let s, s.engine === self, !s.deleted, s.isWorking else { return }
            if !s.stopping { s.live = reply }
            AppModel.shared.finish(s, error: nil, stopped: s.stopping)
        }
    }

    func stop() {}
    func prewarm() {}
    func shutdown() {}
    func rewind(to mark: String?) {}
    func answer(_ a: Approval, allow: Bool, note: String?) {}
    func answer(_ q: Question, answers: [String: String]) {}
    func answer(_ plan: PlanRequest, approve: Bool, then mode: Access?, note: String?) {}
}
