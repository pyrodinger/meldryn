import Foundation

enum BackgroundWork {
    static func canUseHaiku(_ s: Session, connected: [Provider]) -> Bool {
        s.provider == .claude && connected.contains(.claude) && s.current?.once != true &&
        s.linkedAsk == nil && s.takeoverAccess == nil && !s.deleted
    }

    static func extract(_ messages: [ChatMessage]) -> Summary? {
        guard let last = messages.last(where: { $0.author == .claude || $0.report != nil }) else { return nil }
        let report = messages.last(where: { $0.report != nil })?.report
        var seen = Set<String>()
        let done = (report?.done ?? []).map { String($0.text.prefix(180)).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let text: String
        if last.stopped { text = "The last reply was stopped." }
        else if last.error != nil { text = "The last reply didn’t finish." }
        else if let report = last.report {
            text = report.asks.first?.text ?? done.last ?? "\(report.stepsDone) of \(report.stepsTotal) steps done."
        } else {
            let reply = String(last.text.prefix(800)).trimmingCharacters(in: .whitespacesAndNewlines)
            text = reply.isEmpty ? "The last reply finished." : TeamPlan.firstSentence(reply)
        }
        return Summary(text: String(text.prefix(240)), done: Array(done.suffix(5)), at: Date(), messages: messages.count)
    }
}
