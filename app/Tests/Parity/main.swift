import AVFoundation
import CryptoKit
// Parity kit: sends a fixed set of requests through Harness's own code (AppModel and the real
// Claude Code / Codex engines) and checks nothing a model does gets lost on the way to the screen.
// Run with scripts/parity.sh. Uses your signed-in Claude Code and Codex; costs a little usage.
import AppKit
import SwiftUI

/// A model that only listens, for checking who a message goes to.
final class Ear: ModelEngine {
    var sessionId: String?, model = "", effort = "", access = Access.plan, folder = URL(fileURLWithPath: "/tmp"), recap: (() -> String)?, chatId: UUID?
    var got: [String] = [], answers: [Bool] = [], accesses: [Access] = []
    func send(_ text: String, attachments: [URL]) throws { got.append(text); accesses.append(access) }
    func stop() {}
    func shutdown() {}
    func answer(_ a: Approval, allow: Bool, note: String?) { answers.append(allow) }
    func answer(_ q: Question, answers: [String: String]) {}
    func answer(_ plan: PlanRequest, approve: Bool, then mode: Access?, note: String?) {}
    func prewarm() {}
    func rewind(to mark: String?) {}
}

setvbuf(stdout, nil, _IONBF, 0)
_ = NSApplication.shared
let args = CommandLine.arguments
let work = URL(fileURLWithPath: args[1])
let only = args.count > 2 ? args[2] : "all"          // one kit's name, or all
var passed = 0, failed = 0
// Kits that message a model spend your plans, so they run only with --spend, on each tool's cheapest
// model unless PARITY_CLAUDE / PARITY_GPT / PARITY_GROK name another.
let env = ProcessInfo.processInfo.environment
let spend = env["PARITY_SPEND"] != nil
let C = env["PARITY_CLAUDE"] ?? "haiku", G = env["PARITY_GPT"] ?? "gpt-6-luna", K = env["PARITY_GROK"] ?? "grok-4.7-build-fast"
var skipped: [String] = []
func kit(_ name: String, paid: Bool = true) -> Bool {
    guard only == "all" || only == name else { return false }
    if paid && !spend { if !skipped.contains(name) { skipped.append(name) }; return false }
    return true
}

func check(_ name: String, _ ok: Bool, _ detail: String) {
    ok ? (passed += 1) : (failed += 1)
    print((ok ? "PASS " : "FAIL ") + name + " — " + detail.replacingOccurrences(of: "\n", with: " ").prefix(160))
}

/// A check that needs something this place doesn't have (a sign-in, a connection): said out loud, counted apart.
var blocked = 0
func block(_ name: String, _ why: String) {
    blocked += 1
    print("BLOCKED " + name + " — " + why)
}

