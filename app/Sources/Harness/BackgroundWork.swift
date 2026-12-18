import Foundation

enum BackgroundWork {
    static func refresh(_ session: Session, restoring: Bool = false) {
        let messages = session.messages
        if !session.titled, session.chatState.continuedFrom == nil,
           let first = messages.first(where: isRequest),
           ["", "New session", "New chat", AppModel.title(from: first.text)].contains(session.title) {
            let intent = objective(first.text)
            if !intent.isEmpty { session.title = AppModel.title(from: intent) }
        }
        if restoring, let old = session.summary, old.messages == messages.count,
           old.text.count > 4, !old.text.hasSuffix("…"), prose(old.text) == old.text, number(old.text) == nil,
           messages.last?.stopped != true, messages.last?.error == nil { return }
        session.summary = extract(messages)
    }

    private static func isRequest(_ message: ChatMessage) -> Bool {
        message.author == .you && message.linked != true && message.checkIn == nil && !message.text.isEmpty
    }

    static func extract(_ messages: [ChatMessage]) -> Summary? {
        guard let index = messages.lastIndex(where: {
            $0.linked != true && $0.part != true && ($0.author == .claude || $0.report != nil || $0.pass != nil)
        }) else { return nil }
        let last = messages[index]

        // A report summarizes the work before it. Add only completed edits since then.
        var done: [String] = []
        func record(_ line: String) {
            let item = prose(line)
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

        let history = messages[..<index]
        let prompt = objective(history.last(where: isRequest)?.text ?? "")
        let goal = objective(history.first(where: isRequest)?.text ?? "")
        let text: String
        if last.stopped { text = "The last reply was stopped." }
        else if last.error != nil { text = "The last reply didn’t finish." }
        else if let report = last.report {
            text = report.asks.map { prose($0.text) }.first { !$0.isEmpty } ?? done.last ?? "\(report.stepsDone) of \(report.stepsTotal) steps done."
        } else if let pass = last.pass {
            text = "Delegated to \(ModelChoice.short(pass.to)) · \(prose(pass.step))"
        } else if last.planned == true {
            text = "Plan awaiting approval."
        } else {
            text = outcome(last.text, prompt: prompt, history: history)
        }
        let context = goal.count >= 5 && goal != prompt && !text.localizedCaseInsensitiveContains(goal) ? goal + " · " : ""
        // The outcome matters most. The goal goes in front of it only when both fit.
        return Summary(text: (context + text).count <= 240 ? context + text : text, done: done, at: Date(), messages: messages.count)
    }

    private static func objective(_ text: String) -> String {
        let request = String(text.prefix(600))
            .replacingOccurrences(of: #"(?i)^\s*(?:@\S+\s+)*(?:no tools[.,:]\s*)?(?:reply (?:with )?only (?:with )?(?:the )?(?:result of )?)?"#,
                                  with: "", options: .regularExpression)
        return Sentences.fit(prose(request), 85)
    }

    private static func prose(_ text: String) -> String {
        let line = text.prefix(600).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let clean = line.trimmingCharacters(in: .whitespaces)
        guard !["{", "[", "|", "~~~", "\u{60}\u{60}\u{60}"].contains(where: clean.hasPrefix) else { return "" }
        let result = clean.replacingOccurrences(of: #"^(?:[#>\s•*-]+|\d+[.)]\s+)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\u{60}", with: "")
            .replacingOccurrences(of: #"!\[.*?\]\(.*?\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return Sentences.fit(result, 180)
    }

    private static func outcome(_ raw: String, prompt: String, history: ArraySlice<ChatMessage>) -> String {
        let body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let topic = prompt.isEmpty ? "" : " · " + prompt
        guard !body.isEmpty else { return "No written answer yet." + topic }
        let lines = body.split(whereSeparator: \.isNewline)
        if let first = lines.firstIndex(where: { $0.hasPrefix("\u{60}\u{60}\u{60}") || $0.hasPrefix("~~~") }) {
            let block = lines.suffix(from: first + 1).prefix { !$0.hasPrefix(lines[first].prefix(3)) }
            if let finding = structured(block.joined(separator: "\n")) { return finding }
            if first == 0 {
                return lines[first].lowercased().contains("json") ? "Returned structured output." + topic : "Provided a code sample." + topic
            }
        }
        if body.hasPrefix("{") || body.hasPrefix("[") {
            return structured(body) ?? "Returned structured output." + topic
        }
        if let value = number(body) {
            let prior = history.last { $0.author == .claude && $0.linked != true && $0.part != true && $0.error == nil && !$0.stopped }
            if let previous = prior.flatMap({ priorResult($0.text) }),
               let digits = prompt.range(of: #"(?i)(?<=\badd )-?\d+(?:\.\d+)?\b"#, options: .regularExpression),
               let amount = Decimal(string: String(prompt[digits])), previous + amount == value {
                return "Added \(amount) to the previous result of \(previous), producing \(value)."
            }
            let clean = prompt.trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
            return clean.isEmpty ? "The result was \(value)." : "\(clean) · Result \(value)"
        }
        if let list = listSummary(lines, prompt: prompt) { return list }
        if let separator = lines.firstIndex(where: { $0.contains("|") && $0.contains("---") && $0.allSatisfy { "|:- ".contains($0) } }) {
            let rows = lines.dropFirst(separator + 1).prefix { $0.contains("|") }.count
            return "Returned a table with \(rows) \(rows == 1 ? "row" : "rows")." + topic
        }
        let paragraphs = ChatExport.withoutCode(String(body.prefix(32_000))).components(separatedBy: "\n\n")
        let written = paragraphs.reversed().lazy.map(prose).filter { !$0.isEmpty }
        // "To try it:" only introduces the code or list below it. The outcome is the paragraph before.
        let line = written.first { !$0.hasSuffix(":") && !$0.hasSuffix("：") } ?? written.first ?? ""
        if line.isEmpty { return "No clear written result." + topic }
        if line.count <= 4 || number(line) != nil || (prompt.count >= 5 && !line.contains(where: \.isWhitespace)) {
            return "Reply · \(line)" + topic
        }
        return TeamPlan.firstSentence(line)
    }

    private static func priorResult(_ text: String) -> Decimal? {
        if let value = number(text) { return value }
        let parts = text.split(separator: "=", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count < 80,
              parts[0].allSatisfy({ $0.isNumber || $0.isWhitespace || "+-*/×÷().".contains($0) }) else { return nil }
        return number(String(parts[1]))
    }

    private static func number(_ text: String) -> Decimal? {
        guard text.utf8.count < 80 else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "*\u{60}")))
        guard value.range(of: #"^-?\d+(?:\.\d+)?\.?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func listSummary(_ lines: [Substring], prompt: String) -> String? {
        var count = 0
        var sequential = true
        for line in lines {
            let item = line.drop(while: { $0.isWhitespace || $0 == "*" })
            let digits = item.prefix(while: \.isNumber)
            let rest = item.dropFirst(digits.count)
            guard !digits.isEmpty, rest.first == "." || rest.first == ")",
                  rest.dropFirst().first?.isWhitespace == true,
                  rest.dropFirst().contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            count += 1
            if Int(digits) != count { sequential = false }
        }
        guard count > 0 else { return nil }
        guard sequential else { return "Found \(count) list entries with irregular numbering." }
        if let amount = prompt.range(of: #"\b\d{1,6}\b(?=\s+\p{L})"#, options: .regularExpression),
           let target = Int(prompt[amount]), target > 0 {
            let subject = prompt[amount.upperBound...].prefix { !".,!?;:\n".contains($0) }.trimmingCharacters(in: .whitespaces)
            if !subject.isEmpty {
                let total = count < target ? "\(count) of \(target)" : String(count)
                return "Generated \(total) \(subject)."
            }
        }
        return "Listed \(count) \(count == 1 ? "item" : "items")." + (prompt.isEmpty ? "" : " · " + prompt)
    }

    private static func structured(_ json: String) -> String? {
        guard json.utf8.count <= 100_000, let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { return nil }
        func field(_ object: Any, keys: [String]) -> String? {
            if let rows = object as? [Any], let first = rows.first { return field(first, keys: keys) }
            guard let dict = object as? [String: Any] else { return nil }
            for key in keys {
                if let text = dict[key] as? String {
                    let value = prose(text)
                    if !value.isEmpty, number(value) == nil { return value }
                }
            }
            for key in ["findings", "issues", "review", "result"] {
                if let nested = dict[key], let value = field(nested, keys: keys) { return value }
            }
            return nil
        }
        let finding = field(object, keys: ["finding", "issue", "problem", "bug", "summary", "description", "title", "message", "verdict", "reason", "why"])
        let advice = field(object, keys: ["recommendation", "suggestion", "fix", "proposed_fix", "recommended_fix", "proposedFix", "recommendedFix"])
        let parts = [finding, advice.map { "Suggested fix · " + $0 }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Whole sentences, in any script, without a model.
enum Sentences {
    private static let abbreviation =
        #"(?:^|[\s(])(?:e\.g|i\.e|etc|vs|cf|approx|fig|dr|mr|mrs|ms|prof|\p{L})\.\s*$|^\s*\d+[.)]\s*$"#

    static func split(_ text: String) -> [String] {
        var out: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { piece, _, _, _ in
            guard let piece else { return }
            if let last = out.last, last.range(of: abbreviation, options: [.regularExpression, .caseInsensitive]) != nil {
                out[out.count - 1] += piece
            } else { out.append(piece) }
        }
        return out
    }

    /// As many whole sentences as fit. A first sentence over the limit still ends whole up to 300 characters.
    /// Past that it stops after a word and says so with "…".
    static func fit(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        var out = ""
        for sentence in split(text) {
            let next = out + sentence
            if next.trimmingCharacters(in: .whitespaces).count > limit { if out.isEmpty { out = sentence }; break }
            out = next
        }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard out.count > 300 else { return out }
        let head = out.prefix(299)
        let space = head.lastIndex(where: \.isWhitespace) ?? head.startIndex
        let cut = head.distance(from: head.startIndex, to: space) > 150 ? head[..<space] : head
        return cut.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "…"
    }
}
