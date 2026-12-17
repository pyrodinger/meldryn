import Foundation

/// Historical excerpts for the next chat. Each list runs oldest to newest.
/// A subsequent handoff merges fields, so there is only ever one brief.
struct ContinuationBrief: Codable {
    private var originalGoal = ""
    private var teamGoal: String?
    private var userConstraints: [String] = []
    private var recentUserMessages: [String] = []
    private var reportedDecisions: [String] = []
    private var files: [String] = []
    private var reportedDone: [String] = []
    private var earlierOverview: String?
    private var lastReply: String?
    private var openQuestions: [String] = []

    static func read(_ s: Session) -> Self? {
        guard let data = s.chatState.handoff else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(data.utf8))
    }

    var goal: String { teamGoal ?? originalGoal }

    struct RecapLine: Equatable, Identifiable {
        let label: String
        let text: String
        var id: String { label }
    }

    /// A snapshot of where the previous chat ended, independent of its later replies.
    var recap: [RecapLine] {
        var rows: [RecapLine] = []
        func add(_ label: String, _ value: String?) {
            guard let value, !value.isEmpty, !rows.contains(where: { $0.text == value }) else { return }
            rows.append(RecapLine(label: label, text: value))
        }
        add("Goal", goal)
        add("Decision", reportedDecisions.last)
        add("Progress", lastReply?.isEmpty == false ? lastReply : reportedDone.last ?? earlierOverview)
        add("Open", openQuestions.last)
        return rows
    }

    static func make(_ s: Session) -> String {
        var brief = read(s) ?? Self()
        let plan = s.plan
        if let summary = s.summary {
            brief.earlierOverview = excerpt(summary.text, 320)
            for item in summary.done { keep(item, in: &brief.reportedDone) }
        }
        for message in s.messages where message.linked != true && message.checkIn == nil {
            if let report = message.report {
                for item in report.decided { keep(item.text, in: &brief.reportedDecisions) }
                for item in report.done { keep(item.text, in: &brief.reportedDone) }
                brief.openQuestions = []
                for item in report.asks { keep(item.text, in: &brief.openQuestions, count: 3) }
                continue
            }
            guard message.author != .notice else { continue }
            for path in message.files ?? [] { keep(path, in: &brief.files, count: 6) }
            for step in message.steps ?? [] where step.kind == .edit && step.done && !step.failed {
                keep(step.detail ?? step.title, in: &brief.files, count: 6)
            }
            if message.author == .claude, !message.stopped, message.error == nil {
                for line in message.text.split(separator: "\n") {
                    let start = line.prefix(50).lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
                    if ["decision:", "decided:", "we decided ", "we chose ", "we agreed ", "you chose "].contains(where: start.hasPrefix) {
                        keep(String(line), in: &brief.reportedDecisions)
                    }
                }
            }
            if message.author == .you {
                let text = message.id == s.messages.first?.id
                    ? LongChat.visibleSummary(message.text, parent: s.chatState.continuedFrom) : message.text
                if brief.originalGoal.isEmpty { brief.originalGoal = excerpt(text, 480) }
                else { keep(text, in: &brief.recentUserMessages, count: 3, bytes: 300) }
                for line in text.split(separator: "\n") where isConstraint(line) {
                    keep(constraintExcerpt(line), in: &brief.userConstraints, count: 5, bytes: 200)
                }
                brief.openQuestions = []
            }
        }
        if brief.originalGoal.isEmpty { brief.originalGoal = excerpt(plan?.goal ?? s.title, 480) }
        if let plan {
            brief.teamGoal = plan.phase == .dropped ? nil : excerpt(plan.goal, 320)
            for step in plan.steps where step.state == .done {
                for item in step.decided ?? [] { keep(item, in: &brief.reportedDecisions) }
                keep(step.done ?? step.text, in: &brief.reportedDone)
            }
            if plan.phase == .dropped { brief.openQuestions = [] }
        }
        if let last = s.messages.last(where: { ($0.author == .claude || $0.report != nil) && $0.linked != true }) {
            if last.report != nil { brief.lastReply = nil }
            else if last.stopped { brief.lastReply = "Stopped before completion." }
            else if last.error != nil { brief.lastReply = "Failed before completion." }
            else { brief.lastReply = excerpt(last.text, 720) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(brief) else { return "" }
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: #"\u003c"#)
    }

    private static func isConstraint(_ line: Substring) -> Bool {
        let words = " " + line.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        return [" don't ", " never ", " do not ", " must ", " only ", " always ", " ask me ", " keep ",
                " instead ", " decided ", " use ", " prefer ", " avoid ", " without "].contains { words.contains($0) }
    }

    /// Keep the restriction itself when it falls between the two ends of a long request.
    private static func constraintExcerpt(_ line: Substring) -> String {
        let text = String(line)
        guard text.utf8.count > 200,
              let rule = text.range(of: #"(?i)\b(don['’]t|never|do not|must|ask me|avoid|only|without)\b"#,
                                    options: .regularExpression) else { return text }
        let before = text[..<rule.lowerBound].utf8
        let after = text[rule.lowerBound...].utf8
        let incomplete = CharacterSet(charactersIn: "\u{fffd}")
        let context = String(decoding: before.suffix(36), as: UTF8.self).trimmingCharacters(in: incomplete)
        let instruction = String(decoding: after.prefix(156), as: UTF8.self).trimmingCharacters(in: incomplete)
        return (before.count > 36 ? "… " : "") + context + instruction + (after.count > 156 ? " …" : "")
    }

    private static func keep(_ text: String, in list: inout [String], count: Int = 5, bytes: Int = 144) {
        let value = excerpt(text, bytes)
        guard !value.isEmpty else { return }
        list.removeAll { $0 == value }
        list.append(value)
        if list.count > count { list.removeFirst() }
    }

    /// Keep both ends. A correction, condition or unfinished task often comes last.
    private static func excerpt(_ text: String, _ bytes: Int) -> String {
        let value: String
        if text.utf8.count > bytes {
            let edge = (bytes - 5) / 2
            let incomplete = CharacterSet(charactersIn: "\u{fffd}")
            let first = String(decoding: text.utf8.prefix(edge), as: UTF8.self).trimmingCharacters(in: incomplete)
            let last = String(decoding: text.utf8.suffix(edge), as: UTF8.self).trimmingCharacters(in: incomplete)
            value = first + " … " + last
        } else { value = text }
        return value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