MainActor.assumeIsolated {
    if !spend {
        Titler.standIn = { _ in "" }
        ClaudeEngine.executable = nil
        CodexEngine.executable = nil
        GrokEngine.executable = nil
    }

    let app = AppModel.shared
    if kit("chat", paid: false) {
        chatParity()
        continuationParity()
        briefParity()
        deliveryParity(app)
    }
    if kit("workspace", paid: false) { workspaceParity() }
    if kit("settings", paid: false) { settingsParity() }
    if kit("report", paid: false) { reportParity() }
    if kit("background", paid: false) { backgroundParity() }
    if kit("catalog", paid: false) { catalogParity() }
    if kit("beta", paid: false) { betaParity(app, work: work) }

    /// Waits for the session to go quiet, allowing every approval and picking the first answer to questions.
    func settle(_ s: Session, _ secs: Double = 240) {
        let end = Date().addingTimeInterval(secs)
        repeat {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            if let a = s.approvals.first { app.answer(a, in: s, allow: true) }
            if let q = s.questions.first {
                var answers: [String: String] = [:]
                for (i, item) in q.items.enumerated() { answers[item.question] = item.options.first?.0 ?? "Yes"; _ = i }
                app.answer(q, in: s, answers: answers)
            }
            if let p = s.plans.first { app.answer(p, in: s, approve: true, then: .acceptEdits) }
        } while (s.isWorking || !s.turns.isEmpty) && Date() < end
    }
    func ask(_ s: Session, _ text: String) -> ChatMessage? {
        let before = s.messages.count
        app.send(text, in: s)
        settle(s)
        return s.messages.dropFirst(before).last { $0.author == .claude }
    }
    func session(_ model: String) -> Session {
        let s = app.newSession()
        s.model = model; s.effort = "low"; s.folder = work
        app.setAccess(s, .acceptEdits)
        return s
    }

    for (label, modelId) in [("claude", C), ("gpt", G), ("grok", K)] where kit(label) {
        let s = session(modelId)
        if ProcessInfo.processInfo.environment["ONLY_QUESTION"] != nil {
            let asked = ask(s, "Ask me one multiple-choice question with your question tool: my favourite colour, Red or Blue. Then reply with only the colour I picked.")
            print("QUESTION:", asked?.text ?? "no reply", "questions:", s.questions.count, "working:", s.isWorking)
            exit(0)
        }
        let hi = ask(s, "Reply with exactly: PARITY OK")
        check("\(label): reply streams in", hi?.text.contains("PARITY OK") == true, hi?.text ?? "no reply")

        let asked = ask(s, "Ask me one multiple-choice question with your question tool: my favourite colour, Red or Blue. Then reply with only the colour I picked.")
        check("\(label): questions come as a card and the answer gets back", asked?.text.contains("Red") == true, asked?.text ?? "no reply")

        let chart = ask(s, "Make a bar chart of apples 3, pears 5, plums 2.")
        let charts = Markdown.parse(chart?.text ?? "").filter { if case .chart = $0 { return true }; return false }
        check("\(label): charts show as charts", charts.count == 1, "\(charts.count) chart blocks")

        let remind = ask(s, "Remind me tomorrow at 09:15 to water the plants.")
        let cards = Markdown.parse(remind?.text ?? "").filter { if case .schedule = $0 { return true }; return false }
        check("\(label): reminders come as a card", cards.count == 1, "\(cards.count) schedule blocks")

        let file = work.appendingPathComponent("\(label)-notes.txt")
        try? "line one\nline two\n".write(to: file, atomically: true, encoding: .utf8)
        let edit = ask(s, "In \(file.path), change 'line two' to 'line 2'. Nothing else.")
        // The model may edit with its file tool (we must show the diff) or with a script (shown as a command).
        let edits = (edit?.steps ?? []).filter { $0.kind == .edit }
        let diff = edits.first?.diff ?? ""
        let changed = (try? String(contentsOf: file, encoding: .utf8)) == "line one\nline 2\n"
        check("\(label): edits land, and file-tool edits show their diff", changed && (edits.isEmpty || diff.contains("-line two") && diff.contains("+line 2")),
              edits.isEmpty ? "edited by \((edit?.steps ?? []).first?.title.prefix(40) ?? "nothing")" : diff)

        app.setAccess(s, .ask)
        let cmd = ask(s, "Run the shell command `echo HARNESS-\(label.uppercased())` and tell me what it printed.")
        check("\(label): commands run after approval", cmd?.text.contains("HARNESS-\(label.uppercased())") == true && (cmd?.steps ?? []).contains { $0.kind == .command },
              "steps=\((cmd?.steps ?? []).map(\.title))")
        app.setAccess(s, .acceptEdits)

        app.send("Count slowly from 1 to 300, one number per line.", in: s)
        let t0 = Date()
        while !(s.live.count > 20) && Date().timeIntervalSince(t0) < 90 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        let t1 = Date(); app.stop(s); settle(s, 30)
        check("\(label): stop is quick", Date().timeIntervalSince(t1) < 6 && s.messages.last?.stopped == true, String(format: "%.1fs", Date().timeIntervalSince(t1)))
        let after = ask(s, "What exact phrase did I ask you to reply with at the start?")
        check("\(label): the session carries on after stop", after?.text.contains("PARITY OK") == true, after?.text ?? "no reply")

        check("\(label): skills are listed for the / menu", !app.commands(for: s.provider).isEmpty, "\(app.commands(for: s.provider).count) skills")
        check("\(label): its setup is shown", s.setup != nil, "skills=\(s.setup?.skills ?? -1) plugins=\(s.setup?.plugins ?? -1) connections=\(s.setup?.connections.count ?? -1)")
        app.delete(s)
    }

    if kit("loop") {
        // Ask Once round trip: what a guest said reaches the model you talk to on a normal follow-up.
        let s = session(C)
        _ = ask(s, "Reply with exactly: READY")
        let g = ask(s, "@GPT pick one unusual English word for a codename. Reply with only that word.")
        let k = ask(s, "@Grok pick a different unusual English word for a codename. Reply with only that word.")
        let gw = (g?.text ?? "").trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        let kw = (k?.text ?? "").trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        check("loop: guests answer once and leave", g?.speaker.map { Provider.of($0) } == .openai && k?.speaker.map { Provider.of($0) } == .grok && !s.isCollab && s.provider == .claude,
              "GPT: \(gw) · Grok: \(kw) · collab=\(s.isCollab)")
        let c = ask(s, "Which codename words did GPT and Grok just suggest? Reply with both words, nothing else.")
        check("loop: Claude sees both guests' replies on a normal follow-up", !gw.isEmpty && !kw.isEmpty && c?.text.localizedCaseInsensitiveContains(gw) == true && c?.text.localizedCaseInsensitiveContains(kw) == true,
              c?.text ?? "no reply")
        app.delete(s)
    }

    if kit("review") {
        // Claude changes code → Codex reviews that exact change, read-only → one finding goes back → Claude acts on it.
        let repo = work.appendingPathComponent("review-repo")
        try? FileManager.default.removeItem(at: repo)
        try? FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let calc = repo.appendingPathComponent("calc.js")
        try? "// Rule for this file: every function must return 0 for an empty list.\nfunction sum(list) {\n  return list.reduce((a, b) => a + b, 0)\n}\n\nmodule.exports = { sum }\n".write(to: calc, atomically: true, encoding: .utf8)
        for args in [["init", "-q", "-b", "main"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init"]] { _ = ReviewInput.run(args, in: repo) }
        let s = session(C)
        s.folder = repo
        let first = ask(s, "Add an average function to calc.js: insert these lines right before the module.exports line, and export it too. Use exactly this code for now:\n```js\nfunction average(list) {\n  return sum(list) / list.length\n}\n```\nThen run: node -e \"console.log(require('./calc.js').average([2,4]))\"")
        print("Claude:", first?.text.prefix(120) ?? "no reply")
        let afterClaude = (try? String(contentsOf: calc, encoding: .utf8)) ?? ""
        check("review: Claude made the change", afterClaude.contains("average"), afterClaude)

        app.startReview(s)
        let end = Date().addingTimeInterval(400)
        while (s.reviews.last?.state ?? .running) == .running && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        let r = s.reviews.last
        let untouched = ((try? String(contentsOf: calc, encoding: .utf8)) ?? "") == afterClaude
        check("review: Codex reviewed the frozen diff, read-only", r?.state == .done && r?.diff.contains("average") == true && untouched,
              "state=\(r?.state.rawValue ?? "-") error=\(r?.error ?? "-") untouched=\(untouched) checks=\(r?.checks.count ?? 0)")
        let fs = r?.findings ?? []
        check("review: findings come with file and line", !fs.isEmpty && fs.allSatisfy { !$0.file.isEmpty && $0.line != nil },
              (r?.summary ?? "no summary") + " :: " + fs.map { "[\($0.severity)] \($0.ref) \($0.title)" }.joined(separator: " | "))
        check("review: it's current until the code changes", ReviewInput.diff(files: r?.files ?? [], in: repo, chat: s) == r?.diff, "")

        // Send just the first finding back.
        if let r, let i = s.reviews.firstIndex(where: { $0.id == r.id }), !r.findings.isEmpty {
            for j in s.reviews[i].findings.indices { s.reviews[i].findings[j].picked = j == 0 }
            let before = s.messages.count
            app.sendFindings(r.id, in: s)
            settle(s)
            let sent = s.messages.dropFirst(before).first { $0.author == .you }
            let reply = s.messages.dropFirst(before).last { $0.author == .claude }
            let now = (try? String(contentsOf: calc, encoding: .utf8)) ?? ""
            check("review: one finding goes back as one message", sent?.text.contains(r.findings[0].ref) == true && (r.findings.count < 2 || sent?.text.contains(r.findings[1].title) == false),
                  sent?.text.prefix(300).description ?? "nothing sent")
            check("review: Claude acts on it without being told again", now != afterClaude, "\(reply?.text.prefix(200) ?? "no reply")\n--- calc.js now:\n\(now)")
            check("review: the review is now outdated", ReviewInput.diff(files: r.files, in: repo, chat: s) != r.diff, "")
        } else {
            check("review: one finding goes back as one message", false, "no findings to send")
        }

        // A review cut off by a restart can be retried.
        var rec = s.record
        if var rv = rec.reviews?.last { rv.state = .running; rec.reviews = [rv] }
        let reloaded = Session(record: rec)
        check("review: a review cut off by quitting can be retried", reloaded.reviews.last?.state == .failed && reloaded.reviews.last?.error != nil, reloaded.reviews.last?.error ?? "-")
        app.delete(s)
    }

    if kit("safety") {
        // "Allow for this session" belongs to the agent that asked.
        let c = session(C)
        let a = c.members.isEmpty ? app.invite(G, to: c, once: false) : c.members[1]
        let lead = c.members[0]
        c.speaker = lead.id
        let approval = Approval(id: "t1", tool: "Bash", summary: "ls", input: Data(),
                                action: RuleAction.make("Bash", ["command": "ls", "cwd": c.folder.path], folder: c.folder))
        c.approvals = [approval]
        app.answer(approval, in: c, allow: true, forSession: true)
        let leadHas = PermissionRule.permits(approval, in: c)
        c.speaker = a.id
        let otherHas = PermissionRule.permits(approval, in: c)
        check("safety: Allow for this session stays with the agent that asked", leadHas && !otherHas, "lead=\(leadHas) other=\(otherHas)")
        app.delete(c)

        // A checkpoint keeps your uncommitted and untracked work safe from an agent's edits.
        let repo = work.appendingPathComponent("safe-repo").path
        try? FileManager.default.removeItem(atPath: repo)
        try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try? "first\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        for args in [["init", "-q", "-b", "main"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init"]] { Git.run(args, in: repo) }
        try? "my uncommitted work\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        try? "my notes\n".write(toFile: repo + "/notes.txt", atomically: true, encoding: .utf8)
        let head = Git.run(["rev-parse", "HEAD"], in: repo)
        let s = session(C)
        s.folder = URL(fileURLWithPath: repo)
        let t0 = Date()
        _ = ask(s, "Replace the whole content of a.txt with the single line: agent was here. Then delete notes.txt. Do it, don't ask.")
        let cp = s.checkpoints.first
        let afterAgent = (try? String(contentsOfFile: repo + "/a.txt", encoding: .utf8)) ?? ""
        check("safety: a checkpoint is saved before the agent's turn", cp != nil && afterAgent.contains("agent") && !FileManager.default.fileExists(atPath: repo + "/notes.txt"),
              "checkpoints=\(s.checkpoints.count) a.txt=\(afterAgent.trimmingCharacters(in: .newlines)) turn=\(String(format: "%.1fs", Date().timeIntervalSince(t0)))")
        if let cp {
            var err: String? = "pending"
            app.restore(cp, in: s) { err = $0 }
            let end = Date().addingTimeInterval(20)
            while err == "pending" && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            let back = (try? String(contentsOfFile: repo + "/a.txt", encoding: .utf8)) ?? ""
            let notes = (try? String(contentsOfFile: repo + "/notes.txt", encoding: .utf8)) ?? ""
            let staged = Git.run(["diff", "--cached", "--name-only"], in: repo) ?? "?"
            check("safety: restore brings back uncommitted and untracked work, and nothing else moves",
                  err == nil && back == "my uncommitted work\n" && notes == "my notes\n" && Git.run(["rev-parse", "HEAD"], in: repo) == head && staged.isEmpty,
                  "err=\(err ?? "-") a.txt=\(back.trimmingCharacters(in: .newlines)) notes=\(notes.trimmingCharacters(in: .newlines)) staged=\(staged)")
            check("safety: restoring can itself be undone", s.checkpoints.last?.who == "Before restore", s.checkpoints.map(\.who).joined(separator: ", "))
        }

        // Try another way: GPT redoes it in a worktree; your folder isn't touched until you apply.
        var made: String? = "pending"
        app.tryAnotherWay(s, with: G) { made = $0 }
        var end = Date().addingTimeInterval(30)
        while made == "pending" && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        if let n = app.sessions.first(where: { $0.worktree != nil }), let w = n.worktree {
            settle(n)
            let inTree = (try? String(contentsOfFile: w.path + "/a.txt", encoding: .utf8)) ?? ""
            let mine = (try? String(contentsOfFile: repo + "/a.txt", encoding: .utf8)) ?? ""
            check("safety: the worktree chat works apart from your folder", n.folder.path.hasPrefix(w.path) && inTree.contains("agent") && mine == "my uncommitted work\n",
                  "worktree a.txt=\(inTree.trimmingCharacters(in: .newlines)) yours=\(mine.trimmingCharacters(in: .newlines)) reply=\(n.messages.last { $0.author == .claude }?.text.prefix(120) ?? "-")")
            var applied: String? = "pending"
            app.applyWorktree(n) { applied = $0 }
            end = Date().addingTimeInterval(20)
            while applied == "pending" && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            let now = (try? String(contentsOfFile: repo + "/a.txt", encoding: .utf8)) ?? ""
            check("safety: Apply brings the worktree's change into your folder", applied == nil && now.contains("agent"), "err=\(applied ?? "-") a.txt=\(now.trimmingCharacters(in: .newlines))")
            app.removeWorktree(n)
            end = Date().addingTimeInterval(20)
            while n.worktree != nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            check("safety: Remove deletes the worktree and its branch", !FileManager.default.fileExists(atPath: w.path) && Git.run(["rev-parse", "--verify", "-q", w.branch], in: repo) == nil, w.path)
            app.delete(n)
        } else {
            check("safety: the worktree chat works apart from your folder", false, made ?? "no worktree chat")
        }
        app.delete(s)
    }

    if kit("memory") {
        let (clean, got, gone) = SharedMemory.take("Noted.\n<memory>User likes teal.</memory>\n<forget>User likes red</forget>\nAnything else?")
        check("memory: tags come out of the reply", clean == "Noted.\nAnything else?" && got == ["User likes teal."] && gone == ["User likes red"], "\(clean) | \(got) | \(gone)")
        check("memory: half-typed tags stay hidden while streaming", SharedMemory.hide("Sure. <memory>User li") == "Sure. " && SharedMemory.hide("Sure. <mem") == "Sure. ", SharedMemory.hide("Sure. <mem"))
        SharedMemory.shared.add("The user's cat is called Pepper.", by: "You")
        for (label, modelId, word) in [("claude", C, "Marigold"), ("gpt", G, "Juniper"), ("grok", K, "Saffron")] {
            let s = session(modelId)
            let r = ask(s, "Remember this for all my future chats: my studio is called \(word) Works. Confirm in one short sentence.")
            let saved = SharedMemory.shared.facts.first { $0.text.contains(word) }
            check("memory: \(label) saves it, and the tag is hidden", saved != nil && r?.memories?.isEmpty == false && r?.text.contains("<memory") == false,
                  "\(r?.text ?? "no reply") | saved: \(saved.map { "\($0.text) (by \($0.by))" } ?? "nothing")")
            app.delete(s)
            let s2 = session(modelId)
            let a = ask(s2, "What's my studio called, and what's my cat called? Reply with just the two names.")
            check("memory: \(label) knows it in a new chat, with what You saved", a?.text.contains(word) == true && a?.text.contains("Pepper") == true, a?.text ?? "no reply")
            app.delete(s2)
        }
        let studios = SharedMemory.shared.facts.filter { $0.text.localizedCaseInsensitiveContains("studio") }
        check("memory: a changed fact replaces the old one", studios.count == 1, studios.map(\.text).joined(separator: " | "))
    }

    if kit("collab") {
        // Ask once: a one-on-one with Claude, then "@GPT …" brings GPT in for one answer.
        let s = session(C)
        _ = ask(s, "My favourite colour is teal. Just say noted.")
        let once = ask(s, "@GPT what's my favourite colour? One word.")
        check("collab: @GPT answers once with the chat so far", once?.speaker.map { Provider.of($0) } == .openai && once?.text.lowercased().contains("teal") == true,
              "\(once?.speaker ?? "-"): \(once?.text ?? "no reply")")
        check("collab: then GPT leaves and Claude is back", !s.isCollab && s.provider == .claude, "members=\(s.members.count) model=\(s.model)")

        // Join: GPT stays as Reviewer. Small talk to everyone: only the Lead answers.
        app.invite(G, to: s, once: false)
        var before = s.messages.count
        app.send("ok thanks, that's all for now", in: s)
        settle(s, 300)
        let quiet = s.messages.dropFirst(before).filter { $0.author == .claude }
        check("collab: small talk gets one answer, from the Lead", quiet.map { $0.role ?? "-" } == ["Lead"],
              quiet.map { "\($0.role ?? "-") \(Provider.of($0.speaker ?? "").agent)" }.joined(separator: ", "))

        // A real hand-off: the Lead brings the Reviewer in, and the Reviewer sees what the Lead said.
        before = s.messages.count
        app.send("Suggest one name for a cat, then get the reviewer's one-line opinion on it.", in: s)
        settle(s, 400)
        let replies = s.messages.dropFirst(before).filter { $0.author == .claude }
        check("collab: the Lead hands off when asked", replies.map { $0.role ?? "-" } == ["Lead", "Reviewer"],
              replies.map { "\($0.role ?? "-") \(Provider.of($0.speaker ?? "").agent): \($0.text.prefix(60))" }.joined(separator: " | "))
        let lead = replies.first?.text ?? ""
        let word = lead.split(whereSeparator: { !$0.isLetter }).first { $0.first?.isUppercase == true && $0.count > 2 && !["Lead", "Reviewer", "GPT", "Claude", "Haiku", "Luna", "How", "What", "Try", "One"].contains(String($0)) }.map(String.init) ?? "zzz"
        check("collab: the reviewer sees the Lead's answer", replies.count == 2 && (replies[1].text.localizedCaseInsensitiveContains(word) || replies[1].text.localizedCaseInsensitiveContains("Haiku")),
              "Lead said \(word); Reviewer: \(replies.last?.text.prefix(80) ?? "-")")

        s.target = s.members.first { $0.provider == .openai }?.id
        let solo = ask(s, "Say only: REVIEWER HERE")
        check("collab: sending to one member", solo?.role == "Reviewer" && solo?.text.contains("REVIEWER HERE") == true, "\(solo?.role ?? "-"): \(solo?.text ?? "-")")

        // Reply: replying to the Reviewer's message goes to the Reviewer, with the quote.
        s.target = nil
        if let gptMsg = s.messages.last(where: { $0.author == .claude && Provider.of($0.speaker ?? "") == .openai }) {
            s.replying = gptMsg.id
            let r = ask(s, "Which name was that about? One word.")
            let mine = s.messages.last { $0.author == .you }
            check("collab: a reply goes to who said it, with the quote", r?.speaker.map { Provider.of($0) } == .openai && r?.text.localizedCaseInsensitiveContains(word) == true && mine?.quote != nil,
                  "\(r?.speaker ?? "-"): \(r?.text ?? "no reply")")
        } else {
            check("collab: a reply goes to who said it, with the quote", false, "no GPT message to reply to")
        }

        // Grok joins too, and answers when named.
        app.invite(K, to: s, once: false)
        let g = ask(s, "@Grok what did Claude suggest as a cat name? One word.")
        check("collab: Grok joins and sees the chat", g?.speaker.map { Provider.of($0) } == .grok && g?.text.localizedCaseInsensitiveContains(word) == true,
              "\(g?.speaker ?? "-"): \(g?.text ?? "no reply")")
        app.delete(s)
    }

    // Ask once, timed: picked from the @ menu (started while you'd type), then asked again in the same chat.
    if kit("guests") {
        // PARITY_LEAN: Claude Code without your connectors, only Harness's own tools.
        if env["PARITY_LEAN"] != nil { ClaudeEngine.extraArgs += ["--strict-mcp-config"] }
        let s = session("sonnet")
        _ = ask(s, "My favourite colour is teal. Just say noted.")
        for guest in (env["PARITY_GUESTS"] ?? "opus,fable").split(separator: ",").map(String.init) {
            var times: [String] = []
            for n in 1...2 {
                app.warmGuest(guest, in: s)
                RunLoop.main.run(until: Date().addingTimeInterval(6))    // the time it takes to type the question
                app.invite(guest, to: s, once: true)
                let t0 = Date()
                let r = ask(s, "@\(ModelChoice.displayName(nil, fallback: guest)) \(n == 1 ? "what's my favourite colour?" : "and its opposite on the colour wheel?") One short sentence.")
                let secs = Date().timeIntervalSince(t0)
                let t = r?.tokens
                times.append(String(format: "ask %d: %.1fs, read %@ (%@ cached)", n, secs, t.map { "\($0.read / 1000)K" } ?? "-", t.map { "\($0.cached / 1000)K" } ?? "-"))
                check("guests: \(guest) ask \(n) answers", r?.speaker == guest && r?.text.isEmpty == false, r?.text.prefix(60).description ?? "no reply")
            }
            print("GUEST \(guest): " + times.joined(separator: " | "))
            let conns = s.setup?.connections ?? []
            print("CONNECTORS at start: " + Dictionary(grouping: conns, by: \.status).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))
        }
        app.delete(s)
    }

    // Interruptions: waiting messages keep their files across a restart, and a lost thread is said plainly.
    if kit("recover") {
        let note = work.appendingPathComponent("note.txt")
        try? "The code word is HERON.".write(to: note, atomically: true, encoding: .utf8)
        let s = session(C)
        app.send("Count slowly from 1 to 30, one number per line.", in: s)
        s.attachments = [note]
        app.send("Read the attached file and reply with only the code word in it.", in: s)
        check("recover: a waiting message keeps its own file", s.queued.count == 1 && s.queued.first?.files == [note.path] && s.attachments.isEmpty,
              "queued \(s.queued.count), files \(s.queued.first?.files ?? []), bar \(s.attachments.count)")
        // What a restart reads back.
        var rec = try! JSONDecoder().decode(SessionRecord.self, from: JSONEncoder().encode(s.record))
        settle(s)
        let live = s.messages.last { $0.author == .claude }
        check("recover: it sends with its file when the reply ends", live?.text.contains("HERON") == true, live?.text ?? "no reply")
        rec.id = UUID(); rec.claudeSessionId = nil; rec.messages = []
        let back = Session(record: rec)
        back.folder = work
        app.sessions.insert(back, at: 0)
        check("recover: after a restart it waits, held, with its file", back.queued.first?.held == true && back.queued.first?.files == [note.path],
              "\(back.queued)")
        let other = ask(back, "Reply with exactly: SECOND")
        check("recover: a held message doesn't send on its own", other?.text.contains("SECOND") == true && back.queued.count == 1, "queued \(back.queued.count)")
        app.sendNow(0, in: back)
        settle(back)
        let sent = back.messages.last { $0.author == .claude }
        let mine = back.messages.last { $0.author == .you }
        check("recover: Send sends it with its file", sent?.text.contains("HERON") == true && mine?.files == [note.path] && back.queued.isEmpty,
              sent?.text ?? "no reply")
        app.delete(s); app.delete(back)

        for (label, modelId) in [("claude", C), ("gpt", G), ("grok", K)] {
            let t = session(modelId)
            t.messages = [ChatMessage(author: .you, text: "Remember the word PELICAN. Reply OK."), ChatMessage(author: .claude, text: "OK")]
            t.claudeSessionId = UUID().uuidString.lowercased()   // a thread the tool no longer has
            let r = ask(t, "Which word did I ask you to remember? One word.")
            let said = t.messages.contains { $0.author == .notice && $0.text.contains("couldn’t pick up its earlier thread") }
            check("recover: \(label) says it lost its thread and still knows the chat", said && r?.text.localizedCaseInsensitiveContains("pelican") == true,
                  "notice \(said): \(r?.text ?? "no reply")")
            app.delete(t)
        }
    }

    // Hand-offs say what carried over, and every reply says what it used.
    if kit("handoff") {
        let s = session(C)
        let a = ask(s, "Run the shell command `echo alpha-7` with your shell tool, then reply with exactly: ONE")
        let ta = a?.tokens
        check("handoff: Claude's reply carries its token use", (ta?.read ?? 0) > 0 && (ta?.written ?? 0) > 0 && a?.handoff == nil, "\(ta.map { "\($0)" } ?? "none")")
        app.setModel(s, model: G)
        let b = ask(s, "Did the previous assistant run any command? If you can see its output, give it; otherwise say NOT SHOWN.")
        let h = b?.handoff
        check("handoff: switching says what GPT got and what it didn't", h?.from.count == 1 && h?.from[0].hasPrefix("Haiku") == true && h?.messages == 2 && (h?.tokens ?? 0) > 0
              && h?.left.contains { $0.contains("command") } == true && h?.sent.contains("ONE") == true,
              "\(h.map { "from \($0.from) msgs \($0.messages) ~\($0.tokens) left \($0.left)" } ?? "no handoff") | \(b?.text.prefix(80) ?? "")")
        check("handoff: GPT's reply carries its token use", (b?.tokens?.read ?? 0) > 0, "\(b?.tokens.map { "\($0)" } ?? "none")")
        check("handoff: GPT knows what Claude's command printed, from the tool summary", b?.text.contains("alpha-7") == true && h?.work?.isEmpty == false,
              "work \(h?.work ?? []) | \(b?.text.prefix(80) ?? "")")
        let b2 = ask(s, "Reply with exactly: TWO")
        check("handoff: the next turn on the same model has no hand-off", b2?.handoff == nil && b2?.text.contains("TWO") == true, b2?.text ?? "no reply")
        app.setModel(s, model: K)
        let c = ask(s, "Reply with exactly: THREE")
        check("handoff: Grok's reply has its hand-off and token use", c?.handoff?.from.count == 2 && c?.handoff?.from[0].hasPrefix("Haiku") == true && (c?.tokens?.read ?? 0) > 0,
              "\(c?.handoff?.from ?? []) \(c?.tokens.map { "\($0)" } ?? "none")")
        // A collaboration: a member that joins gets the chat so far.
        let g = session(C)
        _ = ask(g, "Reply with exactly: HELLO")
        app.invite(G, to: g, once: false)
        let j = ask(g, "@GPT reply with exactly: JOINED")
        let jh = s.messages.isEmpty ? nil : j?.handoff
        check("handoff: a member joining a collaboration gets a hand-off", jh?.from.contains { $0.hasPrefix("Haiku") } == true && j?.tokens != nil,
              "\(jh.map { "from \($0.from) msgs \($0.messages)" } ?? "no handoff") \(j?.speaker ?? "-")")
        // Turning tools off in a chat cuts what each call reads, in the same conversation.
        let lean = session(C)
        let before = ask(lean, "Remember the word KESTREL. Reply with exactly: OK")
        var choice = ToolChoice()
        choice.extras = false
        choice.offConnections = lean.setup?.connections.map(\.id) ?? []
        choice.offPlugins = lean.setup?.pluginIds ?? []
        let thread = lean.claudeSessionId
        app.setTools(lean, choice)
        let after = ask(lean, "Which word did I ask you to remember? One word.")
        let r0 = before?.tokens?.read ?? 0, r1 = after?.tokens?.read ?? 0
        // Claude Code keeps the first message's tool list in the conversation, so a chat saves less when trimmed midway than when it starts lean.
        check("handoff: turning tools off reads less, same conversation", r1 > 0 && r1 < r0 - 8_000 && lean.claudeSessionId == thread && after?.text.localizedCaseInsensitiveContains("kestrel") == true,
              "\(DetailsPanel.k(r0)) → \(DetailsPanel.k(r1)) read · off: \(choice.offConnections.count) connections, \(choice.offPlugins.count) plugins, extras · \(after?.text ?? "no reply")")
        let fresh = session(C)
        app.setTools(fresh, choice)
        let f = ask(fresh, "Reply with exactly: OK")
        let rf = f?.tokens?.read ?? 0
        check("handoff: a chat that starts with tools off reads far less", rf > 0 && rf < 40_000 && rf < r0 - 20_000, "\(DetailsPanel.k(r0)) everything on → \(DetailsPanel.k(rf)) starting lean")
        app.setTools(fresh, ToolChoice()); app.delete(fresh)
        app.setTools(lean, ToolChoice())
        app.delete(lean)
        // What it looks like.
        if let h, let use = b?.tokens {
            let view = VStack(alignment: .leading, spacing: 16) { HandoffLine(handoff: h, agent: "GPT"); TokenMeta(use: use); TokensBlock(session: s) }
                .padding(24).frame(width: 520).background(Palette.bg).environment(\.colorScheme, .dark)
            let r = ImageRenderer(content: view); r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHOT"] ?? "/dev/null"))
            }
        }
        app.delete(s); app.delete(g)
    }

    // Tools a folder doesn't use: offered once there are enough chats, applied to the folder.
    if kit("hint", paid: false) {
        let folder = work.appendingPathComponent("hint-folder")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func chat(_ steps: [Step]) -> Session {
            let c = Session(record: SessionRecord(id: UUID(), title: "t", updated: Date(), messages: [
                ChatMessage(author: .you, text: "hi"), ChatMessage(author: .claude, text: "ok", modelName: "Claude Sonnet", steps: steps)],
                claudeSessionId: nil, model: "sonnet", effort: "low", folder: folder.path, unread: false))
            app.sessions.append(c); return c
        }
        var figma = Step(id: "1", kind: .other, tool: "mcp__claude_ai_Figma__get_screenshot", title: "x")
        figma.done = true
        var skill = Step(id: "2", kind: .skill, tool: "Skill", title: "Used the figma-use skill"); skill.uses = "figma:figma-use"
        var made = (0..<9).map { _ in chat([figma, skill]) }
        let s = app.newSession()
        s.folder = folder; s.model = "sonnet"
        s.setup = SetupInfo(connections: [.init(name: "Figma", status: "connected", id: "claude.ai Figma"), .init(name: "Gmail", status: "connected", id: "claude.ai Gmail")],
                            pluginIds: ["figma@synced", "vercel@synced"])
        check("hint: not offered before 10 chats", app.toolHint(for: s) == nil, "\(app.toolUse(in: folder).chats) chats")
        made.append(chat([]))
        let h = app.toolHint(for: s)
        check("hint: offers only what this folder never used", h?.connections == ["claude.ai Gmail"] && h?.plugins == ["vercel@synced"] && h?.extras == true && h?.chats == 10,
              "\(h.map { "\($0.connections) \($0.plugins) extras=\($0.extras) chats=\($0.chats)" } ?? "none")")
        // A skill from before skills were named could be any plugin: none are offered.
        made.append(chat([Step(id: "3", kind: .other, tool: "Skill", title: "Using Skill")]))
        check("hint: an unnamed old skill keeps every plugin", app.toolHint(for: s)?.plugins.isEmpty == true, "\(app.toolHint(for: s)?.plugins ?? [])")
        made.removeLast().messages = []
        if let h = app.toolHint(for: s) { app.applyToolHint(h, to: s) }
        let next = Session(record: SessionRecord(id: UUID(), title: "n", updated: Date(), messages: [], claudeSessionId: nil, model: "sonnet", effort: "low", folder: folder.path, unread: false))
        check("hint: Turn off here applies to this chat and new chats in the folder",
              s.tools.offConnections == ["claude.ai Gmail"] && !s.tools.extras && next.tools == s.tools && app.toolHint(for: s) == nil,
              "\(s.tools) / new: \(next.tools)")
        app.setTools(s, ToolChoice())
        ToolChoice.setForFolder(folder.standardizedFileURL.path, ToolChoice())
        app.snoozeToolHint(for: s)
        check("hint: Not now hides it", app.toolHint(for: s) == nil, "snoozed")
        made.forEach { app.delete($0) }; app.delete(s)
    }

    // Screen control and automations.
    // Plan limits, read straight from each tool with no message sent.
    if kit("limits", paid: false) {
        grokUsageParity(work)
        // Each state is told apart, with stand-in tools: nothing here needs a sign-in or the internet.
        let soon = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600)), past = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600))
        func claude(_ body: String) -> String { #"{"type":"control_response","response":{"subtype":"success","request_id":"u","response":"# + body + "}}" }
        func script(_ name: String, _ body: String) -> URL {
            let u = work.appendingPathComponent(name)
            try! ("#!/bin/sh\n" + body + "\n").write(to: u, atomically: true, encoding: .utf8)
            try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
            return u
        }
        func say(_ name: String, _ json: String) -> URL { script(name, "cat <<'X'\n" + json + "\nX\nsleep 5") }
        typealias Asks = (URL?, TimeInterval, @escaping (LimitRead) -> Void) -> Void
        func read(_ ask: Asks, _ exe: URL?, _ secs: TimeInterval = 4) -> LimitRead? {
            var r: LimitRead?, n = 0
            ask(exe, secs) { r = $0; n += 1 }
            let end = Date().addingTimeInterval(secs + 4)
            while r == nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            return n == 1 ? r : nil
        }
        let C1: Asks = { Limits.claude($0, patience: $1, $2) }, G1: Asks = { Limits.gpt($0, patience: $1, $2) }, K1: Asks = { Limits.grok($0, patience: $1, $2) }
        let some = read(C1, say("c-some", claude(#"{"rate_limits":{"five_hour":{"utilization":30,"resets_at":"\#(soon)"},"seven_day":{"utilization":0,"resets_at":"\#(soon)"}}}"#)))
        check("limits: an allowance is read, and whole numbers too", some?.usage?.fiveHour == 0.3 && some?.usage?.weekly == 0 && some?.usage?.at != nil, "\(String(describing: some))")
        let none = read(C1, say("c-full", claude(#"{"rate_limits":{"five_hour":{"utilization":100,"resets_at":"\#(soon)"}}}"#)))
        check("limits: used up is told apart from unknown", PlanLimit.full(none?.usage)?.name == "5-hour" && none?.usage?.weekly == nil, "\(String(describing: none))")
        check("limits: signed out, as each tool really says it",
              read(C1, say("c-out", claude(#"{"subscription_type":null,"rate_limits_available":false,"rate_limits":null}"#))) == .signedOut
                && read(G1, say("g-out", #"{"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":2}"#)) == .signedOut
                && read(K1, say("k-out", #"{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"Authentication required"}}"#)) == .signedOut, "claude, codex, grok")
        check("limits: no connection isn't signed out, and isn't zero",
              read(G1, say("g-net", #"{"error":{"code":-32603,"message":"error sending request: dns lookup failed"},"id":2}"#)) == .unavailable("no connection to the service"), "offline")
        check("limits: a tool that says nothing is given up on, once", read(K1, script("k-quiet", "exec sleep 30"), 1) == .unavailable("no answer within 1 seconds"), "timeout")
        check("limits: a tool that quits at once doesn't take the app with it", read(G1, script("g-quit", "exit 3")) == .unavailable("the tool closed without answering"), "quit")
        check("limits: a missing tool is missing", read(K1, nil) == .missing, "missing")
        check("limits: an answer in a new shape is a fault, not blocked", read(G1, say("g-odd", #"{"id":2,"result":{"limits":[1]}}"#)).map { $0 == .unreadable && $0.blocked == nil } ?? false, "unreadable")
        let before = app.claudeUsage
        app.took(.known(Usage(fiveHour: 0.4, weekly: 0.2, fiveHourResets: Date().addingTimeInterval(60), weeklyResets: Date().addingTimeInterval(90000), at: Date())), for: .claude)
        app.took(.unavailable("offline"), for: .claude)
        check("limits: a failed look keeps the last numbers and says so", app.usage(for: .claude)?.fiveHour == 0.4 && app.limitReads[.claude]?.words == "Can’t check right now", "kept")
        let old = Usage(fiveHour: 1, weekly: 0.2, fiveHourResets: ISO8601DateFormatter().date(from: past), weeklyResets: Date().addingTimeInterval(90000), at: Date().addingTimeInterval(-7200))
        check("limits: a window that has reset since is unknown, never used up", old.holding().fiveHour == nil && old.holding().weekly == 0.2 && old.stale() && PlanLimit.full(old) == nil && UsagePanel.tightest(Usage()) == nil, "stale")
        app.claudeUsage = before; app.limitReads = [:]

    }
    if kit("accounts") {
        var got: [String: LimitRead] = [:]
        Limits.claude { got["claude"] = $0 }; Limits.gpt { got["gpt"] = $0 }; Limits.grok { got["grok"] = $0 }
        let end = Date().addingTimeInterval(40)
        while got.count < 3 && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        func ok(_ v: Double?) -> Bool { v.map { $0 >= 0 && $0 <= 1 } ?? false }
        func show(_ u: Usage?) -> String { u.map { "5h \($0.fiveHour.map { "\(Int((1 - $0) * 100))% left" } ?? "-") · week \($0.weekly.map { "\(Int((1 - $0) * 100))% left" } ?? "-") · resets \($0.weeklyResets.map { "\($0)" } ?? "-")" } ?? "nothing" }
        func real(_ name: String, _ r: LimitRead?, _ good: (Usage) -> Bool) {
            if let why = r?.blocked { return block(name, why) }
            check(name, r?.usage.map(good) ?? false, r?.usage == nil ? "\(r.map { "\($0)" } ?? "no answer at all")" : show(r?.usage))
        }
        real("limits: Claude's come from Claude Code", got["claude"]) { ok($0.fiveHour) && ok($0.weekly) && $0.weeklyResets != nil }
        real("limits: GPT's come from Codex", got["gpt"]) { ok($0.weekly) && $0.weeklyResets != nil && ($0.fiveHour == nil || ok($0.fiveHour)) }
        real("limits: Grok's come from Grok Build", got["grok"]) { ok($0.weekly) && $0.weeklyResets != nil }
    }

    // Replies read in the order they happened: words, the work, more words.
    if kit("reply", paid: false) {
        func step(_ id: String, _ at: Int?) -> Step { var s = Step(id: id, kind: .command, tool: "Bash", title: "Ran a check"); s.at = at; s.done = true; return s }
        let t = "I'll look first.\n\nIt passes."
        let p = ReplyBody.pieces(t, [step("a", 16), step("b", 16)])
        let shape = p.map { if case let .text(x) = $0 { return "T:" + x } else if case let .work(g) = $0 { return "W\(g.count)" }; return "" }
        check("reply: work sits between the paragraphs it came between", shape == ["T:I'll look first.", "W2", "T:It passes."], "\(shape)")
        let fenced = "Here:\n```\na\nb\n```\nDone."
        let q = ReplyBody.pieces(fenced, [step("c", 10)]).map { if case let .text(x) = $0 { return "T:" + x } else { return "W" } }
        check("reply: a step never splits a code block", q.first == "T:Here:\n```\na\nb\n```" && q.count == 3, "\(q)")
        let old = ReplyBody.pieces("Text.", [step("d", nil)]).map { if case .text = $0 { return "T" } else { return "W" } }
        check("reply: older replies keep their work first", old == ["W", "T"], "\(old)")

        // The browser card, drawn from a picture of a page.
        if let shot = env["SHOT_CARD"] {
            let pic = NSImage(size: NSSize(width: 640, height: 400), flipped: false) { r in
                NSColor.white.setFill(); r.fill(); NSColor(red: 0.6, green: 0.1, blue: 0.1, alpha: 1).setFill(); NSRect(x: 40, y: 60, width: 560, height: 220).fill()
                ("CARLOS SAINZ" as NSString).draw(at: NSPoint(x: 200, y: 320), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 36)]); return true }
            let file = work.appendingPathComponent("page.png")
            if let t = pic.tiffRepresentation { try? NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:])?.write(to: file) }
            var a = Step(id: "n", kind: .browser, tool: "mcp__harness-browser__navigate", title: "Opened awwwards.com"); a.done = true; a.urls = ["https://www.awwwards.com/websites/ui-design/"]
            var b = Step(id: "c", kind: .browser, tool: "mcp__harness-browser__click", title: "Clicked Carlos Sainz"); b.done = true; b.image = file.path
            let view = VStack(alignment: .leading, spacing: 16) {
                ReplyBody(text: "My pick is **Carlos Sainz**, and its page is open in the browser.", steps: [a, b].map { var x = $0; x.at = 0; return x })
            }
            .padding(24).frame(width: 720).background(Palette.bg).environment(\.colorScheme, .dark).environment(app)
            let rr = ImageRenderer(content: view); rr.scale = 2
            if let img = rr.nsImage, let tiff = img.tiffRepresentation { try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot)) }
        }
        if spend {
        let s = session(C)
        let r = ask(s, "Say one short sentence that you're about to check the date. Then run the shell command `date +%Y` with your Bash tool. Then say one short sentence with the year.")
        let text = r?.text ?? ""
        let st = r?.steps ?? []
        let pieces = ReplyBody.pieces(text, st).map { if case .text = $0 { return "T" } else { return "W" } }
        check("reply: a live reply shows words, then work, then words", pieces == ["T", "W", "T"] && !text.contains(".The") && !text.contains(".It "),
              "\(pieces) | " + text.replacingOccurrences(of: "\n", with: "⏎"))
        if let shot = ProcessInfo.processInfo.environment["SHOT"], let r {
            let view = VStack(alignment: .leading, spacing: 16) {
                ReplyBody(text: r.text + "\n\nThe check uses `date`, and [Chat.swift](Chat.swift) has `smoke`, `blank` and `duplicate`.\n\n```python\nnormalized = (label.strip().lower() for label in labels)\nreturn list(dict.fromkeys(label for label in normalized if label))\n```", steps: r.steps ?? [])
            }
            .padding(24).frame(width: 720).background(Palette.bg).environment(\.colorScheme, .dark)
            let rr = ImageRenderer(content: view); rr.scale = 2
            if let img = rr.nsImage, let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: shot))
            }
        }
        app.delete(s)
        }
    }

    // Harness's browser and terminal, used by each model through its own tools.
    if kit("panes") {
        _ = NSApplication.shared
        ToolServer.shared.start()
        let page = work.appendingPathComponent("panes.html")
        try? #"<html><head><title>Kit page</title></head><body><h1>Kit page</h1><button onclick="document.getElementById('t').textContent='Total: 42'">Show total</button><p id="t">Total: ?</p></body></html>"#
            .write(to: page, atomically: true, encoding: .utf8)
        let panesOnly = ProcessInfo.processInfo.environment["PANES_ONLY"]
        for (label, modelId) in [("claude", C), ("gpt", G), ("grok", K)] where panesOnly == nil || panesOnly == label {
            let s = session(modelId)
            let r = ask(s, "Use Harness's browser tools (harness-browser): navigate to \(page.absoluteString), click the “Show total” button, then read the page. Then use the harness-terminal run_in_terminal tool to run: echo TERM-$((6*7)). Reply with the total the page shows and the terminal output, nothing else.")
            let tab = Browser.tab(for: s)
            let term = Terminals.set(for: s).tab
            let steps = r?.steps ?? []
            check("panes: \(label) uses the browser beside the chat", tab.url.hasSuffix("panes.html") && r?.text.contains("42") == true,
                  "url=\(tab.url) | " + (r?.text.prefix(80) ?? "no reply"))
            check("panes: \(label) runs commands in a terminal tab you can see", term?.lines.contains { $0.contains("TERM-42") } == true && r?.text.contains("TERM-42") == true,
                  "tabs=\(Terminals.set(for: s).tabs.map(\.title)) | " + steps.map { "\($0.kind.rawValue):\($0.title)" }.joined(separator: ", "))
            if let png = ProcessInfo.processInfo.environment["SHOT"] {
                var img: NSImage?
                tab.web.takeSnapshot(with: nil) { i, _ in img = i }
                let end = Date().addingTimeInterval(5); while img == nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
                if let t = img?.tiffRepresentation { try? NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: png + "-\(label).png")) }
            }
            Terminals.set(for: s).tabs.forEach { Terminals.close($0, in: s) }
            app.delete(s)
        }
    }

    if kit("auto") {
        func wait(_ secs: Double, until done: () -> Bool) { let end = Date().addingTimeInterval(secs); while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } }
        // A pretend screen, so no model touches the real one.
        let script = FileManager.default.currentDirectoryPath + "/Tests/Parity/fake_screen.py"
        let config = work.appendingPathComponent("screen-mcp.json")
        try? #"{"mcpServers": {"computer_test": {"command": "/usr/bin/python3", "args": ["\#(script)"]}}}"#.write(to: config, atomically: true, encoding: .utf8)
        ClaudeEngine.extraArgs = ["--mcp-config", config.path]
        CodexEngine.extraArgs = ["-c", "mcp_servers.computer_test.command=\"/usr/bin/python3\"", "-c", "mcp_servers.computer_test.args=[\"\(script)\"]"]
        GrokEngine.extraMCP = [["name": "computer_test", "command": "/usr/bin/python3", "args": [script], "env": [] as [Any]]]
        let autoOnly = ProcessInfo.processInfo.environment["AUTO_ONLY"]
        for (label, modelId) in [("claude", C), ("gpt", G), ("grok", K)] where autoOnly == nil || autoOnly == label {
            let s = session(modelId)
            let r = ask(s, "Use your computer_test tools: take a screenshot, then click the button you see with left_click (give its label). Then reply with exactly: SCREEN DONE")
            let steps = r?.steps ?? []
            let shot = steps.first { (st: Step) -> Bool in st.kind == .computer && st.title == "Looked at the screen" }
            let click = steps.first { (st: Step) -> Bool in st.kind == .computer && st.title.hasPrefix("Clicked") }
            let seen: [String] = steps.map { (st: Step) -> String in st.kind.rawValue + ":" + st.title + (st.image != nil ? "+img" : "") }
            check("auto: \(label) screen steps show on the card, with the screenshot", r?.text.contains("SCREEN DONE") == true && shot?.image != nil && click != nil,
                  "steps: \(seen.joined(separator: ", ")) | \(String((r?.text ?? "no reply").prefix(40)))")
            app.delete(s)
        }
        ClaudeEngine.extraArgs = []; CodexEngine.extraArgs = []; GrokEngine.extraMCP = []

        // A task that comes due runs in its own chat and says when it's done.
        app.schedules.append(ScheduledTask(title: "Kit task", prompt: "Reply with exactly: TASK RAN", next: Date().addingTimeInterval(-1), model: C, folder: work.path))
        app.runDueSchedules()
        let task = app.sessions.first { $0.title == "Kit task" }
        if let task { settle(task) }
        let ran: ChatMessage? = task?.messages.last(where: { (m: ChatMessage) -> Bool in m.author == .claude })
        let off: Bool = app.schedules.first { (t: ScheduledTask) -> Bool in t.title == "Kit task" }?.on == false
        let saidDone: Bool = app.lastNotification?.title == "Kit task"
        check("auto: a due task runs in a new chat and notifies when done", ran?.text.contains("TASK RAN") == true && saidDone && off, "\(ran?.text ?? "no reply") | \(app.lastNotification?.body ?? "no notification")")

        // A task that needs an approval tells you.
        app.lastNotification = nil
        app.schedules.append(ScheduledTask(title: "Kit wait", prompt: "Run the shell command `python3 -c \"print('kit' + '-wait')\"` and tell me what it printed.", next: Date().addingTimeInterval(-1), model: C, folder: work.path))
        app.runDueSchedules()
        let waiter = app.sessions.first { $0.title == "Kit wait" }
        wait(120) { waiter?.approvals.isEmpty == false || waiter?.isWorking == false }
        let note = app.lastNotification
        if let waiter { settle(waiter) }
        let done: ChatMessage? = waiter?.messages.last(where: { (m: ChatMessage) -> Bool in m.author == .claude })
        let (noteTitle, noteBody): (String, String) = (note?.title ?? "", note?.body ?? "")
        let told: Bool = noteTitle.contains("needs your OK") && noteBody.contains("Kit wait")
        check("auto: a task waiting for approval sends one notification", told && done?.text.contains("kit-wait") == true,
              "\(note?.title ?? "none"): \(note?.body ?? "") | \(done?.text.prefix(60) ?? "no reply")")

        // Run when closed: one launchd agent for the next task's time; off removes it.
        let at = Calendar.current.date(bySettingHour: 23, minute: 47, second: 0, of: Date().addingTimeInterval(86400))!
        app.schedules = [ScheduledTask(title: "Later", prompt: "x", next: at, model: C)]
        app.runWhenClosed = true
        let plist = NSDictionary(contentsOf: app.wakeFile) as? [String: Any]
        let cal = plist?["StartCalendarInterval"] as? [String: Int]
        let inTemp = app.wakeFile.path.hasPrefix(NSHomeDirectory()) && !app.wakeFile.path.hasPrefix("/Users/")
        let args = plist?["ProgramArguments"] as? [String] ?? []
        check("auto: run when closed sets an agent for the next task", inTemp && cal?["Hour"] == 23 && cal?["Minute"] == 47 && args.contains("--wake") && args.contains("-j"),
              "\(app.wakeFile.path) \(cal ?? [:])")
        app.runWhenClosed = false
        check("auto: turning it off removes the agent", !FileManager.default.fileExists(atPath: app.wakeFile.path), app.wakeFile.lastPathComponent)
        app.schedules = []
        [task, waiter].compactMap { $0 }.forEach { app.delete($0) }
    }

    // Odd folders and crashes: the cases one person's daily use won't hit for months.
    if kit("odd", paid: false) {
        func wait(_ secs: Double, until done: () -> Bool) { let end = Date().addingTimeInterval(secs); while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        func checkpoint(_ s: Session) -> Double { let t = Date(); var ok = false; app.checkpointThen(s, who: "Before Claude", what: "test") { ok = true }; wait(120) { ok }; return Date().timeIntervalSince(t) }
        func restoreFirst(_ s: Session) -> String? { var err: String? = "pending"; if let cp = s.checkpoints.first { app.restore(cp, in: s) { err = $0 } } else { return "no checkpoint" }; wait(60) { err != "pending" }; return err }
        func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "<missing>" }
        func write(_ p: String, _ t: String) { try? FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true); try? t.write(toFile: p, atomically: true, encoding: .utf8) }
        func repo(_ name: String, commit: Bool) -> String {
            let r = work.appendingPathComponent(name).path
            try? FileManager.default.removeItem(atPath: r)
            write(r + "/base.txt", "base\n")
            Git.run(["init", "-q", "-b", "main"], in: r)
            if commit { Git.run(["add", "."], in: r); Git.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init"], in: r) }
            return r
        }

        // Spaces and accents in folder and file names.
        let r1 = repo("my wörk dir", commit: true)
        write(r1 + "/ünïcode file.txt", "mine\n"); write(r1 + "/with space.txt", "mine too\n")
        let s1 = session(C); s1.folder = URL(fileURLWithPath: r1)
        _ = checkpoint(s1)
        write(r1 + "/ünïcode file.txt", "agent\n"); try? FileManager.default.removeItem(atPath: r1 + "/with space.txt"); write(r1 + "/nëw.txt", "agent made\n")
        let e1 = restoreFirst(s1)
        check("odd: accents and spaces in names restore", e1 == nil && read(r1 + "/ünïcode file.txt") == "mine\n" && read(r1 + "/with space.txt") == "mine too\n" && !FileManager.default.fileExists(atPath: r1 + "/nëw.txt"),
              "err=\(e1 ?? "-") ü=\(read(r1 + "/ünïcode file.txt")) space=\(read(r1 + "/with space.txt")) new=\(FileManager.default.fileExists(atPath: r1 + "/nëw.txt"))")
        app.delete(s1)

        // A repository with no commits yet.
        let r2 = repo("fresh-repo", commit: false)
        let s2 = session(C); s2.folder = URL(fileURLWithPath: r2)
        _ = checkpoint(s2)
        write(r2 + "/base.txt", "changed\n")
        let e2 = restoreFirst(s2)
        check("odd: a repository with no commits gets checkpoints", s2.checkpoints.count >= 1 && e2 == nil && read(r2 + "/base.txt") == "base\n", "cps=\(s2.checkpoints.count) err=\(e2 ?? "-") base=\(read(r2 + "/base.txt"))")
        app.delete(s2)

        // The chat's folder is inside a repository, not its top.
        let r3 = repo("outer-repo", commit: true)
        write(r3 + "/pkg/lib.txt", "lib v1\n")
        let s3 = session(C); s3.folder = URL(fileURLWithPath: r3 + "/pkg")
        _ = checkpoint(s3)
        write(r3 + "/pkg/lib.txt", "lib v2\n")
        let e3 = restoreFirst(s3)
        check("odd: a folder inside a repository restores", e3 == nil && read(r3 + "/pkg/lib.txt") == "lib v1\n", "err=\(e3 ?? "-") lib=\(read(r3 + "/pkg/lib.txt"))")
        app.delete(s3)

        // Lots of untracked files and one big one.
        let r4 = repo("big-repo", commit: true)
        for i in 0..<5000 { write(r4 + "/gen/\(i / 100)/f\(i).txt", "file \(i)\n") }
        FileManager.default.createFile(atPath: r4 + "/big.bin", contents: Data(count: 100_000_000))
        let s4 = session(C); s4.folder = URL(fileURLWithPath: r4)
        let first = checkpoint(s4)
        write(r4 + "/gen/0/f0.txt", "changed\n")
        let second = checkpoint(s4)
        check("odd: 5,000 untracked files and a 100 MB file", s4.checkpoints.count == 2 && second < 1.0,
              "first \(String(format: "%.2f", first))s, next \(String(format: "%.2f", second))s, checkpoints \(s4.checkpoints.count)")
        app.delete(s4)

        // The model's tool crashes mid-reply.
        if spend {
        let s5 = session(C)
        _ = ask(s5, "Reply with exactly: READY")
        app.send("Run the shell command `sleep 25 && echo done` and then tell me what it printed.", in: s5)
        wait(60) { s5.liveSteps.contains { $0.tool == "Bash" } }
        let kids = Git.spawn(["/usr/bin/pgrep", "-P", "\(getpid())"], env: [:]).map { String(decoding: $0.1, as: UTF8.self) } ?? ""
        for pid in kids.split(separator: "\n").compactMap({ Int32($0) }) { kill(pid, SIGKILL) }
        wait(15) { !s5.isWorking }
        let stopped = !s5.isWorking
        let after = ask(s5, "Reply with exactly: BACK")
        check("odd: a crashed tool ends the turn and the chat carries on", stopped && after?.text.contains("BACK") == true,
              "killed \(kids.split(separator: "\n").count), ended \(stopped), next: \(after?.text ?? "no reply")")
        app.delete(s5)
        }
    }


    // Talking while they work, who's who, and who does what. A function of its own: the compiler checks the
    // rest of this file as one piece, and gives up when it grows much more.
    func talk() {
        func wait(_ secs: Double, until done: () -> Bool) { let end = Date().addingTimeInterval(secs); while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        check("talk: models go by their own names", ModelChoice.short("gpt-6.3-astra") == "Astra 6.3" && ModelChoice.short(named: "Opus 5.5") == "Opus 5.5" && ModelChoice.short("grok-4.7") == "Grok 4.7",
              [ModelChoice.short("gpt-6.3-astra"), ModelChoice.short("grok-4.7")].joined(separator: ", "))
        ModelChoice.learn("opus", is: "claude-opus-5-5")
        check("talk: a model's version shows once it's known", ModelChoice.short("opus") == "Opus 5.5" && ModelChoice.family("opus") == "Opus", ModelChoice.short("opus"))
        check("talk: tags show the right company", Provider.named("Astra") == .openai && Provider.named("Opus") == .claude && Provider.named("GPT") == .openai && Provider.named("Grok") == .grok, "")

        let t = session("opus"); app.invite("gpt-6.3-astra", to: t, once: false)
        let opus = t.members[0].id, astra = t.members[1].id
        func roles(_ x: String) -> String { AppModel.roles(in: x, for: t).map { "\($0.0 == opus ? "opus" : "astra"):\($0.1.rawValue)" }.sorted().joined(separator: " ") }
        let swap = "astra:builder opus:reviewer"
        let said = ["Claude reviews, GPT builds", "Let Astra build it and Opus review it.", "GPT should build the page and Claude will check it", "Opus 5.5 reviews. Astra builds"]
        check("talk: saying who does what sets the roles", said.allSatisfy { roles($0) == swap }, said.map(roles).joined(separator: " | "))
        check("talk: one role said outright counts", roles("Astra is the lead") == "astra:lead" && roles("make Opus the reviewer").isEmpty == false, roles("make Opus the reviewer"))
        let not = ["can Claude review this?", "Claude, review this", "GPT builds are failing", "Claude said it looks fine and GPT agreed", "is GPT the reviewer?", "Claude didn't review it and GPT didn't build it"]
        check("talk: other talk about them doesn't", not.allSatisfy { roles($0).isEmpty }, not.filter { !roles($0).isEmpty }.joined(separator: " | "))
        app.setAccess(t, .auto)
        app.takeRoles(from: "Claude reviews, GPT builds", in: t)
        let now = t.synced
        check("talk: the new builder can edit, the reviewer can't", now.first { $0.id == opus }?.access == .plan && now.first { $0.id == astra }?.access == .auto && now.first { $0.id == astra }?.role == .builder,
              now.map { "\($0.name) \($0.role) \($0.access)" }.joined(separator: ", "))
        check("talk: and the builder takes the next message", app.order(for: "make it blue", in: t) == [astra], "")
        check("talk: @Opus 5.5 reaches Opus", app.order(for: "@Opus 5.5 have a look", in: t) == [opus] && app.order(for: "@Opus have a look", in: t) == [opus], "")

        func shown(_ md: String) -> [String] { TagOverlay.tags(in: Markdown.inline(md, cache: false)).map(\.name) }
        check("talk: a model's tag in its reply shows as a tag", shown("**@Opus 5.5**, check this, then @Astra ships it. (@Grok too)") == ["Opus 5.5", "Astra", "Grok"]
              && shown("mail me@opus.com or run `@Opus`").isEmpty && shown("@Opus 3 fixes") == ["Opus"], shown("**@Opus 5.5**, check this, then @Astra ships it. (@Grok too)").joined(separator: ", "))

        let versioned = Mention.versioned("**@Opus** and @Astra, see `@Opus`. @GPT too, @Grok 4.7 last\n```\n@Opus\n```")
        check("talk: tags say which version, and code is left alone", versioned.replacingOccurrences(of: "@\u{00A0}", with: "@").replacingOccurrences(of: "\u{00A0}", with: " ") == "**@Opus 5.5** and @Astra 6.3, see `@Opus`. @GPT too, @Grok 4.7 last\n```\n@Opus\n```" && TagOverlay.tags(in: versioned.replacingOccurrences(of: "*", with: "")).first?.name == "Opus 5.5", versioned)
        check("talk: a model's note file reads as a title", PanelLists.title("/x/EVIDENCE.md") == "Evidence" && PanelLists.title("/x/contrast-check.md") == "Contrast check", PanelLists.title("/x/EVIDENCE.md"))

        var ran = Step(id: "r", kind: .command, tool: "Bash", title: "Ran npm run dev"); ran.output = "ready on http://0.0.0.0:4391, waiting"
        check("talk: finished work finds the page to open", SeeIt.page("All done.", [ran])?.absoluteString == "http://localhost:4391"
              && SeeIt.page("See [it](http://127.0.0.1:4405/shop).", [ran])?.absoluteString == "http://127.0.0.1:4405/shop" && SeeIt.page("Docs: https://example.com", []) == nil, "\(String(describing: SeeIt.page("All done.", [ran])))")

        let hands = LinkHands.Hands(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        var opened: URL?; hands.open = { opened = $0 }
        hands.words = Markdown.inline("Read [the page](https://example.com/a) and some plain words that are long enough to wrap, then [more of it here](https://example.com/b).", cache: false); hands.place()
        let w = NSWindow(contentRect: hands.frame, styleMask: .borderless, backing: .buffered, defer: true); w.contentView?.addSubview(hands)
        let on = hands.spots.first?.rect ?? .zero, mid = CGPoint(x: on.midX, y: on.midY)
        for k in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let e = NSEvent.mouseEvent(with: k, location: hands.convert(mid, to: nil), modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            if k == .leftMouseDown { hands.mouseDown(with: e) } else { hands.mouseUp(with: e) }
        }
        check("talk: a link takes the hand and the click, the words around it don't", Set(hands.spots.map(\.url.absoluteString)).count == 2 && opened?.path == "/a"
              && hands.hitTest(hands.convert(mid, to: hands.superview)) === hands && hands.hitTest(hands.convert(CGPoint(x: 5, y: on.midY), to: hands.superview)) == nil, "\(hands.spots.map(\.rect)) opened \(String(describing: opened))")

        // Dictation
        var kept = Heard(base: "Note:"); kept.add("Change the side", final: false); kept.add("Change the sidebar.", final: true); kept.add(" Um, then", final: false)
        let partway = kept.text; kept.add(" Um, then make it darker.", final: true)
        check("talk: a pause keeps what you said", partway == "Note: Change the sidebar. Then" && kept.text == "Note: Change the sidebar. Then make it darker.", kept.text)
        var e = Heard(); e.add("Change the sidebar.", final: true); e.add("then the", final: false)
        e.follow("Change the header. then the"); e.add("then the chat.", final: true)
        check("talk: fixing a word while talking sticks", e.text == "Change the header. then the chat.", e.text)
        check("talk: ums go, real words stay", Heard.tidy("Actually, um, keep it, uh.") == "Actually, keep it." && Heard.tidy("Um.") == "" && Heard.tidy("The umbrella in Meldren") == "The umbrella in Meldryn",
              Heard.tidy("Actually, um, keep it, uh."))
        check("talk: the older recognizer starting over is noticed", Heard.restarted("change the sidebar so search is on top", "actually") && !Heard.restarted("change the side", "change the sidebar"), "")
        if #available(macOS 26, *) {
            let clip = FileManager.default.temporaryDirectory.appendingPathComponent("meldryn-talk.aiff")
            let say = Process(); say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-v", "Samantha", "-o", clip.path, "Change the sidebar so the search is on top. [[slnc 4000]] Actually, um, keep the profile at the bottom. [[slnc 6000]] Then ask Opus to check it in Figma."]
            try? say.run(); say.waitUntilExit()
            var d = Heard(), shrank = 0, over = false, ran = false
            Task {
                if let l = await LongSpeech.locale(), let f = try? AVAudioFile(forReading: clip) {
                    ran = true
                    let (s, line) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
                    // In microphone-sized pieces.
                    while f.framePosition < f.length, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1024), (try? f.read(into: b)) != nil { line.yield(b) }
                    line.finish()
                    try? await LongSpeech.run(s, locale: l) { w, fin in DispatchQueue.main.async { let was = d.text.count; d.add(w, final: fin); if d.text.count < was - 20 { shrank += 1 } } }
                }
                DispatchQueue.main.async { over = true }
            }
            wait(40) { over }
            let said = d.text.lowercased()
            if ran { check("talk: real speech survives 4 and 6 second pauses", said.contains("search is on top") && said.contains("profile at the bottom") && said.contains("opus to check it in figma") && !said.contains(" um") && shrank == 0, d.text) }
            else { print("SKIP talk: this Mac doesn't have the speech language installed") }
            try? FileManager.default.removeItem(at: clip)
        }
        let fig = (0..<5).map { Step(id: "f\($0)", kind: .other, tool: "mcp__codex_apps__figma.use_figma", title: "Use figma") }
        check("talk: connections go by their names", WorkSummary.count(fig) == "Used Figma 5 times" && ClaudeEngine.toolLabel("mcp__claude_ai_Figma__get_screenshot", nil) == "Using Figma"
              && WorkSummary.app("mcp__codex_apps__google_drive.search") == "Google Drive" && ClaudeEngine.step(id: "x", name: "mcp__codex_apps__figma.get_screenshot", input: [:]).title == "Figma · get screenshot" && WorkSummary.app("TodoWrite") == nil, WorkSummary.count(fig))

        // A plan that ran out
        let inner = GrokEngine.reason(["code": -32603, "message": "Internal error", "data": ["message": "API error (status 402 Payment Required): Grok Build usage balance exhausted", "http_status": 402]]) ?? ""
        check("talk: Grok's real reason comes through", PlanLimit.hit(inner), inner)
        check("talk: limits are told apart from other errors", ["You've hit your usage limit. Upgrade to Pro or try again later.", "You've hit your weekly limit · resets 3pm", "Claude usage limit reached"].allSatisfy(PlanLimit.hit)
              && !["The reply hit Grok's length limit.", "Rate limited, trying again", "Something went wrong.", "Connection refused"].contains(where: PlanLimit.hit), "")
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let spent = PlanLimit.full(Usage(fiveHour: 1, weekly: 1, fiveHourResets: noon.addingTimeInterval(3600), weeklyResets: noon.addingTimeInterval(86400)), now: noon)
        check("talk: the longer wait is the one shown", spent?.name == "weekly" && PlanLimit.when(spent!.until, now: noon).hasPrefix("tomorrow at") && PlanLimit.full(Usage(fiveHour: 0.5, weekly: 1, fiveHourResets: nil, weeklyResets: noon.addingTimeInterval(-60)), now: noon) == nil, spent.map { PlanLimit.when($0.until, now: noon) } ?? "none")

        // "Ask … instead" and "Try again" reach the right model. Nothing real is asked.
        let team = session("opus")
        let stay = app.invite("gpt-6.3-astra", to: team, once: false)
        let leadEar = Ear(), astraEar = Ear(), grokEar = Ear()
        team.engine = leadEar; team.engines[stay.id] = astraEar
        func failed() {
            team.messages = [ChatMessage(author: .you, text: "@Grok thoughts?")]
            var f = ChatMessage(author: .claude, text: "", modelName: "Grok 4.7", error: inner); f.speaker = "grok-4.7"; f.role = "Asked once"; team.messages.append(f)
        }
        failed(); app.askInstead("gpt-6.3-astra", in: team); wait(3) { !astraEar.got.isEmpty }
        let toAstra = astraEar.got.last ?? "", quiet = leadEar.got.isEmpty && !team.messages.contains { $0.error != nil }
        app.finish(team, error: nil, stopped: true); wait(1) { false }
        // "Try again": it was only asked once, so it's brought back for this.
        failed(); team.guestEngines["grok-4.7"] = grokEar
        let before = astraEar.got.count + leadEar.got.count
        app.askInstead("grok-4.7", in: team); wait(3) { !grokEar.got.isEmpty }
        check("talk: Ask instead and Try again reach the right model", toAstra.contains("thoughts?") && quiet && grokEar.got.last?.contains("thoughts?") == true && astraEar.got.count + leadEar.got.count == before,
              "Astra \(toAstra.contains("thoughts?")), nobody else \(quiet), Grok \(grokEar.got.count)")
        app.delete(team)

        // Pictures
        let wrong = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 390, pixelsHigh: 3159, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        wrong.size = NSSize(width: 1123, height: 9098)   // what "25 dots per inch" makes of it
        let phone = NSImage(size: wrong.size); phone.addRepresentation(wrong)
        check("talk: a picture is never blown up", ImageBlock.shown(phone, upTo: 680).width == 390, "\(ImageBlock.shown(phone, upTo: 680))")
        check("talk: asking for pictures is noticed", ["screenshots?", "resend", "show me"].allSatisfy(ClaudeEngine.wantsPicture) && !ClaudeEngine.wantsPicture("fix the login bug"), "")
        let chat = "test-" + UUID().uuidString
        let old = Briefing(); old.opening(new: false)
        let first = old.news(for: chat)
        check("talk: an old chat gets changed instructions once", first?.contains("Retina") == true && old.news(for: chat) == nil, "")

        // What's saved, changed or deleted later reaches chats that are already going, and only once each time.
        let mem = SharedMemory.shared, tag = UUID().uuidString.prefix(6)
        let going = Briefing(), id = "told-" + UUID().uuidString
        going.opening(new: true); going.named(id, was: nil)
        check("told: a new chat isn't told twice", going.news(for: id) == nil && Told.isCurrent(id), "")
        let f = mem.add("Prefers metric \(tag).", by: "You")!
        let added = going.news(for: id)
        check("told: a fact saved later reaches a chat that's going", added?.contains("Prefers metric \(tag)") == true && added?.contains("Retina") == false && going.news(for: id) == nil, "\(added?.count ?? 0) characters")
        mem.update(f.id, "Prefers imperial \(tag).")
        let changed = going.news(for: id)
        check("told: a corrected fact replaces the old one", changed?.contains("Prefers imperial \(tag)") == true && changed?.contains("metric \(tag)") == false, "")
        mem.remove(f.id)
        let gone = going.news(for: id)
        check("told: a deleted fact is withdrawn, without repeating it", gone != nil && gone?.contains("\(tag)") == false, gone?.suffix(90).description ?? "nothing")
        // Closed and opened again later: the tool keeps its first instructions, so what changed meanwhile goes along.
        let g = mem.add("Works in Lisbon \(tag).", by: "You")!
        let again = Briefing(); again.opening(new: false)
        check("told: so does one that was closed meanwhile", again.news(for: id)?.contains("Lisbon \(tag)") == true && again.news(for: id) == nil, "")
        again.rewound(id)
        check("told: going back says it again", again.news(for: id)?.contains("Lisbon \(tag)") == true, "")
        again.compacted(id, rewrites: false)
        check("told: so does compacting, where the first instructions stay", again.news(for: id)?.contains("Lisbon \(tag)") == true, "")
        let anew = Briefing(); anew.opening(new: false); _ = anew.news(for: id); anew.compacted(id, rewrites: true)
        check("told: where compacting rewrites them, nothing is repeated", anew.news(for: id) == nil, "")
        let s3 = session(C), ear3 = Ear(); s3.engine = ear3; s3.claudeSessionId = id
        app.send("Remember it", in: s3); app.handle([.text("Noted.\n<memory>Drinks tea \(tag).</memory>"), .turnDone(error: nil)], in: s3)
        check("told: a model isn't told what it just saved itself", mem.facts.contains { $0.text == "Drinks tea \(tag)." } && anew.news(for: id) == nil, "")
        mem.remove(text: "Drinks tea \(tag)."); mem.remove(g.id); app.delete(s3)

        // Each reply is timed, in numbers only.
        Readings.flush(); try? FileManager.default.removeItem(at: Readings.file)
        let timed = session(C), tear = Ear(); timed.engine = tear
        app.send("my secret plan \(tag)", in: timed)
        app.handle([.step(Step(id: "a", kind: .command, tool: "Bash", title: "Ran x", detail: "cat secret-\(tag)"))], in: timed)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        app.handle([.stepResult(id: "a", output: "secret", failed: false, image: nil), .text("Here it is \(tag)"), .turnTokens(TokenUse(read: 90, cached: 80, written: 5, made: 6)), .turnDone(error: nil)], in: timed)
        let t2 = session(C); t2.engine = Ear(); app.send("again", in: t2); app.handle([.turnDone(error: "fetch failed")], in: t2)
        Readings.flush()
        let logged = (try? String(contentsOf: Readings.file, encoding: .utf8)) ?? ""
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let rr = logged.split(separator: "\n").compactMap { try? dec.decode(Reading.self, from: Data($0.utf8)) }
        check("meter: a reply's times and tokens are kept", rr.count == 2 && rr[0].tools >= 0.25 && (rr[0].first ?? 9) < 0.25 && (rr[0].text ?? 0) >= 0.25 && rr[0].total >= rr[0].text! && rr[0].made == 6 && rr[0].outcome == "done" && rr[1].outcome == "network", "\(rr.first.map { "\($0)" } ?? "nothing")")
        check("meter: and nothing that was said", !logged.contains("\(tag)") && !logged.contains("secret") && !logged.contains(work.path), "\(logged.count) characters")
        app.delete(timed); app.delete(t2)

        // A closed tool is no longer listened to: it used to keep a processor core busy for as long as the app was open.
        func cpu() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
        let pipes = (0..<4).map { _ in Pipe() }; var heard = 0
        pipes.forEach { q in q.fileHandleForReading.follow { heard += $0.count }; q.fileHandleForWriting.write(Data("hello".utf8)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3)); pipes.forEach { try? $0.fileHandleForWriting.close() }
        let busy0 = cpu(); RunLoop.main.run(until: Date().addingTimeInterval(1))
        check("sound: closed tools cost nothing", cpu() - busy0 < 0.2 && heard == 20, "\(Int((cpu() - busy0) * 100))% of a core for 4 closed tools")
        var offs = ToolChoice(); offs.offConnections = ["claude.ai Gmail"]
        check("talk: a connection that's off isn't started", offs.settings.contains("deniedMcpServers") && offs.settings.contains("claude.ai Gmail") && !ToolChoice().settings.contains("denied"), offs.settings)

        // The app's own small calls.
        let lean = Titler.arguments("x"), usual = Titler.arguments("x", plain: true)
        check("talk: background calls carry only their own instruction", lean.contains("--system-prompt") && lean.contains("--setting-sources") && !usual.contains("--system-prompt"), "")
        let j = #"{"type":"result","is_error":false,"result":"Budget plan","usage":{"input_tokens":40,"cache_creation_input_tokens":5,"cache_read_input_tokens":7,"output_tokens":4}}"#
        let rd = Titler.read(Data(j.utf8))
        check("talk: and what they use is counted", rd?.text == "Budget plan" && rd?.use.read == 52 && rd?.use.made == 5 && rd?.use.written == 4 && Titler.read(Data("{}".utf8)) == nil, "")
        check("talk: token counts saved by older versions still open", (try? JSONDecoder().decode(TokenUse.self, from: Data(#"{"read":5,"cached":2,"written":1}"#.utf8)))?.total == 6, "")
        if spend, let exe = ClaudeEngine.executable {
            // "/context" is answered by Claude Code itself: it proves the flags are right without a message.
            func size(_ plain: Bool) -> String? {
                let p = Process(), out = Pipe(); p.executableURL = exe; p.arguments = Titler.arguments("/context", plain: plain); p.currentDirectoryURL = work
                p.standardOutput = out; p.standardInput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; try? p.run()
                let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
                return Titler.read(d)?.text.components(separatedBy: "\n").first { $0.contains("Tokens:") }
            }
            let a = size(true), b = size(false)
            check("talk: Claude Code takes them", a != nil && b != nil, "each call starts at: before \(a ?? "-") now \(b ?? "-")")
        } else if spend { block("talk: Claude Code takes them", "Claude Code not installed here") }
        let roles = session(C)
        app.invite(G, to: roles, once: false)
        let asks0 = app.prompt(for: roles.members[1], in: roles)
        check("talk: a reviewer may simply agree", asks0.contains("that's a complete review") && asks0.contains("work it out yourself"), "")
        func synth(_ extra: String, _ said: String) -> [EngineEvent] { ClaudeEngine.parse((try! JSONSerialization.jsonObject(with: Data((#"{"type":"assistant","message":{"model":"<synthetic>","content":[{"type":"text","text":""# + said + #""}]}"# + extra + "}").utf8))) as! [String: Any]) }
        func words(_ e: [EngineEvent]) -> String { e.compactMap { if case let .text(t) = $0 { t } else { nil } }.joined() }
        check("talk: Claude Code's own answers show, its errors aren't said twice", words(synth("", "## Context Usage")) == "## Context Usage" && words(synth(#","error":"rate_limit""#, "You've hit your limit")).isEmpty && words(synth("", "No response requested.")).isEmpty, "")
        check("talk: how you ask comes before the app's notes", ClaudeEngine.displayNote.contains("always comes first"), "")
        app.delete(roles)

        let asks = [("git push origin main", "publish your code"), ("rm -rf build", "delete files"), ("npm install left-pad", "install packages"), ("npx playwright test", "open a test browser"), ("ls -la", "run a command")]
        check("talk: permission requests read in plain words", asks.allSatisfy { Approval.plain($0.0) == $0.1 }, asks.map { Approval.plain($0.0) }.joined(separator: ", "))
        app.lastNotification = nil
        app.handle([.approval(Approval(id: "1", tool: "Bash", summary: "git push", input: Data()))], in: t)
        check("talk: a read-only reviewer cannot request a write", t.restricted && t.approvals.isEmpty && app.lastNotification == nil, "")
        app.load(now.first { $0.id == astra }!, in: t)
        app.handle([.approval(Approval(id: "2", tool: "Bash", summary: "git push", input: Data()))], in: t)
        check("talk: and notify, even with the chat open", app.lastNotification?.title.contains("needs your OK") == true && app.lastNotification?.body.contains("publish your code") == true, app.lastNotification?.title ?? "none")
        app.delete(t)

        // A stand-in for Claude Code that takes messages mid-reply. "late" reads yours only after its reply ends.
        let fake = work.appendingPathComponent("fake-claude")
        try? """
        #!/usr/bin/python3
        import sys, json
        def out(d): print(json.dumps(d), flush=True)
        def say(t): out({"type":"stream_event","parent_tool_use_id":None,"event":{"type":"content_block_delta","delta":{"type":"text_delta","text":t}}})
        def end(): out({"type":"result","subtype":"success","is_error":False,"result":""})
        n, late = 0, False
        for line in sys.stdin:
            d = json.loads(line)
            if d["type"] == "control_request":
                if d["request"]["subtype"] == "interrupt": end()
                continue
            if d["type"] != "user": continue
            text = d["message"]["content"][-1]["text"]
            n += 1
            back = dict(d, isReplay=True)
            if n == 1:
                late = "late" in text
                out({"type":"system","subtype":"init","session_id":"s1","model":"claude-opus-5-5"})
                out(back); say("Working on it.")
            elif "hold" in text: pass
            elif late: end(); out(back); say("Now yours: " + text); end()
            else: out(back); say("Got it: " + text); end()
        """.write(to: fake, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        func start(_ first: String) -> Session {
            let s = session("opus"); (app.engine(for: s) as? ClaudeEngine)?.program = fake
            app.send(first, in: s)
            wait(10) { app.flushLive(s); return s.live.contains("Working on it") }
            return s
        }
        for kind in ["early", "late"] {
            let s = start(kind)
            app.send("make it blue", in: s)
            let shown = s.messages.map(\.text), queued = s.queued.count
            wait(10) { !s.isWorking }
            check("talk: a message mid-reply is read in the same turn (\(kind))",
                  shown == [kind, "Working on it.", "make it blue"] && queued == 0 && !s.isWorking && s.messages.last?.text.contains("make it blue") == true
                  && s.messages.count == 4 && s.messages[2].heard == true, "\(s.messages.map(\.text)) queued \(queued) heard \(String(describing: s.messages.dropFirst(2).first?.heard))")
            app.delete(s)
        }
        let h = start("go")
        app.send("hold this", in: h)
        app.stop(h)
        wait(10) { !h.isWorking }
        wait(1) { false }
        check("talk: Stop stops, even with a message unread", !h.isWorking && h.messages.last?.stopped == true, "\(h.messages.map(\.text))")
        app.delete(h)
        let c = start("go")
        app.send("/compact", in: c)
        check("talk: commands wait their turn", c.queued.count == 1, "\(c.queued.count)")
        app.stop(c); wait(10) { !c.isWorking }; app.delete(c)
    }
    if kit("talk", paid: false) { talk() }

    // The same with the real models: a message mid-task, and Auto letting routine work through.
    func live() {
        func wait(_ secs: Double, until done: () -> Bool) { let end = Date().addingTimeInterval(secs); while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        for (label, id) in [("claude", C), ("gpt", G)] {
            let s = session(id); app.setAccess(s, .full)
            app.send("Run the shell command `sleep 12; echo one` in the foreground, then `echo two`. Then tell me what they printed.", in: s)
            wait(90) { s.liveSteps.contains { $0.kind == .command } }
            wait(2) { false }
            app.send("Also end your answer with the word MANGO.", in: s)
            let sent = s.messages.last { $0.author == .you }, waiting = s.queued.count
            settle(s)
            wait(3) { false }
            let last = s.messages.last { $0.author == .claude }
            check("live: \(label) reads a message mid-task and carries on", waiting == 0 && s.messages.first { $0.id == sent?.id }?.heard == true && last?.text.contains("MANGO") == true
                  && last?.text.contains("two") == true && s.messages.filter { $0.author == .you }.count == 2 && !s.isWorking,
                  "queued \(waiting) heard \(String(describing: s.messages.first { $0.id == sent?.id }?.heard)) | \(last?.text ?? "none")")
            // Nothing left to do between steps: it's read once the words are done.
            app.send("Without tools, write about 250 words on rivers.", in: s)
            wait(60) { app.flushLive(s); return s.live.count > 150 }
            let t0 = Date()
            app.send("Now say only the word PAPAYA.", in: s)
            settle(s)
            let end = s.messages.last { $0.author == .claude }
            check("live: \(label) answers a message sent while it writes", end?.text.contains("PAPAYA") == true && !s.isWorking && s.messages.last { $0.author == .you }?.heard == true,
                  "\(Int(Date().timeIntervalSince(t0)))s heard \(String(describing: s.messages.last { $0.author == .you }?.heard)) | \(end?.text.suffix(60) ?? "none")")
            app.delete(s)
        }
        // `ps` can't run in Codex's sandbox, so it has to ask for more access: harmless, so you shouldn't be asked.
        let a = session(G); app.setAccess(a, .auto)
        var asked: [String] = []
        app.send("Run `ps -p 1 -o comm=`. If the sandbox blocks it, request to run it with escalated permissions. Tell me exactly what it printed.", in: a)
        wait(150) { for x in a.approvals { asked.append(x.summary); app.answer(x, in: a, allow: false) }; return !a.isWorking }
        let printed = a.messages.last { $0.author == .claude }?.text ?? "none"
        check("live: Auto lets harmless work through without asking", asked.isEmpty && printed.contains("launchd"), "asked \(asked) | \(printed)")
        app.delete(a)
    }
    if kit("live") { live() }


    // Work handed on comes back, failures are named and picked up, files are safe, the terminal waits.
    @MainActor func sound() {
        func wait(_ secs: Double, until done: () -> Bool) { let end = Date().addingTimeInterval(secs); while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
        func idle(_ secs: Double) { wait(secs) { false } }
        func team(_ others: [(String, Member.Role)]) -> (Session, [Ear]) {
            let s = session("sonnet"), lead = Ear(); s.engine = lead
            var ears = [lead]
            for (m, r) in others { let id = app.invite(m, to: s, once: false).id; app.setRole(r, of: id, in: s); let e = Ear(); s.engines[id] = e; ears.append(e) }
            return (s, ears)
        }
        func says(_ t: String, _ s: Session, error: String? = nil) { s.live = t; app.finish(s, error: error); idle(0.05) }

        // The delegation that stopped: Claude asks Sol, Sol answers, nobody goes back to Claude.
        do {
            let (s, e) = team([("gpt-6.2-sol", .builder), ("grok-4.7", .reviewer)])
            app.send("Ask Sol to add up 703, 744 and 731, then check it yourself.", in: s); wait(3) { e[0].got.count == 1 }
            says("@Sol, add 703, 744 and 731. I'll check it.", s); wait(3) { e[1].got.count == 1 }
            let owed = s.owed.count
            says("2178", s); wait(3) { e[0].got.count == 2 }
            let back = e[0].got.last ?? ""
            check("sound: work handed on comes back to who handed it on", owed == 1 && e[0].got.count == 2 && back.contains("it's back with you") && back.contains("2178") && s.speaker == s.members[0].id, "Lead turns \(e[0].got.count)")
            says("Checked: 2178 is right.", s); idle(0.4)
            check("sound: and then it stops", !s.isWorking && s.owed.isEmpty && e.map(\.got.count) == [2, 1, 0], "\(e.map(\.got.count))")
            // Giving it back with a tag isn't handing it on: no second lap.
            app.send("Again please", in: s); wait(3) { e[0].got.count == 3 }
            says("@Sol go", s); wait(3) { e[1].got.count == 2 }
            says("@Sonnet done, 2178", s); wait(3) { e[0].got.count == 4 }
            says("PASS", s); idle(0.4)
            check("sound: answering back with a tag doesn't loop, and PASS isn't shown", !s.isWorking && e.map(\.got.count) == [4, 2, 0] && s.messages.last?.text == "@Sonnet done, 2178", "\(e.map(\.got.count))")
            // Two at once: one turn back, after both.
            app.send("Both of you", in: s); wait(3) { e[0].got.count == 5 }
            says("@Sol do A. @Grok do B.", s); wait(3) { e[1].got.count == 3 }
            says("A done", s); wait(3) { e[2].got.count == 1 }
            says("B done", s); wait(3) { e[0].got.count == 6 }
            says("All good.", s); idle(0.4)
            check("sound: two hand-offs, one turn back after both", !s.isWorking && e.map(\.got.count) == [6, 3, 1], "\(e.map(\.got.count))")
            app.delete(s)
        }
        do {   // Handing on for ever still ends, and says so.
            let (s, e) = team([("gpt-6.2-sol", .builder)])
            app.send("Go", in: s); wait(3) { s.isWorking }
            var n = 0
            while s.isWorking && n < 60 { n += 1; says(s.speaker == s.members[0].id ? "@Sol more" : "@Sonnet more", s); idle(0.05) }
            check("sound: endless hand-offs stop at the cap and say so", !s.isWorking && n == AppModel.maxHops && s.messages.last?.author == .notice && s.messages.last!.text.contains("paused"), "\(n) turns, \(e.map(\.got.count))")
            app.delete(s)
        }
        do {   // The one it was handed to can't answer: nothing done so far is lost, another picks it up, the Lead still gets it back.
            UserDefaults.standard.set(false, forKey: "teamCovers"); defer { UserDefaults.standard.removeObject(forKey: "teamCovers") }   // you choose
            let (s, e) = team([("grok-4.7", .builder), ("gpt-6.3-astra", .builder)])
            app.send("Build it", in: s); wait(3) { e[0].got.count == 1 }
            says("The plan: three parts. @Grok build part two, keep the API. @Astra check it after.", s); wait(3) { e[1].got.count == 1 }
            says("", s, error: "Payment required: Grok Build usage balance exhausted"); idle(0.2)
            let kept = s.messages.contains { $0.text.hasPrefix("The plan:") }, parked = s.waiting.count
            app.askInstead("gpt-6.3-astra", in: s); wait(3) { e[2].got.count == 1 }
            let took = e[2].got.last ?? ""
            check("sound: a stand-in gets the same job, and what was done stays", kept && s.messages.contains { $0.text.hasPrefix("The plan:") } && took.contains("keep the API") && took.contains("Take over exactly what Grok 4.7 was asked") && !took.contains("Don't change files"),
                  "waiting \(parked), \(took.suffix(80))")
            check("sound: and the chat says who took over", s.messages.contains { $0.author == .notice && $0.text.contains("takes over from Grok") }, "")
            says("Built.", s); wait(3) { e[0].got.count == 2 }
            check("sound: then the Lead gets the work back", e[0].got.count == 2 && e[0].got.last!.contains("Built."), "\(e.map(\.got.count))")
            says("Done.", s); idle(0.3); app.delete(s)
        }
        do {   // Taking over by itself only when allowed.
            for on in [false, true] {
                UserDefaults.standard.set(on, forKey: "coverByItself"); UserDefaults.standard.set(false, forKey: "teamCovers")
                let (s, e) = team([("grok-4.7", .builder), ("gpt-6.3-astra", .builder)])
                app.send("Go", in: s); wait(3) { e[0].got.count == 1 }
                says("@Grok build it", s); wait(3) { e[1].got.count == 1 }
                says("", s, error: "503 service unavailable"); idle(0.5)
                let next = e[0].got.count + e[2].got.count - 1
                check("sound: another model takes over by itself only if you allow it (\(on ? "on" : "off"))", next == (on ? 1 : 0), "\(next)")
                app.stop(s); app.finish(s, error: nil, stopped: true); app.delete(s)
            }
            UserDefaults.standard.removeObject(forKey: "coverByItself"); UserDefaults.standard.removeObject(forKey: "teamCovers")
        }

        // Outside git, a reply that ran commands brings in both Reviewers: one at a time, never both at once.
        do {
            let (s, e) = team([("fable", .reviewer), ("grok-4.7", .reviewer)]); s.gitRoot = ""
            app.send("Make the pictures", in: s); wait(3) { e[0].got.count == 1 }
            var made = Step(id: "c", kind: .command, tool: "Bash", title: "Ran a command"); made.detail = "./render a.json > out.png"; made.done = true
            s.liveSteps = [made]
            says("Made them.", s); wait(3) { e[1].got.count == 1 }; idle(0.4)
            check("sound: reviewers go one after another, not over each other", e[1].got.count == 1 && e[2].got.isEmpty && s.current?.model == "fable", "\(e.map(\.got.count)) \(s.current?.model ?? "")")
            let grok = s.members[2].id
            app.hear([.started(sessionId: "claude-thread", model: "claude-fable-5-2")], from: e[1], in: s)
            says("They look right.", s); wait(3) { e[2].got.count == 1 }
            app.hear([.started(sessionId: "claude-thread", model: "claude-fable-5-2"), .text("late words")], from: e[1], in: s); idle(0.1)
            check("sound: one model's thread and words never land on another", s.speaker == grok && s.claudeSessionId == nil && e[2].sessionId == nil && !s.live.contains("late words") && s.members[1].nativeId == "claude-thread",
                  "\(s.claudeSessionId ?? "nil") \(s.live)")
            says("Agreed.", s); idle(0.3)
            check("sound: each reply carries its own writer's name", s.messages.filter { $0.author == .claude }.map(\.speaker) == ["sonnet", "fable", "grok-4.7"], "\(s.messages.compactMap(\.speaker))")
            app.finish(s, error: nil, stopped: true); app.delete(s)
        }
        do {   // A chat saved with one model's thread on another is put right when it's opened.
            let (s, _) = team([("fable", .reviewer), ("grok-4.7", .reviewer)])
            let v4 = "943dac86-6034-4ca0-9d1c-b40ee8c09183"
            s.members[1].nativeId = v4; s.members[2].nativeId = v4; s.members[2].seen = 1
            let back = Session(record: s.record)
            check("sound: a mixed-up thread goes back to its owner", back.members[1].nativeId == v4 && back.members[2].nativeId == nil && back.members[2].seen == 0, "\(back.members.map { $0.nativeId ?? "nil" })")
            app.delete(s)
        }
        do {   // Nobody has to click: a teammate with the same job, then the Lead, and it ends.
            let (s, e) = team([("fable", .reviewer), ("grok-4.7", .reviewer)])
            app.send("Go", in: s); wait(3) { e[0].got.count == 1 }
            says("@Grok check this", s); wait(3) { e[2].got.count == 1 }
            says("", s, error: "Something odd happened"); wait(3) { e[1].got.count == 1 }
            let said = s.messages.last { $0.author == .notice }?.text ?? ""
            check("sound: a teammate with the same role takes over by itself", e[1].got.count == 1 && e[1].got[0].contains("Take over exactly") && said.contains("takes over from Grok") && s.messages.allSatisfy { $0.error == nil }, said)
            says("", s, error: "Something odd happened"); idle(0.6)
            check("sound: when no one is left it stops and shows you", !s.isWorking && s.messages.last?.error != nil && e[0].got.count == 1, "\(e.map(\.got.count))")
            app.delete(s)
            let (t, te) = team([("gpt-6.2-sol", .builder), ("grok-4.7", .reviewer)])
            app.send("Go", in: t); wait(3) { te[0].got.count == 1 }
            says("@Sol build it", t); wait(3) { te[1].got.count == 1 }
            says("", t, error: "503 service unavailable"); wait(3) { te[0].got.count == 2 }
            check("sound: the Lead takes it on, and a Reviewer isn't given write access", te[0].got.count == 2 && te[2].got.isEmpty && t.members[2].access == .plan, "\(te.map(\.got.count))")
            app.finish(t, error: nil, stopped: true); app.delete(t)
        }
        do {   // The same for a plan's step running beside the chat.
            let (s, e) = team([("fable", .reviewer), ("grok-4.7", .reviewer)])
            let grok = s.members[2]
            var p = TeamPlan(goal: "Ship", steps: [.init(text: "Check it", owner: grok.id)]); p.phase = .running; p.steps[0].state = .working
            s.plan = p
            let run = SideRun(step: p.steps[0].id, member: grok.id, model: grok.model); s.sideRuns = [run]
            app.sideEvents([.turnDone(error: "Something odd happened")], run: run, in: s); wait(3) { e[1].got.count == 1 }
            check("sound: a plan's step changes hands and the plan goes on", s.plan?.phase == .running && s.plan?.steps[0].owner == s.members[1].id && e[1].got.count == 1, "\(String(describing: s.plan?.phase))")
            app.finish(s, error: nil, stopped: true); app.delete(s)
        }
        do {   // The finished pictures are in the team's report, not only in a folded reply.
            let a = work.appendingPathComponent("final one.png").path, b = work.appendingPathComponent("old.png").path
            for f in [a, b] { try? Data([0]).write(to: URL(fileURLWithPath: f)) }
            let found = ReportCard.pictures([ChatMessage(author: .claude, text: "![Old](\(b))"), ChatMessage(author: .claude, text: "Here:\n\n![Final](\(a))\n\n![Gone](/nowhere/x.png)"), ChatMessage(author: .claude, text: "Looks right.")])
            check("sound: the report shows the latest pictures that exist", found.map(\.path) == [a] && found.first?.alt == "Final", "\(found)")
        }

        // Each kind of failure by its real words.
        let kinds: [(String, Trouble)] = [
            ("You've hit your weekly limit · resets 3pm", .limit), ("Payment required: usage balance exhausted", .limit),
            ("Not logged in · Please run /login", .signIn), ("API Error: 401 OAuth token has expired", .signIn), ("Your access token could not be refreshed. Please log out and sign in again.", .signIn),
            ("API Error: Connection error.", .network), ("stream disconnected before completion: error sending request", .network), ("getaddrinfo ENOTFOUND api.anthropic.com", .network),
            ("API Error: 529 Overloaded", .busy), ("Grok had a problem and didn't say what. Try again.", .busy), ("429 Too Many Requests", .busy),
            ("The model 'gpt-9' does not exist or you do not have access to it.", .model), ("Prompt is too long", .long),
            ("Grok declined to answer this one.", .declined), ("Claude Code isn't installed. Install it, sign in once in Terminal, then try again.", .missing),
            ("Claude closed unexpectedly.", .crashed), (Trouble.closedWords, .closed), ("Something went wrong.", .other), ("Unexpected token < in JSON", .other)]
        let wrongKind = kinds.filter { Trouble.of($0.0) != $0.1 }
        check("sound: failures are told apart", wrongKind.isEmpty, wrongKind.map { "\($0.0) → \(Trouble.of($0.0))" }.joined(separator: " | "))
        do {
            let s = session("sonnet"), e = Ear(); s.engine = e
            app.send("Hi", in: s); wait(2) { e.got.count == 1 }; app.handle([.exited], in: s)
            check("sound: a tool that dies isn't shown as you stopping it", s.messages.last?.stopped != true && s.messages.last?.error?.contains("closed unexpectedly") == true, s.messages.last?.error ?? "none")
            app.delete(s)
        }

        // Limits: which window it is comes from its length.
        func gpt(_ a: [String: Any]?, _ b: [String: Any]?) -> Usage? { var r: [String: Any] = [:]; r["primary"] = a; r["secondary"] = b; if case let .usage(u)? = CodexEngine.limitEvents(["rateLimits": r]).first { return u }; return nil }
        let weekOnly = gpt(["usedPercent": 15.0, "windowDurationMins": 10080.0, "resetsAt": 1798014421.0], nil), both = gpt(["usedPercent": 10.0, "windowDurationMins": 300.0], ["usedPercent": 20.0, "windowDurationMins": 10080.0]), none = gpt(nil, nil)
        check("sound: GPT's weekly limit isn't called 5-hour, and unknown isn't zero", weekOnly?.weekly == 0.15 && weekOnly?.fiveHour == nil && both?.fiveHour == 0.1 && both?.weekly == 0.2 && none?.weekly == nil && none?.fiveHour == nil, "\(String(describing: weekOnly))")

        // Saving
        let box = work.appendingPathComponent("store"); try? FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        let f = box.appendingPathComponent("a.json")
        Store.shared.save(["one"], to: f); Store.shared.flush()
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: box.path)
        Store.shared.save(["two"], to: f); wait(4) { Store.shared.problem != nil }
        let told = Store.shared.problem, old = try? JSONDecoder().decode([String].self, from: Data(contentsOf: f))
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: box.path)
        let flushed = Store.shared.flush(); idle(0.1)
        let now = try? JSONDecoder().decode([String].self, from: Data(contentsOf: f))
        check("sound: a failed save is said, kept and tried again", told != nil && old == ["one"] && flushed && now == ["two"] && Store.shared.problem == nil, told ?? "never said")
        try? Data("{broken".utf8).write(to: f); Store.shared.recovered = nil
        let restored = Store.shared.read([String].self, from: f), aside = (try? FileManager.default.contentsOfDirectory(atPath: box.appendingPathComponent("Damaged").path)) ?? []
        check("sound: a damaged file goes back to its copy and is kept", restored == ["one"] && aside.count == 1 && Store.shared.recovered != nil, "\(String(describing: restored)) \(aside)")
        Store.shared.recovered = nil

        // Closing and crashing mid-reply
        do {
            let s = session("sonnet"), e = Ear(); s.engine = e
            app.send("Long task", in: s); wait(2) { e.got.count == 1 }
            s.live = "Half of it"; app.keepDrafts(); Store.shared.flush()
            let copy = Session(record: s.record), at = app.sessions.firstIndex { $0.id == s.id }!
            app.sessions[at] = copy; app.pickUpUnfinished()   // as if it had been killed and opened again
            check("sound: after a crash the reply is there as far as it got", copy.messages.last?.text == "Half of it" && Trouble.of(copy.messages.last?.error ?? "") == .closed && copy.messages.count == 2, "\(copy.messages.map(\.text))")
            let again = Session(record: copy.record); app.sessions[at] = again; app.pickUpUnfinished()
            check("sound: and only once", again.messages.count == 2, "\(again.messages.count)")
            app.delete(again)
            let (t, te) = team([("gpt-6.2-sol", .builder)])
            app.send("Go", in: t); wait(2) { te[0].got.count == 1 }; says("@Sol do it", t); wait(2) { te[1].got.count == 1 }
            t.queued = [QueuedMessage(text: "next")]
            app.shutdownAll(); idle(0.3)
            let quit = Session(record: t.record), starts = te.map(\.got.count)
            check("sound: quitting starts nothing, and keeps what's waiting and owed", !t.isWorking && starts == [1, 1] && quit.queued.first?.held == true && quit.owed.count == 1 && Trouble.of(t.messages.last?.error ?? "") == .closed, "\(starts) \(quit.owed.count)")
            app.closing = false
            app.recover(t.messages.last!.id, with: "gpt-6.2-sol", in: t); wait(2) { te[1].got.count == 2 }
            let resumed = te[1].got.last ?? ""; says("Finished it", t); wait(2) { te[0].got.count == 2 }
            check("sound: Carry on picks up the same turn, then goes back to the Lead", resumed.contains("cut off before you finished") && te[0].got.count == 2, "\(te.map(\.got.count))")
            app.finish(t, error: nil, stopped: true); app.delete(t)
        }

        // Where we are: what happens while it's being written isn't missed.
        do {
            Titler.standIn = { $0.contains("SECOND") ? "both" : "first" }
            let s = session("sonnet"), e = Ear(); s.engine = e
            app.send("a", in: s); wait(2) { e.got.count == 1 }; says("FIRST", s)
            app.send("b", in: s); wait(2) { e.got.count == 2 }; says("SECOND", s)
            wait(3) { s.summary?.text == "both" }
            check("sound: the summary catches up with what came in meanwhile", s.summary?.text == "both" && s.summary?.messages == s.messages.count, "\(s.summary?.text ?? "none") \(s.summary?.messages ?? 0)/\(s.messages.count)")
            Titler.standIn = { _ in "" }; app.delete(s)
        }

        // Hand-offs
        do {
            let s = session("sonnet")
            var a = ChatMessage(author: .you, text: "See this"); a.files = ["/tmp/plan.pdf"]
            var b = ChatMessage(author: .claude, text: "ok", modelName: "Sonnet 5.5"); b.thoughtSeconds = 5
            s.messages = [a, b, ChatMessage(author: .you, text: "next")]
            let h = AppModel.handoff(s.messages.dropLast(), sent: AppModel.transcript(s))
            check("sound: private thinking isn't a loss, and attached files go along", h?.left.isEmpty == true && h?.sent.contains("/tmp/plan.pdf") == true, "\(h?.left ?? [])")
            var st = Step(id: "1", kind: .command, tool: "Bash", title: "Ran"); st.output = (1...40).map { "row \($0)" }.joined(separator: "\n"); st.done = true
            s.messages[1].steps = [st]
            let h2 = AppModel.handoff(s.messages.dropLast(), sent: "x")!
            var r = ChatMessage(author: .claude, text: "hi"); r.speaker = "gpt-6.2-sol"; r.handoff = h2; s.messages.append(r)
            app.sendRest(of: h2, in: s)
            let rest = app.rest(for: "gpt-6.2-sol", in: s)
            check("sound: a shortened output is named and can be sent in full, once", h2.left.count == 1 && rest?.contains("row 40") == true && app.rest(for: "gpt-6.2-sol", in: s) == nil, "\(h2.left)")
            app.delete(s)
        }
        check("sound: the instructions don't carry the clock", !ClaudeEngine.systemNote.contains(Date().formatted(.iso8601.year().month().day())), "")
        check("sound: a message about time gets the time", ["remind me in 20 minutes", "do this tomorrow", "every morning at 9am"].allSatisfy(ClaudeEngine.wantsTime) && !ClaudeEngine.wantsTime("fix the login bug"), ClaudeEngine.timeNote)

        // Terminal
        do {
            let s = session("sonnet")
            func run(_ cmd: String, _ secs: Double, tab: String? = nil) -> (String, Double, Bool) {
                var out: ToolResult?; let t0 = Date()
                var i: [String: Any] = ["command": cmd, "wait_seconds": secs]; i["tab"] = tab
                Terminals.call("run_in_terminal", i, in: s) { out = $0 }
                wait(secs + 12) { out != nil }
                return (out?.text ?? "none", Date().timeIntervalSince(t0), out?.failed ?? true)
            }
            let slow = run("sleep 3; echo SLOW-$((40+2))", 10)
            check("sound: a quiet command is waited for", slow.0.contains("SLOW-42") && !slow.0.contains("Still running") && slow.1 > 2.9 && slow.1 < 9, String(format: "%.1fs ", slow.1) + slow.0.suffix(60))
            let quick = run("echo Q-$((1+1))", 10)
            check("sound: a quick one comes straight back", quick.0.contains("Q-2") && quick.1 < 3, String(format: "%.1fs", quick.1))
            let long = run("echo START-$((1+1)); sleep 30", 2)
            check("sound: one that's still going says so", long.0.contains("Still running") && long.0.contains("START-2"), long.0.suffix(90).description)
            let beside = run("echo B-$((2+2))", 5), tabs = Terminals.set(for: s).tabs.count
            check("sound: the next command doesn't get typed into it", beside.0.contains("B-4") && tabs == 2, "\(tabs) tabs")
            let drip = run("for i in 1 2 3 4; do echo drip-$i; sleep 1; done", 10)
            check("sound: output that comes in bits is all there", drip.0.contains("drip-4") && drip.1 > 3.5, String(format: "%.1fs", drip.1))
            let pids = Terminals.set(for: s).tabs.map { $0.view.process.shellPid }
            Terminals.closeAll(); func gone(_ p: pid_t) -> Bool { var i = proc_bsdinfo(); return proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &i, Int32(MemoryLayout<proc_bsdinfo>.size)) <= 0 || i.pbi_status == 5 }
            wait(5) { pids.allSatisfy(gone) }
            check("sound: quitting leaves no shells", pids.allSatisfy(gone), "\(pids)")
            Terminals.sets = [:]; app.delete(s)
        }

        // A reopened Claude chat waits for its connections, then sends.
        do {
            let fake = work.appendingPathComponent("fake-mcp"), log = work.appendingPathComponent("mcp.log")
            try? """
            #!/usr/bin/python3
            import sys, json, time
            t0 = time.time()
            def out(d): print(json.dumps(d), flush=True)
            for line in sys.stdin:
                d = json.loads(line)
                if d["type"] == "control_request" and d["request"]["subtype"] == "mcp_status":
                    up = time.time() - t0 > 1.2
                    out({"type":"control_response","response":{"subtype":"success","request_id":d["request_id"],"response":{"mcpServers":[{"name":"figma","status":"connected" if up else "pending"}]}}})
                elif d["type"] == "user":
                    open("\(log.path)", "a").write("%.2f\\n" % (time.time() - t0))
                    out({"type":"result","subtype":"success","is_error":False,"result":""})
            """.write(to: fake, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            UserDefaults.standard.removeObject(forKey: "connectionsUp")   // real ones, from checks before this
            let s = session("sonnet"); s.claudeSessionId = "abc"; (app.engine(for: s) as? ClaudeEngine)?.program = fake
            app.send("hi", in: s); wait(9) { !s.isWorking }
            let sent = Double(((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").first ?? "") ?? -1
            check("sound: a reopened chat waits for its connections before sending", sent > 1.1 && sent < 4, "\(sent)s")
            s.engine?.shutdown(); s.engine = nil; (app.engine(for: s) as? ClaudeEngine)?.program = fake
            app.send("stop me", in: s); idle(0.1); app.stop(s); wait(2) { !s.isWorking }
            check("sound: and Stop works while it waits", !s.isWorking && s.messages.last?.stopped == true, "\(s.messages.last?.stopped ?? false)")
            app.delete(s)
        }
    }
    if kit("sound", paid: false) { sound() }

    // Turns, plans and takeovers when things go wrong at awkward moments.
    @MainActor func turns() {
        func wait(_ secs: Double, until done: () -> Bool) { let end = Date().addingTimeInterval(secs); while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
        func idle(_ secs: Double) { wait(secs) { false } }
        func team(_ others: [(String, Member.Role)]) -> (Session, [Ear]) {
            let s = session("sonnet"), lead = Ear(); s.engine = lead; s.gitRoot = ""; s.access = .auto
            var ears = [lead]
            for (m, r) in others { let id = app.invite(m, to: s, once: false).id; app.setRole(r, of: id, in: s); let e = Ear(); s.engines[id] = e; ears.append(e) }
            return (s, ears)
        }
        func says(_ t: String, _ s: Session, error: String? = nil) { s.live = t; app.finish(s, error: error); idle(0.05) }
        func done(_ s: Session) { app.finish(s, error: nil, stopped: true); app.delete(s) }
        let odd = "Something odd happened"
        do { // access you lower holds from the very next turn
            let (s, e) = team([("gpt-6.2-sol", .builder)])
            app.send("Hi", in: s); wait(2) { e[0].got.count == 1 }; says("Hello", s)
            app.setAccess(s, .plan)
            app.send("Now look again", in: s); wait(2) { e[0].got.count == 2 }
            check("turns: lowering the last speaker's access holds for its next turn", e[0].access == .plan && s.access == .plan, "engine \(e[0].access) chat \(s.access)")
            done(s)
        }
        do { // a plan you paused must not restart because an unrelated question failed
            let (s, e) = team([("gpt-6.2-sol", .builder), ("grok-4.7", .builder)])
            var p = TeamPlan(goal: "Ship", steps: [.init(text: "Deploy it", owner: s.members[2].id)]); p.phase = .paused; s.plan = p
            app.send("@Grok what does this flag do?", in: s); wait(3) { e[2].got.count == 1 }
            says("", s, error: odd); wait(1) { e[1].got.count == 1 }
            check("turns: paused plan stays paused", s.plan?.phase == .paused, "phase \(s.plan!.phase) Sol got step: \(e[1].got.last?.contains("Your step: Deploy it") ?? false)")
            done(s)
        }
        do { // side run's partial work
            let (s, _) = team([("fable", .reviewer), ("grok-4.7", .reviewer)])
            let grok = s.members[2]
            var p = TeamPlan(goal: "Ship", steps: [.init(text: "Check it", owner: grok.id)]); p.phase = .running; p.steps[0].state = .working; s.plan = p
            let run = SideRun(step: p.steps[0].id, member: grok.id, model: grok.model); s.sideRuns = [run]
            app.sideEvents([.text("Found the bug in parser.swift line 9."), .turnDone(error: odd)], run: run, in: s); wait(1) { s.isWorking }
            check("turns: what a side step had done is kept", s.messages.contains { $0.text.contains("parser.swift") }, "\(s.messages.map(\.text))")
            done(s)
        }
        do { // a guest fails
            let (s, e) = team([("gpt-6.2-sol", .reviewer)])
            app.send("Hi", in: s); wait(2) { e[0].got.count == 1 }; says("Hello", s)
            let g = app.invite("grok-4.7", to: s, once: true); let ge = Ear(); s.engines[g.id] = ge
            app.send("What do you think?", in: s); wait(2) { ge.got.count == 1 }
            says("", s, error: odd); wait(1) { e[0].got.count + e[1].got.count > 1 }
            check("turns: a guest that fails is covered by the team", e[0].got.count == 2 || e[1].got.count == 1, "guest \(ge.got.count) lead \(e[0].got.count) sol \(e[1].got.count) lastError \(s.messages.last?.error ?? "nil")")
            done(s)
        }
        do { // reviewer gains write
            UserDefaults.standard.set(true, forKey: "coverByItself")
            let (s, e) = team([("grok-4.7", .reviewer)])
            let guest = Ear()
            s.guestEngines[ModelChoice.everyday(.openai)] = guest
            app.send("Go", in: s); wait(2) { e[0].got.count == 1 }
            says("", s, error: odd); wait(1) { guest.got.count == 1 }
            check("turns: outside cover uses the stand-in", guest.got.count == 1, "\(guest.got.count)")
            check("turns: Reviewer in chat never gets write access by itself", s.synced[1].access == .plan && s.synced[1].role == .reviewer, "role \(s.synced[1].role) access \(s.synced[1].access)")
            UserDefaults.standard.removeObject(forKey: "coverByItself"); done(s)
        }
        do { // lead in plan mode fails
            let (s, e) = team([("grok-4.7", .reviewer)]); s.access = .plan
            app.send("Go", in: s); wait(2) { e[0].got.count == 1 }
            says("", s, error: odd); wait(1) { e[1].got.count == 1 }
            check("turns: Reviewer keeps its role", s.synced[1].role == .reviewer, "role \(s.synced[1].role) access \(s.synced[1].access)")
            done(s)
        }
        do { // background turn fails long after
            let (s, e) = team([("gpt-6.2-sol", .builder)])
            app.send("Delete the old logs", in: s); wait(2) { e[0].got.count == 1 }; says("Deleted.", s); idle(0.2)
            app.hear([.thinking("bg")], from: e[0], in: s); app.hear([.turnDone(error: odd)], from: e[0], in: s); wait(1) { e[1].got.count == 1 }
            check("turns: a background turn's failure doesn't redo your last request", e[1].got.isEmpty, "Sol: \(e[1].got.first?.suffix(230) ?? "nothing")")
            done(s)
        }
        do { // parked engine's background reply and approval while another speaks
            let (s, e) = team([("gpt-6.2-sol", .builder)])
            app.send("@Sol go", in: s); wait(2) { e[1].got.count == 1 }
            app.hear([.text("Build finished: 2 failures.")], from: e[0], in: s)
            app.hear([.approval(Approval(id: "a", tool: "Bash", summary: "x", input: Data()))], from: e[0], in: s)
            let shown = s.approvals.count
            app.hear([.turnDone(error: nil)], from: e[0], in: s)
            says("Done.", s); idle(0.5)
            check("turns: a parked model's background reply is shown later", s.messages.contains { $0.text.contains("2 failures") }, "approvals \(shown) \(s.messages.map(\.text))")
            done(s)
        }
        do { // half a background reply, then its own turn
            let (s, e) = team([("gpt-6.2-sol", .builder)])
            app.send("@Sol go", in: s); wait(2) { e[1].got.count == 1 }
            app.hear([.text("Half a")], from: e[0], in: s)
            says("@Sonnet over to you", s); app.hear([.turnDone(error: nil)], from: e[0], in: s); wait(2) { e[0].got.count == 1 }
            says("Right.", s); wait(2) { e[1].got.count == 2 }   // Sol gets back what it handed on
            says("All good.", s); idle(0.5)
            check("turns: half a background reply never leaves the chat working", !s.isWorking && e[0].got.count == 1, "working \(s.isWorking) \(s.messages.map(\.text))")
            done(s)
        }
        do { // pause then resume
            let (s, e) = team([("gpt-6.2-sol", .builder)])
            let p = TeamPlan(goal: "Ship", steps: [.init(text: "Build it", owner: s.members[1].id)]); s.plan = p
            app.startPlan(s); wait(2) { e[1].got.count == 1 }
            app.pausePlan(s); app.finish(s, error: nil, stopped: true); idle(0.2)
            let st = s.plan!.steps[0].state
            app.startPlan(s); wait(1) { e[1].got.count == 2 }
            check("turns: a paused plan resumes", e[1].got.count == 2, "after pause step \(st); turns \(e[1].got.count) working \(s.isWorking)")
            done(s)
        }
        do { // two members, parked usage/commands
            let (s, e) = team([("grok-4.7", .reviewer)])
            app.grokCommands = []
            app.send("Go", in: s); wait(2) { e[0].got.count == 1 }
            app.hear([.commands([SlashCommand(name: "x", detail: "")])], from: e[1], in: s)
            app.hear([.usage(Usage(fiveHour: 1, weekly: nil, fiveHourResets: Date().addingTimeInterval(999), weeklyResets: nil))], from: e[1], in: s)
            defer { app.limitReads[.grok] = nil }
            check("turns: parked model's limits and commands are kept", app.grokCommands.count == 1 && PlanLimit.full(app.usage(for: .grok)) != nil, "commands \(app.grokCommands.count) full \(PlanLimit.full(app.usage(for: .grok)) != nil)")
            done(s)
        }
        do { // side-run owner also asked in chat
            let (s, e) = team([("gpt-6.2-sol", .reviewer), ("grok-4.7", .reviewer)])
            let sol = s.members[1]
            var p = TeamPlan(goal: "Ship", steps: [.init(text: "Check A", owner: sol.id), .init(text: "Sum up", owner: s.members[0].id)]); p.phase = .running; p.steps[0].state = .working; s.plan = p
            let run = SideRun(step: p.steps[0].id, member: sol.id, model: sol.model); s.sideRuns = [run]
            app.send("@Grok quick question", in: s); wait(2) { e[2].got.count == 1 }
            says("", s, error: odd); wait(1) { e[1].got.count == 1 || e[0].got.count == 1 }
            let took = s.current?.model ?? ""
            says("Answer to the question", s); idle(0.2)
            check("turns: a teammate busy on a side step isn't given a second turn", took != sol.model && !(s.plan!.steps[0].state == .done && !run.finished), "took \(took); side still running \(!run.finished) but its step is \(s.plan!.steps[0].state)")
            done(s)
        }
        // Grok with a stand-in tool
        let tool = work.appendingPathComponent("grok-standin"), real = GrokEngine.executable
        let script = #"""
#!/usr/bin/env python3
import sys,json,os,time,threading
W=os.path.dirname(os.path.abspath(__file__)); first=True
def mode(): return open(W+"/mode").read()
def out(o): o["jsonrpc"]="2.0"; print(json.dumps(o),flush=True)
for l in sys.stdin:
    d=json.loads(l); m=d.get("method"); i=d.get("id"); p=d.get("params",{})
    if m=="session/new":
        if mode()=="nonew": out({"id":i,"error":{"code":1,"message":"Service unavailable"}}); continue
        if mode()=="slownew": time.sleep(2)
        out({"id":i,"result":{"sessionId":"new"}})
    elif m=="session/prompt":
        t=" | ".join(b.get("text","") for b in p["prompt"]).replace("\n"," ")
        open(W+"/grok.log","a").write(p["sessionId"]+": "+t[:60]+" ... "+t[-60:]+"\n")
        if p["sessionId"]=="old": out({"id":i,"error":{"code":-32603,"message":"Internal error","data":"unknown session id"}}); continue
        out({"method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"answer"}}}})
        out({"id":i,"result":{"stopReason":"end_turn"}})
    elif i is not None: out({"id":i,"result":{}})
"""#
        try? script.write(to: tool, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        GrokEngine.executable = tool; defer { GrokEngine.executable = real }
        let log = work.appendingPathComponent("grok.log")
        func mode(_ m: String) { try? m.write(to: work.appendingPathComponent("mode"), atomically: true, encoding: .utf8); try? "".write(to: log, atomically: true, encoding: .utf8) }
        func prompts() -> [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        do {
            mode("unknown"); let s = session("grok-4.7"); s.gitRoot = ""; s.claudeSessionId = "old"
            app.send("first", in: s); wait(5) { !s.isWorking }; idle(0.3)
            check("turns: resend answers once", s.messages.filter { $0.author == .claude }.count == 1 && s.messages.last?.error == nil && prompts().count == 2 && s.claudeSessionId == "new", "\(prompts()) \(s.messages.map(\.text))")
            app.delete(s)
        }
        do {
            mode("slownew"); let s = session("grok-4.7"); s.gitRoot = ""; s.claudeSessionId = "old"
            app.send("delete everything", in: s); wait(5) { s.messages.contains { $0.author == .notice } }
            app.stop(s); wait(5) { !s.isWorking }
            let stopped = !s.isWorking
            mode("ok"); app.send("hello", in: s); wait(5) { !s.isWorking }; idle(0.5)
            check("turns: a stopped message isn't sent later", stopped && prompts().count == 1 , "\(prompts())")
            app.delete(s)
        }
        do {
            mode("nonew"); let s = session("grok-4.7"); s.gitRoot = ""
            app.send("first", in: s); wait(5) { !s.isWorking }
            let e1 = s.messages.last?.error ?? "nil"
            mode("ok"); app.send("again", in: s); wait(6) { !s.isWorking }
            check("turns: Grok recovers after it couldn't open a session", !s.isWorking, "first error: \(e1); then working \(s.isWorking) after 6s, prompts \(prompts())")
            done(s)
        }
    }

    if kit("boundaries", paid: false) { boundaries(app, work: work) }
    if kit("turns", paid: false) { turns(); codexRecovery(work) }
    if kit("takeover", paid: false) { takeoverChecks(app, work: work) }


    // Many chats and teams at once, on a stand-in for Claude Code that streams like the real one. Nothing is asked of a model.
    @MainActor func stress() {
        func wait(_ secs: Double, until done: () -> Bool) { let end = Date().addingTimeInterval(secs); while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        func mb() -> Double { var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
            _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }; return Double(i.phys_footprint) / 1_048_576 }
        func children() -> Int { var pids = [pid_t](repeating: 0, count: 4096); return Int(proc_listchildpids(getpid(), &pids, Int32(pids.count * 4))) }
        func pct(_ v: [Double], _ p: Double) -> Double { let s = v.sorted(); return s.isEmpty ? -1 : s[min(s.count - 1, Int(Double(s.count) * p))] }
        let fake = work.appendingPathComponent("fake-stream")
        try? """
        #!/usr/bin/python3
        import sys, json, time, threading, queue
        lock = threading.Lock(); q = queue.Queue(); halt = threading.Event()
        def out(d):
            with lock: print(json.dumps(d), flush=True)
        def say(t): out({"type":"stream_event","parent_tool_use_id":None,"event":{"type":"content_block_delta","delta":{"type":"text_delta","text":t}}})
        def end(): out({"type":"result","subtype":"success","is_error":False,"result":""})
        def work():
            while True:
                text = q.get(); halt.clear()
                n = 3000 if "LONG" in text else 60
                say("START ")
                for i in range(n):
                    if halt.is_set(): break
                    say("w%d " % i); time.sleep(0.0005 if n > 100 else 0.003)
                say("END"); end()
        threading.Thread(target=work, daemon=True).start()
        for line in sys.stdin:
            d = json.loads(line)
            if d["type"] == "control_request":
                k = d["request"]["subtype"]
                if k == "mcp_status": out({"type":"control_response","response":{"subtype":"success","request_id":d["request_id"],"response":{"mcpServers":[]}}})
                if k == "interrupt": halt.set()
            elif d["type"] == "user":
                out(dict(d, isReplay=True)); q.put(json.dumps(d["message"]["content"]))
        """.write(to: fake, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        func chat() -> Session { let s = session("sonnet"); s.messages = [ChatMessage(author: .notice, text: "new")]; (app.engine(for: s) as? ClaudeEngine)?.program = fake; return s }
        let m0 = mb(), c0 = children()

        // 12 chats at once, 10 messages each, while you jump between them.
        var first: [Double] = [], whole: [Double] = [], bad = 0
        let all = (0..<12).map { _ in chat() }
        for round in 0..<10 {
            let t0 = Date(); var f = [UUID: Double](), d = [UUID: Double]()
            for s in all { app.send("round \(round)", in: s) }
            var hop = 0
            wait(30) {
                hop += 1; app.selectedId = all[hop % all.count].id
                for s in all { if f[s.id] == nil, !s.live.isEmpty || !s.pendingText.isEmpty { f[s.id] = Date().timeIntervalSince(t0) }; if !s.isWorking, d[s.id] == nil { d[s.id] = Date().timeIntervalSince(t0) } }
                return d.count == all.count }
            first += f.values; whole += d.values; bad += all.count - d.count
        }
        let full = "START " + (0..<60).map { "w\($0) " }.joined() + "END"
        let wrong = all.reduce(0) { $0 + $1.messages.filter { $0.author == .claude && $0.text != full }.count }, count = all.map(\.messages.count)
        check("stress: 120 replies across 12 chats, none lost, doubled or garbled", bad == 0 && wrong == 0 && count.allSatisfy { $0 == 21 } && Set(all.map(\.id)).count == 12, "unfinished \(bad), wrong \(wrong)")
        print(String(format: "NUM  first word p50 %.0f ms p95 %.0f ms p99 %.0f ms · whole reply p50 %.0f ms p95 %.0f ms", pct(first, 0.5) * 1000, pct(first, 0.95) * 1000, pct(first, 0.99) * 1000, pct(whole, 0.5) * 1000, pct(whole, 0.95) * 1000))

        // Long streams, stopped at random moments, then carried on.
        var halted = 0
        for k in 0..<24 { let s = all[k % 12]; app.send("LONG", in: s); wait(5) { !s.pendingText.isEmpty || !s.live.isEmpty }; wait(Double(k % 5) * 0.03) { false }; app.stop(s); wait(6) { !s.isWorking }
            if s.messages.last?.stopped == true { halted += 1 }; app.send("again", in: s); wait(6) { !s.isWorking } }
        check("stress: 24 stops mid-stream, each followed by a whole reply", halted == 24 && all.allSatisfy { $0.messages.last?.text == full }, "\(halted) stopped")
        // A long reply in one go.
        let t1 = Date(); app.send("LONG", in: all[0]); wait(40) { !all[0].isWorking }
        check("stress: a 3,000-piece reply arrives whole", all[0].messages.last?.text.hasSuffix("w2999 END") == true, String(format: "%.1fs", Date().timeIntervalSince(t1)))

        // Killed mid-reply, over and over.
        var named = 0
        for k in 0..<12 { let s = all[k]; app.send("LONG", in: s); wait(5) { !s.live.isEmpty || !s.pendingText.isEmpty }
            var pids = [pid_t](repeating: 0, count: 4096); let n = Int(proc_listchildpids(getpid(), &pids, Int32(pids.count * 4)))
            for p in pids.prefix(n) where p > 0 { kill(p, SIGKILL) }
            wait(5) { !s.isWorking }; if Trouble.of(s.messages.last?.error ?? "") == .crashed { named += 1 }
            app.send("again", in: s); if (s.engine as? ClaudeEngine) != nil { wait(8) { !s.isWorking } } }
        check("stress: 12 tools killed mid-reply, each said so and came back", named == 12 && all.allSatisfy { $0.messages.last?.text == full }, "\(named) named, back \(all.filter { $0.messages.last?.text == full }.count)")

        // Saved and read back, 20 times, as restarts would.
        let before = all.map { $0.messages.map(\.text) }
        var rec = all.map(\.record)
        for _ in 0..<20 { rec = rec.map { Session(record: try! JSONDecoder().decode(SessionRecord.self, from: JSONEncoder().encode($0))).record } }
        check("stress: 20 restarts lose nothing", rec.map { $0.messages.map(\.text) } == before, "")

        // Teams handing on in threes, with stand-ins.
        var laps = 0, stuck = 0
        for _ in 0..<30 {
            let s = session("sonnet"); let e = [Ear(), Ear(), Ear()]; s.engine = e[0]
            for (i, m) in ["gpt-6.2-sol", "grok-4.7"].enumerated() { let id = app.invite(m, to: s, once: false).id; app.setRole(.builder, of: id, in: s); s.engines[id] = e[i + 1] }
            app.send("Go", in: s); wait(2) { e[0].got.count == 1 }
            for (i, t) in ["@Sol one", "@Grok two", "two done", "one done", "all done"].enumerated() { s.live = t; app.finish(s, error: nil); if i < 4 { wait(2) { e.map(\.got.count).reduce(0, +) == i + 2 } } }
            wait(0.05) { false }
            if e.map(\.got.count) == [2, 2, 1] && !s.isWorking { laps += 1 } else { stuck += 1; print("NUM  team", e.map(\.got.count), s.isWorking) }
            app.finish(s, error: nil, stopped: true); app.delete(s)
        }
        check("stress: 30 nested delegations each unwind in order, none stuck", laps == 30, "\(laps) right, \(stuck) not")

        let m1 = mb(); for s in all { app.delete(s) }; wait(3) { children() <= c0 }
        Store.shared.flush(); let left = children()
        check("stress: no tools left running afterwards", left <= c0, "\(c0) before, \(left) after")
        print(String(format: "NUM  app memory %.0f MB before, %.0f MB with 12 busy chats, %.0f MB after", m0, m1, mb()))
    }
    if kit("stress", paid: false) { stress() }

    // What went wrong in a long real chat: pictures, links, memory tags, hand-offs, a stuck plan, a doubled reply.
    if kit("fluid", paid: false) {
        let dir = work.appendingPathComponent("My Pictures"); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pic = dir.appendingPathComponent("a b.png").path
        FileManager.default.createFile(atPath: pic, contents: Data([1]))
        let web = pic.replacingOccurrences(of: " ", with: "%20")
        func image(_ md: String) -> String? { for b in Markdown.parse(md) { if case let .image(p, _) = b { return PathLink.real(p) } }; return nil }
        let forms = ["![x](\(web))", "![x](<\(pic)>)", "![x](\(pic))", "![x](\(web) \"Title\")"]
        check("fluid: pictures show whatever way the path is written", forms.allSatisfy { image($0) == pic }, forms.map { image($0) ?? "none" }.joined(separator: " | "))
        check("fluid: a web picture's address is left alone", image("![x](https://a.com/b%20c.png)") == "https://a.com/b%20c.png", image("![x](https://a.com/b%20c.png)") ?? "none")
        func link(_ md: String) -> String? {
            Markdown.inline(md, cache: false).runs.compactMap(\.link).first.map { u in
                u.scheme == PathLink.scheme ? URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? "?" : u.absoluteString }
        }
        let links = ["[Preview](\(web))", "[Preview](\(pic))", "[Preview](<\(pic)>)", "[Preview](file://\(web))"]
        check("fluid: links to files open the file", links.allSatisfy { link($0) == pic }, links.map { link($0) ?? "none" }.joined(separator: " | "))
        check("fluid: web links stay web links", link("[a](https://a.com/x)") == "https://a.com/x", link("[a](https://a.com/x)") ?? "none")

        let odd = ["Ok.\n\n<memOry>Likes the pencil.</memOry>", "Ok.\n\n<\u{200B}memory>Likes the pencil.</memory>", "Ok.\n\n<memory>Likes the pencil.</memory>"]
        check("fluid: memory tags written a little off are still saved", odd.allSatisfy { SharedMemory.take($0).0 == "Ok." && SharedMemory.take($0).1 == ["Likes the pencil."] }, odd.map { SharedMemory.take($0).0 }.joined(separator: " | "))
        let leak = odd.flatMap { o in (0...o.count).map { SharedMemory.hide(String(o.prefix($0))) } }.first { $0.contains("<") || $0.contains("pencil") }
        check("fluid: and never show while they stream", leak == nil, leak ?? "hidden")
        check("fluid: other code with < stays", SharedMemory.hide("if a < b, use <div>") == "if a < b, use <div>" && SharedMemory.hide("a <") == "a <", "")

        let t = session(C); app.invite(G, to: t, once: false); app.setRole(.builder, of: t.members[1].id, in: t)
        t.guests = [Member(model: "fable", effort: "low", role: .reviewer, access: .plan, once: true)]
        func reply(_ text: String) -> ChatMessage { var m = ChatMessage(author: .claude, text: text); m.speaker = t.members[0].model; return m }
        func next(_ text: String) -> ([UUID], [String]) { let r = app.handedTo(by: reply(text), from: t.members[0], in: t); return (r.members, r.guests) }
        check("fluid: a tag hands over", next("**@GPT**, three fixes:").0 == [t.members[1].id] && next("GPT did well.").0.isEmpty, "")
        check("fluid: a model you asked once can be asked again", next("@Fable, please review this.").1 == ["fable"] && next("@Fabled things").1.isEmpty && next("@Sonnet, look").1.isEmpty, "\(next("@Fable, please review this.").1)")
        check("fluid: review and fix can go several rounds", AppModel.maxHops >= 8, "\(AppModel.maxHops)")

        let lead = t.members[0]
        t.messages.append(ChatMessage(author: .you, text: "Get started"))
        t.plan = TeamPlan(goal: "old", steps: [.init(text: "a", owner: lead.id), .init(text: "b", owner: lead.id)], phase: .paused)
        check("fluid: a paused plan doesn't stop a new one being proposed", app.planInstructions(for: lead, in: t) != nil, "")
        t.messages.append(reply("Splitting it.\n\n```plan\n- Claude: Build\n- GPT: Review\n```"))
        app.takePlan(from: t.messages.count - 1, in: t, lead: lead)
        check("fluid: the new plan takes its place", t.plan?.phase == .proposed && t.plan?.goal == "Get started", "\(t.plan?.phase.rawValue ?? "none") \(t.plan?.goal ?? "")")
        app.editPlan(t) { $0.phase = .running }
        t.messages.append(reply("More.\n\n```plan\n- Claude: Build\n- GPT: Review\n```"))
        app.takePlan(from: t.messages.count - 1, in: t, lead: lead)
        check("fluid: a plan that can't start is a list, not code", t.messages.last?.text == "More.\n\n- Claude: Build\n- GPT: Review", t.messages.last?.text ?? "")
        t.plan = nil

        // Codex starts the same message again after its connection drops.
        let x = CodexEngine(sessionId: nil, model: G, effort: "low", folder: work) { _ in }
        func say(_ s: String) -> [EngineEvent] { x.notification("item/agentMessage/delta", ["delta": s]) }
        func item(_ m: String, _ id: String) -> [EngineEvent] { x.notification(m, ["item": ["type": "agentMessage", "id": id]]) }
        t.state = .working(since: Date(), activity: ""); t.live = ""
        for e in [item("item/started", "1"), say("First I look."), item("item/completed", "1"),
                  item("item/started", "2"), say("I've fixed "), say("the"), item("item/started", "3"), say("All fixed."), item("item/completed", "3")] { app.handle(e, in: t) }
        app.flushLive(t)
        check("fluid: a reply that starts over shows once", t.live == "First I look.\n\nAll fixed.", t.live)

        let before = t.messages.count
        func compact() { app.handle([.notice("Conversation compacted", warn: false, key: "compact")], in: t) }
        t.liveModelName = "Astra"
        compact(); compact()
        let one = t.messages.count - before
        t.messages.append(reply("Words.")); compact()
        check("fluid: each compaction gets its own line, naming the model", one == 1 && t.messages.count == before + 3 && t.messages.last?.text.hasPrefix(t.who) == true, "\(one) \(t.messages.count - before) \(t.messages.last?.text ?? "")")
        t.state = .idle; t.live = ""
        app.delete(t)
    }

    // The team's plan with real models: the Lead proposes, Start runs each step with its owner, reports come back.
    if kit("team") {
        let s = session(C)
        app.invite(G, to: s, once: false)
        app.invite(K, to: s, once: false)
        app.setRole(.builder, of: s.members[1].id, in: s)
        let t0 = Date()
        _ = ask(s, "Make a tiny Python module mathy.py with a function add(a, b), and a test file test_mathy.py that checks it with plain asserts. Plan it for the team: GPT writes the test, Grok checks both files by reading them.")
        let proposed = s.plan
        check("team: the Lead proposes a plan", proposed?.phase == .proposed && (proposed?.steps.count ?? 0) >= 2,
              "steps: " + (proposed?.steps.map { st in (s.members.first { $0.id == st.owner }?.name ?? "?") + ": " + st.text }.joined(separator: " | ") ?? "none"))
        if proposed != nil {
        app.startPlan(s)
        let end = Date().addingTimeInterval(900)
        repeat {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            if let a = s.approvals.first { app.answer(a, in: s, allow: true) }
            if let q = s.questions.first {
                var answers: [String: String] = [:]
                for item in q.items { answers[item.question] = item.options.first?.0 ?? "Yes" }
                app.answer(q, in: s, answers: answers)
            }
            if let p = s.plans.first { app.answer(p, in: s, approve: true, then: .acceptEdits) }
        } while (s.plan?.phase == .running || s.isWorking) && Date() < end
        let p = s.plan
        let owners = Set(p?.steps.map(\.owner) ?? [])
        check("team: every step ran and the plan finished", p?.phase == .finished && p?.doneCount == p?.steps.count,
              "phase \(p?.phase.rawValue ?? "none"), \(p?.doneCount ?? 0) of \(p?.steps.count ?? 0), \(Int(Date().timeIntervalSince(t0)))s")
        check("team: steps went to more than one model", owners.count > 1, "\(owners.count) owners")
        let folded = s.messages.filter { $0.step != nil }
        let passes = s.messages.filter { $0.pass != nil }
        check("team: step replies are folded, with hand-off lines", folded.count == p?.steps.count && passes.count >= 1,
              "\(folded.count) folded, \(passes.count) hand-offs")
        let summed = p?.steps.filter { st in folded.contains { $0.step == st.id && !$0.text.contains("```step") } }.count ?? 0
        check("team: each step summed itself up, the block hidden", summed == p?.steps.count,
              p?.steps.map { "\($0.done ?? "nil")" }.joined(separator: " | ") ?? "")
        let f = s.messages.last?.report
        check("team: one final report", f?.final == true && (f?.done.count ?? 0) == p?.steps.count, "done \(f?.done.count ?? 0)")
        let files = ["mathy.py", "test_mathy.py"].filter { FileManager.default.fileExists(atPath: work.appendingPathComponent($0).path) }
        check("team: the work is really there", files.count == 2, files.joined(separator: ", "))
        let tok = s.messages.reduce(0) { $0 + ($1.tokens?.total ?? 0) }
        print("TEAM tokens \(tok), \(Int(Date().timeIntervalSince(t0)))s, replies \(s.messages.filter { $0.author == .claude }.count)")
        for m in s.messages { print("MSG \(m.author) \(m.speaker ?? "") step:\(m.step != nil) pass:\(m.pass != nil) report:\(m.report != nil) | \(m.text.prefix(140).replacingOccurrences(of: "\n", with: " "))") }
        }
        app.delete(s)
    }

    // Parallel steps with real models: a Reviewer's read-only step runs beside the Lead's.
    if kit("parallel") {
        try? "Teh quick brown fox jumsp over the lazy dog.\n".write(to: work.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let s = session(C)
        app.invite(G, to: s, once: false)
        app.invite(K, to: s, once: false)
        app.setRole(.builder, of: s.members[1].id, in: s)
        let t0 = Date()
        _ = ask(s, "Plan this for the team. Step 1, you: create calc.py with a function mul(a, b). Step 2, Grok, at the same time as step 1 (mark it at once): read notes.txt and list its typos, no edits. Step 3, GPT, after step 1: write test_calc.py with plain asserts. Step 4, you: sum up.")
        check("parallel: the plan marks a step to run at once", s.plan.map { p in p.steps.indices.contains { p.tag($0) == "At once" } } == true,
              s.plan.map { p in p.steps.indices.map { "\(p.steps[$0].text.prefix(30)) [\(p.tag($0) ?? "-")]" }.joined(separator: " | ") } ?? "no plan")
        if s.plan != nil {
            app.startPlan(s)
            var most = 0, sides = 0
            let end = Date().addingTimeInterval(900)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                most = max(most, s.plan?.working ?? 0); sides = max(sides, s.sideRuns.count)
                if let a = s.approvals.first { app.answer(a, in: s, allow: true) }
                for r in s.sideRuns { if let a = r.approvals.first { app.answerSide(a, run: r, allow: true, in: s) }
                    if let q = r.questions.first { app.answerSide(q, run: r, answers: Dictionary(q.items.map { ($0.question, $0.options.first?.0 ?? "Yes") }, uniquingKeysWith: { a, _ in a })) } }
                if let q = s.questions.first { app.answer(q, in: s, answers: Dictionary(q.items.map { ($0.question, $0.options.first?.0 ?? "Yes") }, uniquingKeysWith: { a, _ in a })) }
                if let p = s.plans.first { app.answer(p, in: s, approve: true, then: .acceptEdits) }
            } while (s.plan?.phase == .running || s.isWorking || !s.sideRuns.isEmpty) && Date() < end
            let p = s.plan
            check("parallel: two steps ran at once", most >= 2 && sides >= 1, "most working \(most), side runs \(sides)")
            check("parallel: the plan finished", p?.phase == .finished && p?.doneCount == p?.steps.count,
                  "phase \(p?.phase.rawValue ?? "none"), \(p?.doneCount ?? 0) of \(p?.steps.count ?? 0), \(Int(Date().timeIntervalSince(t0)))s")
            let side = s.messages.first { $0.speaker == K && $0.step != nil }
            check("parallel: the side step's reply joined the chat, folded", side != nil && (p?.steps.first { $0.id == side?.step }?.done?.isEmpty == false),
                  p?.steps.map { $0.done ?? "nil" }.joined(separator: " | ") ?? "")
            let files = ["calc.py", "test_calc.py"].filter { FileManager.default.fileExists(atPath: work.appendingPathComponent($0).path) }
            check("parallel: the work is there", files.count == 2, files.joined(separator: ", "))
            print("PARALLEL \(Int(Date().timeIntervalSince(t0)))s, tokens \(s.messages.reduce(0) { $0 + ($1.tokens?.total ?? 0) })")
            for m in s.messages { print("MSG \(m.author) \(m.speaker ?? "") step:\(m.step != nil) pass:\(m.pass != nil) | \(m.text.prefix(120).replacingOccurrences(of: "\n", with: " "))") }
        }
        app.delete(s)
    }

    // Updates, without the network: reading a release, comparing versions, and refusing what isn't signed.
    if kit("update", paid: false) {
        let json = #"{"tag_name": "v0.10.0", "html_url": "https://example.com/r", "assets": [{"browser_download_url": "https://example.com/Meldryn-0.10.0.zip"}, {"browser_download_url": "https://example.com/Meldryn-0.10.0.zip.sig"}]}"#
        let r = Updates.read(Data(json.utf8))
        check("update: a release's version, download and signature are found", r?.version == "0.10.0" && r?.zip?.pathExtension == "zip" && r?.signature?.pathExtension == "sig", r?.version ?? "nil")
        check("update: 0.10.0 is newer than 0.9.2, the same isn't", Updates.isNewer("0.10.0", than: "0.9.2") && !Updates.isNewer("0.9.2", than: "0.9.2") && !Updates.isNewer("0.9.2", than: "0.10.0"), "")
        let mine = Curve25519.Signing.PrivateKey(), file = Data("app".utf8)
        let key = mine.publicKey.rawRepresentation.base64EncodedString(), sig = (try? mine.signature(for: file).base64EncodedString()) ?? ""
        check("update: a signed download passes", Updates.signed(file, by: sig + "\n", key: key), "")
        check("update: a changed file or another key is refused", !Updates.signed(Data("app!".utf8), by: sig, key: key) && !Updates.signed(file, by: sig), "")
        check("update: GitHub's error page isn't a release", Updates.read(Data(#"{"message": "Not Found"}"#.utf8)) == nil, "")
    }

    // Check-ins, without messaging anyone: the block, the timer, quiet looks leave no trace.
    if kit("checkin", paid: false) {
        let spec = ScheduleSpec.read(#"{"title": "Sam on Discord", "prompt": "Read Sam's new messages.", "repeat": "every 15 minutes", "here": true}"#)
        check("checkin: the block reads as a check-in every 15 min", spec?.here == true && spec?.repeats == .every15 && abs((spec?.at.timeIntervalSinceNow ?? 99)) < 5,
              "\(spec?.repeats.rawValue ?? "nil") here \(spec?.here ?? false)")
        let s = session(C)
        var t = ScheduledTask(title: "Sam on Discord", prompt: "Read Sam's new messages.", next: Date(), repeats: .every15, model: C)
        t.chat = s.id
        let after = t.following(after: Date())!
        check("checkin: the next look is 15 minutes on", abs(after.timeIntervalSinceNow - 900) < 5, "\(Int(after.timeIntervalSinceNow))s")
        app.addSchedule(t)
        s.messages.append(ChatMessage(author: .you, text: "Hi"))
        s.messages.append(ChatMessage(author: .claude, text: "Hello"))
        var look = ChatMessage(author: .you, text: "[Check-in] look"); look.checkIn = t.id
        s.messages.append(look)
        s.messages.append(ChatMessage(author: .claude, text: "NOTHING NEW"))
        s.unread = false; s.checkInWasUnread = false
        app.checkInEnded(s, error: nil, stopped: false)
        check("checkin: a quiet look leaves no trace", s.messages.count == 2 && app.schedules.first { $0.id == t.id }?.lastNew == false, "\(s.messages.count) messages")
        s.messages.append(look)
        s.messages.append(ChatMessage(author: .claude, text: "Sam sent 2 messages. Draft: Yes, Friday works."))
        app.checkInEnded(s, error: nil, stopped: false)
        check("checkin: news stays in the chat", s.messages.count == 4 && app.schedules.first { $0.id == t.id }?.lastNew == true, "\(s.messages.count) messages")
        app.removeSchedule(t)
        app.delete(s)
    }

    // The team's plan, without messaging anyone: proposing, running steps, reports, saving.
    if kit("plan", paid: false) {
        func wait(_ secs: Double, until done: () -> Bool) { let end = Date().addingTimeInterval(secs); while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        // While a reply streams, none of its plan or step block is ever on screen.
        func leaks(_ reply: String, inStep: Bool = false) -> String? {
            for n in 0...reply.count {
                let shown = TeamPlan.hide(String(reply.prefix(n)), inStep: inStep)
                if shown.contains("`") || shown.lowercased().contains("claude: add") || shown.contains("done:") { return shown }
            }
            return nil
        }
        let planLeak = leaks("I'll split it.\n\n```plan\n- Claude: Add it\n- GPT: Check it\n```")
        check("plan: a plan block never shows while it streams", planLeak == nil, planLeak ?? "hidden")
        let stepLeak = leaks("I read the diff.\n\n```step\ndone: Reviewed it\ndecided: none\n```", inStep: true) ?? leaks("I read it.\n\nstep\ndone: Reviewed it", inStep: true).flatMap { $0.contains("done:") ? $0 : nil }
        check("plan: a step block never shows while it streams", stepLeak == nil, stepLeak ?? "hidden")
        let code = "Like this:\n\n```js\nlet a = 1\n```\n\nDone: that's it."
        check("plan: other code stays as written", TeamPlan.hide(code) == code && TeamPlan.hide("Run:\n\n```js\nlet a") == "Run:\n\n```js\nlet a", TeamPlan.hide(code))

        // Tags: first in the message goes to that model; further in, the Lead still takes it.
        do {
            let t = session(C)
            app.invite(G, to: t, once: false); app.invite(K, to: t, once: false)
            let (c, g, k) = (t.members[0].id, t.members[1].id, t.members[2].id)
            check("tags: first in the message goes straight there", app.order(for: "@GPT look at this", in: t) == [g] && app.order(for: "@GPT @Grok look", in: t) == [g, k], "")
            check("tags: further in, the Lead takes it", app.order(for: "Add a warning. @GPT reviews, then @Grok writes the note.", in: t) == [c], "")
            check("tags: @Everyone works anywhere", app.order(for: "Thoughts, @Everyone?", in: t).count == 3, "")
            let found = TagOverlay.tags(in: "a@gpt.com, then @GPT reviews and (@grok) notes. @GPTs").map(\.name)
            check("tags: found in a sentence, not in an address", found == ["GPT", "Grok"], found.joined(separator: ", "))
            check("tags: not one while it's still being typed", TagOverlay.tags(in: "ask @GPT", typing: true).isEmpty && TagOverlay.tags(in: "ask @GPT ", typing: true).count == 1, "")
            app.delete(t)
        }

        // Files changed by a command bring the Reviewer in; a command that only reads doesn't.
        do {
            let repo = work.appendingPathComponent("reviewer"); let r = repo.path
            try? FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            try? "one\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            Git.run(["init", "-q"], in: r); Git.run(["add", "-A"], in: r)
            Git.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "start"], in: r)
            let t = session(C); t.folder = repo; t.gitRoot = Git.root(of: repo)
            if let snap = Git.snapshot(t.gitRoot ?? r, message: "before") { t.checkpoints = [Checkpoint(who: "Before Claude", what: "", commit: snap.commit, tree: snap.tree)] }
            var answer: Bool?
            app.filesChanged(t, commands: ["cat a.txt"]) { answer = $0 }
            wait(5) { answer != nil }
            check("plan: a command that only reads isn't a change", answer == false, "\(String(describing: answer))")
            try? "two\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            answer = nil
            app.filesChanged(t, commands: ["python3 edit.py"]) { answer = $0 }
            wait(5) { answer != nil }
            check("plan: files changed by a command are noticed", answer == true, "\(String(describing: answer))")
            app.delete(t)
        }
        let s = session(C)
        s.messages.append(ChatMessage(author: .you, text: "Add CSV export to the reports page. Keep it fast."))
        app.invite(G, to: s, once: false)
        app.invite(K, to: s, once: false)
        let lead = s.members[0], gpt = s.members[1], grok = s.members[2]
        app.setRole(.builder, of: gpt.id, in: s)
        var reply = ChatMessage(author: .claude, text: """
        I'd split it in three.

        ```plan
        - Claude: Write the CSV exporter
        - @GPT: Write tests, including 100,000 rows
        - grok: Check big exports stay fast
        - Review, then sum up
        ```
        """)
        reply.speaker = lead.model; reply.role = "Lead"
        s.messages.append(reply)
        app.takePlan(from: s.messages.count - 1, in: s, lead: lead)
        let p = s.plan
        check("plan: the Lead's block becomes a proposed plan", p?.phase == .proposed && p?.steps.count == 4,
              "steps \(p?.steps.count ?? 0), phase \(p?.phase.rawValue ?? "none")")
        check("plan: owners match by any name, else the Lead",
              p?.steps.map(\.owner) == [lead.id, gpt.id, grok.id, lead.id],
              p?.steps.map { st in s.members.first { $0.id == st.owner }?.name ?? "?" }.joined(separator: ", ") ?? "")
        check("plan: the block leaves the reply's text", s.messages.last?.text == "I'd split it in three." && s.messages.last?.planned == true,
              s.messages.last?.text ?? "")
        let marked = TeamPlan.parse("""
        - Claude: Write the exporter
        - Grok: Read the report code (at once)
        - GPT: Write tests (after 1)
        - Claude: Sum up
        """, members: s.members, in: s, lead: lead.id)
        var mp = TeamPlan(goal: "x", steps: marked)
        check("plan: (at once) and (after N) set what a step waits for", marked.map { mp.needs($0 == marked[0] ? 0 : marked.firstIndex(of: $0)!) } == [[], [], [0], [0, 1, 2]]
              && marked[1].text == "Read the report code" && mp.tag(1) == "At once" && mp.tag(2) == "After 1" && mp.tag(3) == nil,
              marked.indices.map { "\(mp.needs($0)) \(mp.tag($0) ?? "-")" }.joined(separator: " | "))
        check("plan: steps that don't wait are ready together", mp.ready(0) && mp.ready(1) && !mp.ready(2), "")
        mp.steps[0].state = .done
        check("plan: a step is ready once what it waits for is done", mp.ready(2) && !mp.ready(3), "")
        mp.steps[2].state = .done
        check("plan: an unmarked step waits for every step above it", !mp.ready(3), "")
        let (bare, sum) = TeamPlan.takeSummary("Wrote the tests.\n\nstep\ndone: 3 asserts pass.\ndecided: none")
        check("plan: a summary without its fence is still read", bare == "Wrote the tests." && TeamPlan.summary(sum ?? "").0 == "3 asserts pass.", bare)
        let again = s.plan
        app.takePlan(from: s.messages.count - 1, in: s, lead: lead)
        check("plan: a reply without a block changes nothing", s.plan == again, "")

        // Step 2 runs (as if started), GPT replies with a summary.
        app.editPlan(s) { p in p.phase = .running; p.started = Date().addingTimeInterval(-120)
            p.steps[0].state = .done; p.steps[0].done = "Exporter in reports/csv.ts."; p.steps[0].started = Date().addingTimeInterval(-100); p.steps[0].ended = Date().addingTimeInterval(-40)
            p.steps[1].state = .working; p.steps[1].started = Date().addingTimeInterval(-30) }
        var g = ChatMessage(author: .claude, text: """
        All twelve tests pass.

        ```step
        done: 12 tests, all passing, including a 100,000-row table.
        decided: Fields with commas get quoted.
        decided: none
        ```
        """)
        g.speaker = gpt.model; g.role = "Builder"
        s.messages.append(g)
        let was = app.stepEnded(s, speaker: gpt.id, stopped: false, failed: false)
        app.editPlan(s) { $0.phase = .paused }   // so nothing starts a real model
        let st = s.plan?.steps[1]
        check("plan: a step's summary is kept and its reply folded", was && st?.state == .done && st?.done?.hasPrefix("12 tests") == true
              && st?.decided == ["Fields with commas get quoted."] && s.messages.last?.step == st?.id && s.messages.last?.text == "All twelve tests pass.",
              "done \(st?.done ?? "nil"), decided \(st?.decided ?? [])")

        // A question mid-plan: one report with what's new and what it needs.
        app.editPlan(s) { p in p.phase = .running; p.steps[2].state = .working }
        let q = Question(id: "q1", items: [.init(question: "Empty cells: blank or 0?", header: "", multi: false, options: [("Blank", ""), ("0", "")])], input: Data())
        let before = s.messages.count
        app.reportForQuestion(q, in: s)
        let r = s.messages.last?.report
        check("plan: a question brings a report of what's new and what it needs", s.messages.count == before + 1 && r?.final == false
              && r?.done.count == 2 && r?.decided.count == 1 && r?.asks.first?.text == "Empty cells: blank or 0?",
              "done \(r?.done.count ?? 0), decided \(r?.decided.count ?? 0), asks \(r?.asks.count ?? 0)")
        app.reportForQuestion(q, in: s)
        check("plan: nothing new, no second report", s.messages.count == before + 1, "\(s.messages.count - before) reports")

        // Saved mid-run: it comes back paused, the working step back to do.
        let back = Session(record: s.record)
        check("plan: after a restart a running plan waits to be resumed", back.plan?.phase == .paused && back.plan?.steps[2].state == .todo
              && back.messages.contains { $0.report != nil } && back.messages.contains { $0.step != nil },
              "phase \(back.plan?.phase.rawValue ?? "none")")

        // The end: a final report with every step.
        app.editPlan(s) { p in p.phase = .paused; for i in p.steps.indices { p.steps[i].state = .done; p.steps[i].done = p.steps[i].done ?? "Step \(i + 1) done." } }
        app.finishPlan(s)
        let f = s.messages.last?.report
        check("plan: finishing gives one final report", s.plan?.phase == .finished && f?.final == true && f?.done.count == 4 && f?.stepsDone == 4,
              "done \(f?.done.count ?? 0)")
        check("plan: a finished plan lets the Lead propose again", app.planInstructions(for: s.members[0], in: s) != nil, "")
        // Pictures of the cards, to look at (PARITY_RENDER=folder).
        if let dir = env["PARITY_RENDER"] {
            @MainActor func shot<V: View>(_ v: V, _ name: String) {
                let r = ImageRenderer(content: v.environment(app).frame(width: 720).padding(24).background(Palette.bg).environment(\.colorScheme, .dark))
                r.scale = 2
                if let img = r.nsImage, let t = img.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
                }
            }
            let fresh = session(C)
            fresh.members = s.members; fresh.speaker = s.speaker
            var prop = s.plan!; prop.phase = .proposed; for i in prop.steps.indices { prop.steps[i].state = .todo }
            fresh.plan = prop
            shot(PlanProposal(session: fresh), "proposal")
            var run = s.plan!; run.phase = .running; run.steps[2].state = .working; run.steps[2].ended = nil; run.steps[3].state = .todo
            fresh.plan = run
            shot(PlanPin(session: fresh), "pin")
            if let i = s.messages.lastIndex(where: { $0.report?.final == false }) { shot(ReportCard(session: s, message: s.messages[i], report: s.messages[i].report!), "round") }
            if let f = s.messages.last { shot(ReportCard(session: s, message: f, report: f.report!), "final") }
            if let i = s.messages.lastIndex(where: { $0.pass != nil || $0.step != nil }), let id = s.messages[i].step {
                shot(FoldedStep(message: s.messages[i], step: s.plan?.steps.first { $0.id == id }) { Text("full") }, "folded")
            }
            app.delete(fresh)
        }
        app.delete(s)
    }

    if kit("pictures", paid: false) { pictures(work: work, check: check) }
    if kit("grokbots", paid: false) { grokBots(work: work, check: check) }
    if kit("link", paid: false) { link(app, work: work, check: check, block: block) }

    // GPT gets every skill with its first message, as in Codex's own command. The model named doesn't exist, so
    // nothing is answered or used; Codex still writes down what it was about to send.
    if kit("skills") {
        if CodexEngine.executable == nil || CodexEngine.enabledPlugins() == 0 { block("skills: GPT has them all from the first message", "Codex, or plugins for it, not installed here") } else {
            let s = session("gpt-no-such-model"), t = Date()
            app.send("Reply with OK.", in: s)
            while s.claudeSessionId == nil, Date().timeIntervalSince(t) < 15 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            let opened = Date().timeIntervalSince(t)
            settle(s, 60); app.send("And again.", in: s); settle(s, 60)
            let home = URL(fileURLWithPath: GrokEngine.home).appendingPathComponent(".codex/sessions")
            let file = s.claudeSessionId.flatMap { id in (FileManager.default.enumerator(at: home, includingPropertiesForKeys: nil)?.allObjects as? [URL])?.first { $0.lastPathComponent.contains(id) } }
            let text = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
            let lists = text.components(separatedBy: "\n").filter { $0.contains("\"role\":\"developer\"") && $0.contains("<skills_instructions>") }
            let counts = lists.map { $0.components(separatedBy: "\\n- ").count }
            if lists.isEmpty { block("skills: GPT has them all from the first message", "Codex wrote nothing down: " + (s.messages.last?.error ?? "no reason")) }
            else { check("skills: GPT has them all from the first message", lists.count == 1 && opened < 4, "lists sent \(counts), chat open after \(String(format: "%.2f", opened))s, the / menu has \(app.gptCommands.count)") }
            app.delete(s)
        }
    }

    // Claude gets your connections with a new chat's first message. "/context" is answered by Claude Code itself.
    if kit("skills") {
        if ClaudeEngine.executable == nil { block("skills: Claude starts with its connections", "Claude Code not installed here") } else {
            UserDefaults.standard.removeObject(forKey: "connectionsUp")
            var seen: [String] = [], times: [Double] = []
            for _ in 0..<2 {
                let s = session(C), t = Date(); let m = ask(s, "/context"); times.append(Date().timeIntervalSince(t))
                let line = { (k: String) in m?.text.components(separatedBy: "\n").first { $0.contains(k) } ?? "-" }
                seen.append(line("Tokens:") + " " + line("MCP server instructions")); app.delete(s)
            }
            let any = !((UserDefaults.standard.dictionary(forKey: "connectionsUp") ?? [:]).values.compactMap { $0 as? [String] }.joined().isEmpty)
            if !any { block("skills: Claude starts with its connections", "none connected here: \(seen)") }
            else { check("skills: Claude starts with its connections", seen.allSatisfy { $0.contains("MCP server instructions") } && times.allSatisfy { $0 < 8 }, "\(seen) in \(times.map { String(format: "%.1fs", $0) })") }
        }
    }

    // What 1 to 20 open chats cost on this Mac, with the real tools started and no message sent. By name only: it takes minutes.
    if only == "crowd" {
        func mine() -> [Int32] {
            var all: [Int32] = [getpid()], i = 0
            while i < all.count {
                var kids = [Int32](repeating: 0, count: 512)
                let n = Int(proc_listchildpids(all[i], &kids, Int32(kids.count * 4)))
                all += kids.prefix(max(0, n)).filter { $0 > 0 && !all.contains($0) }; i += 1
            }
            return all
        }
        func name(_ p: Int32) -> String {
            var b = [CChar](repeating: 0, count: 4096); proc_pidpath(p, &b, 4096)
            let path = String(cString: b)
            return p == getpid() ? "app" : path.contains("claude") ? "claude" : path.contains("codex") ? "codex" : path.contains("grok") ? "grok" : path.contains("HarnessTools") || path.contains("/tools") ? "bridge" : "other"
        }
        struct Use { var mem = 0.0, cpu = 0.0, disk = 0.0, n = 0 }
        func look() -> [String: Use] {
            var out: [String: Use] = [:]
            for p in mine() {
                var r = rusage_info_v4()
                let ok = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(p, RUSAGE_INFO_V4, $0) } }
                guard ok == 0 else { continue }
                var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
                var u = out[name(p)] ?? Use()
                u.mem += Double(r.ri_phys_footprint) / 1e6; u.cpu += Double(r.ri_user_time + r.ri_system_time) * Double(tb.numer) / Double(tb.denom) / 1e9
                u.disk += Double(r.ri_diskio_byteswritten) / 1e6; u.n += 1; out[name(p)] = u
            }
            return out
        }
        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func total(_ u: [String: Use], _ k: KeyPath<Use, Double>) -> Double { u.values.reduce(0) { $0 + $1[keyPath: k] } }
        let models = [C, G, K]
        for n in [1, 3, 5, 10, 20] {
            let t0 = Date(); var chats: [Session] = []
            for i in 0..<n {
                let s = session(models[i % 3]); s.messages.append(ChatMessage(author: .you, text: "x")); chats.append(s)
                app.engine(for: s).prewarm()
            }
            let opened = Date().timeIntervalSince(t0)
            spin(25)
            let a = look(); spin(20); let b = look()
            let idle = (total(b, \.cpu) - total(a, \.cpu)) / 20 * 100, appIdle = (b["app"]!.cpu - a["app"]!.cpu) / 20 * 100
            // Every chat streams at once, at about the speed models write, for 10 seconds.
            for s in chats { s.state = .working(since: Date(), activity: "x") }
            let c0 = look()["app"]!.cpu; var late = 0.0, last = Date(); let end = Date().addingTimeInterval(10)
            while Date() < end {
                for s in chats { app.handle([.text("word **bold** and more ")], in: s) }
                spin(0.05); let gap = Date().timeIntervalSince(last) - 0.05; late = max(late, gap); last = Date()
            }
            let stream = (look()["app"]!.cpu - c0) / 10 * 100
            for s in chats { app.handle([.turnDone(error: nil)], in: s) }
            let t1 = Date(); chats.forEach { app.delete($0) }
            var left = mine().count - 1; while left > 0, Date().timeIntervalSince(t1) < 15 { spin(0.2); left = mine().count - 1 }
            let parts = ["app", "claude", "codex", "grok", "bridge", "other"].compactMap { k in b[k].map { "\(k) \($0.n)×\(Int($0.mem / Double($0.n)))MB" } }.joined(separator: ", ")
            print("NUM \(n) chats: all \(Int(total(b, \.mem))) MB (\(parts)); opening blocked the app \(Int(opened * 1000)) ms; idle CPU all \(String(format: "%.1f", idle))% app \(String(format: "%.1f", appIdle))%; app while all stream \(String(format: "%.0f", stream))% longest pause \(Int(late * 1000)) ms; wrote \(String(format: "%.1f", total(b, \.disk) - total(a, \.disk))) MB idle; left after closing \(left) in \(String(format: "%.1f", Date().timeIntervalSince(t1)))s; app then \(Int(look()["app"]!.mem)) MB")
            check("crowd: \(n) idle chats leave the processor alone", idle < 15, "\(String(format: "%.1f", idle))%")
            check("crowd: nothing is left running after \(n) chats", left == 0, "\(left) left")
        }
    }

    app.shutdownAll()
    print("\n\(passed) passed, \(failed) failed" + (blocked > 0 ? ", \(blocked) blocked (something they need isn’t available here)" : ""))
    if !skipped.isEmpty { print("Not run, they message models and spend your plans: \(skipped.joined(separator: ", ")). Run with --spend to include them.") }
    exit(failed == 0 ? 0 : 1)
}
