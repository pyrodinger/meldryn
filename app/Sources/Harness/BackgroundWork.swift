import Foundation

enum BackgroundWork {
    static func extract(_ messages: [ChatMessage]) -> Summary? {
        guard let last = messages.last(where: {
            $0.linked != true && $0.part != true && ($0.author == .claude || $0.report != nil)
        }) else { return nil }

        // A report summarizes the work before it. Add only completed edits since then.
        var done: [String] = []
        func record(_ line: String) {
            let item = String(line.prefix(180)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !item.isEmpty && !done.contains(item) { done.append(item) }
        }
        for message in messages.suffix(30).reversed() where message.linked != true && !message.stopped && message.error == nil {
            if let report = message.report {
                for item in report.done.reversed() {
                    record(item.text)
                    if done.count == 5 { break }
                }
                break
            }
            guard message.author == .claude, let steps = message.steps else { continue }
            for step in steps.reversed() where step.kind == .edit && step.done && !step.failed {
                record(step.title)
                if done.count == 5 { break }
            }
            if done.count == 5 { break }
        }
        done.reverse()

        let text: String
        if last.stopped { text = "The last reply was stopped." }
        else if last.error != nil { text = "The last reply didn’t finish." }
        else if let report = last.report {
            text = report.asks.first?.text ?? done.last ?? "\(report.stepsDone) of \(report.stepsTotal) steps done."
        } else {
            // Models often open with an intention. Prefer the outcome after the work.
            let tail = String(last.text.suffix(1600))
            let reply = tail.contains("\n\n") ? TeamPlan.outcome(tail) : TeamPlan.firstSentence(String(last.text.prefix(800)))
            text = reply.isEmpty ? "The last reply finished." : reply
        }
        return Summary(text: String(text.prefix(240)), done: done, at: Date(), messages: messages.count)
    }
}
