import AppKit
import SwiftUI

/// Something a reviewer found, at a file and line.
struct Finding: Codable, Identifiable, Equatable {
    var id = UUID()
    var severity: String        // high, medium, low
    var file: String
    var line: Int?
    var title: String
    var detail: String
    var picked = true
    var ref: String { line.map { "\(file):\($0)" } ?? file }
}

/// A read-only review of a frozen copy of the chat's changes.
struct Review: Codable, Identifiable, Equatable {
    enum State: String, Codable { case running, done, failed }
    var id = UUID()
    var at = Date()
    var reviewer: String        // model id
    var request: String         // what you asked for
    var files: [String]
    var diff: String            // the change, frozen when the review started
    var checks: [String]        // commands that ran, and how they ended
    var state: State = .running
    var activity: String?
    var error: String?
    var summary: String?
    var findings: [Finding] = []
    var sentAt: Date?
}

// MARK: The frozen copy

enum ReviewInput {
    /// What you asked for, which files changed, and the checks that ran: from the first request that led to edits.
    /// `changed`: what git shows as changed, since models also edit with shell commands, not only edit tools.
    static func gather(_ s: Session, changed: [String] = []) -> (request: String, files: [String], checks: [String])? {
        let base = s.folder.path + "/"
        // A changed file a command in this chat names (by path or name) was most likely changed by that command.
        func named(_ path: String, in st: Step) -> Bool {
            guard st.kind == .command, let cmd = st.detail else { return false }
            let rel = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
            return cmd.contains(rel) || cmd.contains((path as NSString).lastPathComponent)
        }
        var files: [String] = []
        var edited: [Int] = []
        for i in s.messages.indices where s.messages[i].author == .claude {
            var touched = false
            for st in s.messages[i].steps ?? [] where !st.failed {
                if st.kind == .edit, let p = st.detail, !p.isEmpty {
                    touched = true
                    if !files.contains(p) { files.append(p) }
                }
                for p in changed where named(p, in: st) {
                    touched = true
                    if !files.contains(p) { files.append(p) }
                }
            }
            if touched { edited.append(i) }
        }
        // Nothing in the chat points at a file, but git shows changes: review all of them.
        if edited.isEmpty, !changed.isEmpty, let last = s.messages.lastIndex(where: { $0.author == .claude }) {
            edited = [last]; files = changed
        }
        guard let first = edited.first, let last = edited.last else { return nil }
        let start = s.messages[..<first].lastIndex { $0.author == .you } ?? 0
        var asks = s.messages[start...last].filter { $0.author == .you }.map(\.forModel)
        if start == 0, s.messages[start].author != .you, let goal = ContinuationBrief.read(s)?.goal {
            asks.insert(goal, at: 0)
        }
        let checks = s.messages[start...].flatMap { $0.steps ?? [] }.filter { $0.kind == .command && $0.done }.map { st -> String in
            let cmd = st.detail ?? st.title
            let out = (st.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = out.count > 600 ? "…" + out.suffix(600) : out
            return "$ \(cmd)\n→ \(st.failed ? "failed" : "finished")" + (tail.isEmpty ? "" : "\n" + tail)
        }
        return (asks.joined(separator: "\n\n"), files, checks)
    }

    /// The change itself: git's diff of those files (new files too), else the chat's own edit diffs.
    static func diff(files: [String], in folder: URL, chat: Session? = nil) -> String {
        var parts: [String] = []
        let isGit = run(["rev-parse", "--is-inside-work-tree"], in: folder)?.hasPrefix("true") == true
        for f in files {
            if isGit {
                let tracked = run(["ls-files", "--error-unmatch", "--", f], in: folder) != nil
                var d: String?
                if tracked {
                    d = run(["diff", "HEAD", "--no-color", "-U3", "--", f], in: folder, any: true)
                } else if FileManager.default.fileExists(atPath: f) {
                    d = run(["diff", "--no-color", "--no-index", "--", "/dev/null", f], in: folder, any: true)
                }
                if let d, !d.isEmpty { parts.append(d) }
            } else if let chat {
                var diffs: [String] = []
                for m in chat.messages {
                    for st in m.steps ?? [] where st.kind == .edit && st.detail == f { if let d = st.diff { diffs.append(d) } }
                }
                if !diffs.isEmpty { parts.append("--- \(f)\n" + diffs.joined(separator: "\n…\n")) }
            }
        }
        return parts.joined(separator: "\n")
    }

    static func run(_ args: [String], in folder: URL, any: Bool = false) -> String? {
        guard let (status, data) = Git.spawn(["/usr/bin/git", "-C", folder.path] + args, env: [:]), status == 0 || any else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: Running it

/// What a running review collects.
private final class ReviewRun {
    let meter = Meter(ready: false)
    var tokens: TokenUse?
    var text = ""
    var finished = false
    weak var engine: CodexEngine?
}

extension AppModel {
    /// Freezes the current changes and asks Codex to review them, read-only.
    func startReview(_ s: Session) {
        guard !s.reviews.contains(where: { $0.state == .running }) else { return }
        let folder = s.folder, first = s.checkpoints.first, root = s.gitRoot
        DispatchQueue.global(qos: .userInitiated).async {
            // Since the chat's first checkpoint when there is one, so your own earlier uncommitted work stays out.
            let changed = ChangesView.changedSinceStart(first, root: root) ?? ChangesView.status(of: folder).entries.map(\.path)
            DispatchQueue.main.async { [weak self] in
                guard let self, !s.deleted, let g = ReviewInput.gather(s, changed: changed) else { return }
                let id = UUID()
                s.reviews.append(Review(id: id, reviewer: ModelChoice.everyday(.openai), request: g.request, files: g.files, diff: "", checks: g.checks, activity: "Freezing the change"))
                DispatchQueue.global(qos: .userInitiated).async {
                    let diff = ReviewInput.diff(files: g.files, in: folder, chat: s)
                    DispatchQueue.main.async {
                        guard let i = s.reviews.firstIndex(where: { $0.id == id }) else { return }
                        s.reviews[i].diff = diff
                        self.runReview(id, in: s)
                    }
                }
            }
        }
    }

    /// Runs (or re-runs) a review on its frozen copy.
    func runReview(_ id: UUID, in s: Session) {
        guard !s.deleted, reviewers[id] == nil, let i = s.reviews.firstIndex(where: { $0.id == id }) else { return }
        let r = s.reviews[i]
        guard !r.diff.isEmpty else {
            s.reviews[i].state = .failed; s.reviews[i].error = "There's no change to review: the files match the last commit."
            save(s); return
        }
        s.reviews[i].state = .running; s.reviews[i].error = nil; s.reviews[i].activity = "Starting Codex"; s.reviews[i].at = Date()
        let run = ReviewRun()
        run.meter.receipt.provider = Provider.openai.rawValue
        run.meter.receipt.retry = r.state != .running
        if r.state == .running { Telemetry.record(.reviewStarted, providers: [.openai]) }
        let efforts = ModelChoice.efforts(for: r.reviewer).map(\.0)
        let e = CodexEngine(sessionId: nil, model: r.reviewer, effort: efforts.contains("high") ? "high" : (efforts.first ?? "medium"), folder: s.folder) { [weak self, weak s] events in
            guard let self, let s, !s.deleted else { return }
            run.meter.saw(events)
            for ev in events where !self.correctedUsage(ev, in: s) && !run.finished {
                switch ev {
                case let .text(t): run.text += t
                case let .activity(a): self.updateReview(id, in: s) { $0.activity = a }
                case let .step(st): self.updateReview(id, in: s) { $0.activity = st.title }
                // Read-only: anything that would change something is refused.
                case let .approval(a): run.engine?.answer(a, allow: false, note: "This is a read-only review. Don't change anything; report it as a finding.")
                case let .question(q): run.engine?.answer(q, answers: [:])
                case let .plan(p): run.engine?.answer(p, approve: false, then: nil, note: "Review only.")
                case let .turnTokens(t): run.tokens = run.tokens.map { $0 + t } ?? t
                case let .turnDone(error):
                    self.finishReview(run, id: id, in: s, error: error)
                    run.engine?.shutdown(); self.reviewers[id] = nil
                case .exited:
                    self.finishReview(run, id: id, in: s, error: "Codex stopped before it finished.")
                    self.reviewers[id] = nil
                default: break
                }
            }
        }
        e.readOnly = true
        e.access = .plan
        run.engine = e
        reviewers[id] = e
        run.meter.dispatch = Date()
        do { try e.send(Self.reviewPrompt(r), attachments: []); run.meter.handed = Date() }
        catch {
            finishReview(run, id: id, in: s, error: error.localizedDescription)
            e.shutdown()
            reviewers[id] = nil
            return
        }
        save(s)
    }

    func stopReview(_ id: UUID, in s: Session) {
        guard let engine = reviewers[id] else { return }
        // Let exec return any final usage before releasing the engine.
        updateReview(id, in: s) { $0.state = .failed; $0.error = "You stopped the review."; $0.activity = nil }
        engine.stop()
        save(s)
    }

    private func updateReview(_ id: UUID, in s: Session, _ change: (inout Review) -> Void) {
        guard let i = s.reviews.firstIndex(where: { $0.id == id }) else { return }
        change(&s.reviews[i])
    }

    private func finishReview(_ run: ReviewRun, id: UUID, in s: Session, error: String?) {
        guard !run.finished, let engine = run.engine else { return }
        run.finished = true
        var outcome = "failed"
        updateReview(id, in: s) { outcome = Self.completeReview(&$0, text: run.text, error: error) }
        var msg = ChatMessage(author: .claude, text: "", speaker: engine.model, role: "Reviewer")
        msg.stopped = outcome == "stopped"
        msg.receipt = run.meter.receipt
        msg.tokens = run.tokens
        s.retainUsage(msg)
        Readings.add(run.meter.reading(s, msg, outcome: outcome, model: engine.model, effort: engine.effort))
        save(s)
    }

    /// A successful subprocess exit alone doesn't mean we received a usable review.
    static func completeReview(_ r: inout Review, text: String, error: String?) -> String {
        guard r.state == .running else { return "stopped" } // stopReview already set the message
        r.activity = nil
        if error == nil, let parsed = findings(in: text) {
            r.state = .done; r.summary = parsed.0; r.findings = parsed.1; r.error = nil
            return "done"
        }
        r.state = .failed
        r.error = error ?? (text.isEmpty ? "Codex didn't answer." : "Codex answered, but not with findings Meldryn could read.")
        if let error { return "\(Trouble.of(error))" }
        return text.isEmpty ? "empty" : "failed"
    }

    static func reviewPrompt(_ r: Review) -> String {
        """
        Review a code change another model (Claude) just made in this folder. This is a read-only review: don't edit, \
        create or delete files and don't run commands that change anything. You may read files for context.

        What the user asked for:
        \(r.request)

        Checks that ran after the change:
        \(r.checks.isEmpty ? "None were run." : r.checks.joined(separator: "\n\n"))

        The change, frozen when this review started (review exactly this):
        ```diff
        \(r.diff.count > 120_000 ? String(r.diff.prefix(120_000)) + "\n… (cut)" : r.diff)
        ```

        First read each changed file in full, not just the diff: the change has to fit the rest of the file and its \
        callers (comments, stated rules, conventions, other code that relies on it). Then look for real problems: bugs, \
        regressions, rules or requirements the change breaks (even if the user asked for that exact code, say so), \
        unsafe edge cases, checks that should have been run. Skip style preferences. Each finding needs the file (relative to this \
        folder) and the line in the changed version. Reply with only this block:
        ```findings
        {"summary": "one sentence", "findings": [{"severity": "high|medium|low", "file": "src/a.ts", "line": 18, "title": "short", "detail": "what is wrong and why it matters"}]}
        ```
        If nothing is wrong, give an empty findings list.
        """
    }

    /// Reads the findings block (or any JSON object) out of the reply.
    static func findings(in text: String) -> (String?, [Finding])? {
        var body = text
        if let r = text.range(of: #"```(?:findings|json)\s*\n([\s\S]*?)```"#, options: .regularExpression) {
            body = String(text[r]).components(separatedBy: "\n").dropFirst().dropLast().joined(separator: "\n")
        } else if let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b {
            body = String(text[a...b])
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
              let entries = obj["findings"] as? [[String: Any]] else { return nil }
        let list = entries.map { f -> Finding in
            let line = (f["line"] as? Int) ?? (f["line"] as? String).flatMap { Int($0.split(separator: "-").first ?? "") }
            let sev = (f["severity"] as? String ?? "medium").lowercased()
            return Finding(severity: sev, file: f["file"] as? String ?? "", line: line, title: f["title"] as? String ?? "", detail: f["detail"] as? String ?? "",
                           picked: sev != "low")
        }
        return (obj["summary"] as? String, list)
    }

    /// Sends the findings you picked to the model you're working with, as one message.
    func sendFindings(_ id: UUID, in s: Session) {
        guard let i = s.reviews.firstIndex(where: { $0.id == id }) else { return }
        let picked = s.reviews[i].findings.filter(\.picked)
        guard !picked.isEmpty else { return }
        let list = picked.enumerated().map { n, f in
            "\(n + 1). [\(f.severity.capitalized)] `\(f.ref)` — \(f.title)\n   \(f.detail)"
        }.joined(separator: "\n")
        let text = """
        Codex reviewed your change (read-only, on a frozen copy from \(s.reviews[i].at.formatted(date: .omitted, time: .shortened))). \
        Please fix \(picked.count == 1 ? "this finding" : "these findings"), then tell me what you changed:

        \(list)
        """
        s.reviews[i].sentAt = Date()
        send(text, in: s)
        save(s)
    }
}

// MARK: In the Changes panel

struct ReviewBlock: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let review: Review
    let outdated: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Avatar(provider: .openai, size: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Codex review").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    Text(meta).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if review.state == .done && !review.findings.isEmpty { CountBadge(count: review.findings.count) }
                HStack(spacing: 4) { Image(systemName: "lock").font(.system(size: 10)); Text("Read-only").font(Fonts.small) }
                    .foregroundStyle(Palette.text3).help("Codex can read the folder but not change it.")
            }
            .padding(.leading, 12).padding(.trailing, 12).frame(height: 56)
            Rectangle().fill(Palette.border).frame(height: 1)
            if outdated && review.state == .done {
                banner(icon: "exclamationmark.triangle", color: Palette.amber, title: "Outdated",
                       text: "The code changed after this review. Its findings may not apply.", button: "Review again") { model.startReview(session) }
            }
            switch review.state {
            case .running:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(review.activity ?? "Reviewing").font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                    Spacer()
                    QuietButton(icon: "stop.fill", label: "Stop", color: Palette.text) { model.stopReview(review.id, in: session) }
                }
                .padding(.horizontal, 12).frame(height: 48)
            case .failed:
                banner(icon: "exclamationmark.triangle", color: Palette.red, title: "Review didn’t finish",
                       text: (review.error ?? "Something went wrong.") + " Your code wasn’t touched.", button: "Retry review") { model.runReview(review.id, in: session) }
            case .done:
                if let sum = review.summary, !sum.isEmpty {
                    Text(sum).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.top, 12)
                }
                if review.findings.isEmpty {
                    Text("No problems found.").font(Fonts.small).foregroundStyle(Palette.text).padding(12)
                } else {
                    ForEach(review.findings) { f in findingRow(f) }
                    Rectangle().fill(Palette.border).frame(height: 1)
                    HStack(spacing: 8) {
                        let n = review.findings.filter(\.picked).count
                        Text(review.sentAt.map { "Sent \($0.formatted(date: .omitted, time: .shortened))" } ?? (n == 0 ? "Pick what to send" : "\(n) selected"))
                            .font(Fonts.small).foregroundStyle(Palette.text2)
                        Spacer()
                        PrimaryButton(label: "Send to \(session.isCollab ? "Lead" : session.who)", icon: "arrow.right") {
                            model.sendFindings(review.id, in: session)
                        }
                        .disabled(n == 0).opacity(n == 0 ? 0.5 : 1)
                    }
                    .padding(.leading, 12).padding(.trailing, 8).frame(height: 48)
                }
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }

    private var meta: String {
        let files = review.files.count == 1 ? "1 file" : "\(review.files.count) files"
        let checks = review.checks.isEmpty ? "no checks ran" : review.checks.count == 1 ? "1 check ran" : "\(review.checks.count) checks ran"
        return [files, checks, review.at.formatted(date: .omitted, time: .shortened)].joined(separator: " · ")
    }

    private func findingRow(_ f: Finding) -> some View {
        let sev: Color = f.severity == "high" ? Palette.red : f.severity == "medium" ? Palette.amber : Palette.text2
        return HStack(alignment: .top, spacing: 12) {
            Button {
                guard let i = session.reviews.firstIndex(where: { $0.id == review.id }), let j = session.reviews[i].findings.firstIndex(where: { $0.id == f.id }) else { return }
                session.reviews[i].findings[j].picked.toggle()
            } label: {
                Image(systemName: f.picked ? "checkmark.square.fill" : "square").font(.system(size: 16))
                    .foregroundStyle(f.picked ? Palette.accent : Palette.text3)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(f.severity.capitalized).font(Fonts.smallStrong).foregroundStyle(sev).fixedSize()
                    Button { PathLink.open(PathLink.url(f.ref), in: session.folder) } label: {
                        Text(f.ref).font(Fonts.mono).foregroundStyle(Palette.accent).underline().lineLimit(1)
                    }
                    .buttonStyle(.plain).help("Open in your editor")
                }
                Text(f.title).font(Fonts.smallStrong).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                Text(f.detail).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
    }

    private func banner(icon: String, color: Color, title: String, text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 14)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Text(text).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            SecondaryButton(label: button, icon: "arrow.clockwise", action: action)
        }
        .padding(12)
    }
}
