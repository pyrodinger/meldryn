import CryptoKit
// Parity kit: sends a fixed set of requests through Harness's own code (AppModel and the real
// Claude Code / Codex engines) and checks nothing a model does gets lost on the way to the screen.
// Run with scripts/parity.sh. Uses your signed-in Claude Code and Codex; costs a little usage.
import AppKit
import SwiftUI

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

MainActor.assumeIsolated {
    let app = AppModel.shared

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
        app.answer(Approval(id: "t1", tool: "Bash", summary: "ls", input: Data()), in: c, allow: true, forSession: true)
        let leadHas = c.allowedThisSession.contains(c.allowKey("Bash"))
        c.speaker = a.id
        let otherHas = c.allowedThisSession.contains(c.allowKey("Bash"))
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
        let word = lead.split(whereSeparator: { !$0.isLetter }).first { $0.first?.isUppercase == true && $0.count > 2 && !["Lead", "Reviewer", "GPT", "Claude", "How", "What", "Try", "One"].contains(String($0)) }.map(String.init) ?? "zzz"
        check("collab: the reviewer sees the Lead's answer", replies.count == 2 && (replies[1].text.localizedCaseInsensitiveContains(word) || replies[1].text.localizedCaseInsensitiveContains("Claude")),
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
        check("handoff: switching says what GPT got and what it didn't", h?.from == ["Claude"] && h?.messages == 2 && (h?.tokens ?? 0) > 0
              && h?.left.contains { $0.contains("command") } == true && h?.sent.contains("ONE") == true,
              "\(h.map { "from \($0.from) msgs \($0.messages) ~\($0.tokens) left \($0.left)" } ?? "no handoff") | \(b?.text.prefix(80) ?? "")")
        check("handoff: GPT's reply carries its token use", (b?.tokens?.read ?? 0) > 0, "\(b?.tokens.map { "\($0)" } ?? "none")")
        check("handoff: GPT knows what Claude's command printed, from the tool summary", b?.text.contains("alpha-7") == true && h?.work?.isEmpty == false,
              "work \(h?.work ?? []) | \(b?.text.prefix(80) ?? "")")
        let b2 = ask(s, "Reply with exactly: TWO")
        check("handoff: the next turn on the same model has no hand-off", b2?.handoff == nil && b2?.text.contains("TWO") == true, b2?.text ?? "no reply")
        app.setModel(s, model: K)
        let c = ask(s, "Reply with exactly: THREE")
        check("handoff: Grok's reply has its hand-off and token use", c?.handoff?.from == ["Claude", "GPT"] && (c?.tokens?.read ?? 0) > 0,
              "\(c?.handoff?.from ?? []) \(c?.tokens.map { "\($0)" } ?? "none")")
        // A collaboration: a member that joins gets the chat so far.
        let g = session(C)
        _ = ask(g, "Reply with exactly: HELLO")
        app.invite(G, to: g, once: false)
        let j = ask(g, "@GPT reply with exactly: JOINED")
        let jh = s.messages.isEmpty ? nil : j?.handoff
        check("handoff: a member joining a collaboration gets a hand-off", jh?.from.contains("Claude") == true && j?.tokens != nil,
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
        var got: [String: Usage] = [:]
        Limits.claude { got["claude"] = $0 }; Limits.gpt { got["gpt"] = $0 }; Limits.grok { got["grok"] = $0 }
        let end = Date().addingTimeInterval(40)
        while got.count < 3 && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        func ok(_ v: Double?) -> Bool { v.map { $0 >= 0 && $0 <= 1 } ?? false }
        func show(_ u: Usage?) -> String { u.map { "5h \($0.fiveHour.map { "\(Int((1 - $0) * 100))% left" } ?? "-") · week \($0.weekly.map { "\(Int((1 - $0) * 100))% left" } ?? "-") · resets \($0.weeklyResets.map { "\($0)" } ?? "-")" } ?? "nothing" }
        check("limits: Claude's come from Claude Code", ok(got["claude"]?.fiveHour) && ok(got["claude"]?.weekly) && got["claude"]?.weeklyResets != nil, show(got["claude"]))
        check("limits: GPT's come from Codex", ok(got["gpt"]?.fiveHour) && ok(got["gpt"]?.weekly) && got["gpt"]?.fiveHourResets != nil, show(got["gpt"]))
        check("limits: Grok's come from Grok Build", ok(got["grok"]?.weekly) && got["grok"]?.weeklyResets != nil, show(got["grok"]))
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
            let shot = steps.first { $0.kind == .computer && $0.title == "Looked at the screen" }
            let click = steps.first { $0.kind == .computer && $0.title.hasPrefix("Clicked") }
            check("auto: \(label) screen steps show on the card, with the screenshot", r?.text.contains("SCREEN DONE") == true && shot?.image != nil && click != nil,
                  "steps: " + steps.map { "\($0.kind.rawValue):\($0.title)\($0.image != nil ? "+img" : "")" }.joined(separator: ", ") + " | " + (r?.text.prefix(40) ?? "no reply"))
            app.delete(s)
        }
        ClaudeEngine.extraArgs = []; CodexEngine.extraArgs = []; GrokEngine.extraMCP = []

        // A task that comes due runs in its own chat and says when it's done.
        app.schedules.append(ScheduledTask(title: "Kit task", prompt: "Reply with exactly: TASK RAN", next: Date().addingTimeInterval(-1), model: C, folder: work.path))
        app.runDueSchedules()
        let task = app.sessions.first { $0.title == "Kit task" }
        if let task { settle(task) }
        let ran = task?.messages.last { $0.author == .claude }
        check("auto: a due task runs in a new chat and notifies when done", ran?.text.contains("TASK RAN") == true && app.lastNotification?.title == "Kit task"
              && app.schedules.first { $0.title == "Kit task" }?.on == false, "\(ran?.text ?? "no reply") | \(app.lastNotification?.body ?? "no notification")")

        // A task that needs an approval tells you.
        app.lastNotification = nil
        app.schedules.append(ScheduledTask(title: "Kit wait", prompt: "Run the shell command `python3 -c \"print('kit' + '-wait')\"` and tell me what it printed.", next: Date().addingTimeInterval(-1), model: C, folder: work.path))
        app.runDueSchedules()
        let waiter = app.sessions.first { $0.title == "Kit wait" }
        wait(120) { waiter?.approvals.isEmpty == false || waiter?.isWorking == false }
        let note = app.lastNotification
        if let waiter { settle(waiter) }
        let done = waiter?.messages.last { $0.author == .claude }
        check("auto: a task waiting for approval sends one notification", note?.title == "Kit wait is waiting for you" && note?.body.contains("Claude wants to run") == true && done?.text.contains("kit-wait") == true,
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

    app.shutdownAll()
    print("\n\(passed) passed, \(failed) failed")
    if !skipped.isEmpty { print("Not run, they message models and spend your plans: \(skipped.joined(separator: ", ")). Run with --spend to include them.") }
    exit(failed == 0 ? 0 : 1)
}
