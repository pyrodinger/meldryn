import Foundation

@MainActor func collaborationFixes() {
    let app = AppModel.shared
    func you(_ t: String) -> ChatMessage { ChatMessage(author: .you, text: t) }
    func said(_ t: String, _ steps: [Step]? = nil) -> ChatMessage { ChatMessage(author: .claude, text: t, modelName: "Claude Sonnet 5.5", steps: steps) }

    // Guest brief
    let pass = (1...12).map { "CartTests.testTotal_\($0) passed without warnings" }.joined(separator: "\n")
    let trace = (1...40).map { "CartTests.testTotal_\($0) expected 12.50" }.joined(separator: "\n") + "\nLAST LINE"
    func work(_ i: Int, failed: Bool = false) -> [Step] {
        [Step(id: "r\(i)", kind: .read, tool: "Read", title: "Read P\(i).swift", detail: "/shop/P\(i).swift", done: true),
         Step(id: "e\(i)", kind: .edit, tool: "Edit", title: "Edited P\(i).swift", detail: "/shop/P\(i).swift", done: true),
         Step(id: "c\(i)", kind: .command, tool: "Bash", title: "Ran test \(i)", detail: "test \(i)", output: failed ? trace : pass, failed: failed, done: true)]
    }
    let rule = "Never edit Billing.swift. " + String(repeating: "Check each part. ", count: 80) + "Keep API version 17."
    let s = Session(record: SessionRecord(id: UUID(), title: "Cart", updated: Date(), messages: [you(rule)], model: "sonnet", effort: "medium", folder: "/tmp", unread: false))
    for i in 1...6 { s.messages += [you("Constraint \(i): keep label \(i)."), said("Part \(i) done. Decided to round half up in part \(i).", work(i, failed: i == 1 || i == 6))] }
    s.messages.append(you("@Grok is the rounding right?"))
    let guest = app.invite("grok-4.7", to: s, once: true, leadSeen: s.messages.count - 1)
    let brief = app.prompt(for: guest, in: s)
    check("guest: every user message arrives word for word", s.messages.filter { $0.author == .you }.allSatisfy { brief.contains("User: " + $0.text) }, "\(brief.utf8.count) bytes")
    check("guest: every earlier answer, change and failure arrives", (1...6).allSatisfy { brief.contains("in part \($0).") && brief.contains("Edited P\($0).swift") } && brief.contains("test 1` (failed)"), "")
    check("guest: older reads and passing output stay out, recent work stays in", !brief.contains("/shop/P1.swift") && !brief.contains("Ran `test 2`") && brief.contains("Ran `test 5`") && brief.contains("LAST LINE") &&
          brief.contains("lines left out"), "")
    check("guest: roster without team duties, and it always answers", !brief.contains("steers the work") && !brief.contains("PASS") && brief.contains("Don't change files."), "")
    var joining = guest; joining.once = false
    let full = app.prompt(for: joining, in: s)
    check("guest: someone joining the team still gets all of it", full.contains("/shop/P1.swift") && full.contains("Ran `test 2`") && full.contains("Answers first and steers") && full.contains(trace), "")
    app.delete(s)

    // PASS
    func team(_ ask: String) -> (Session, Ear) {
        let s = Session(record: SessionRecord(id: UUID(), title: "Sum", updated: Date(), messages: [], model: "sonnet", effort: "medium", folder: "/tmp", unread: false))
        s.gitRoot = ""
        app.sessions.append(s)
        let lead = Ear(), peer = Ear()
        s.engine = lead
        s.engines[app.invite("gpt-6.3-astra", to: s, once: false).id] = peer
        app.setRole(.builder, of: s.members[1].id, in: s)
        app.send(ask, in: s)
        s.live = "@Astra, what is 37 × 19? I'll verify it."; app.finish(s, error: nil)
        s.live = "703"; app.finish(s, error: nil)
        return (s, lead)
    }
    for (ask, told) in [("Ask Astra for 37 × 19, then verify the answer yourself.", true), ("Pide a Astra 37 × 19 y comprueba tú la respuesta.", false)] {
        let (s, lead) = team(ask)
        let back = lead.got.last ?? ""
        check("verify: the returning turn asks for a visible result", back.contains("it's back with you") && back.contains("say in one line") == told, String(back.suffix(120)))
        s.live = "PASS"; app.finish(s, error: nil)
        check("verify: a bare PASS still ends in something you can see", s.messages.last?.author == .notice && s.messages.last?.text.contains("nothing to correct") == true &&
              !s.messages.contains { $0.text == "PASS" } && !s.isWorking && lead.got.count == 2, "\(s.messages.last?.text ?? "") · lead turns \(lead.got.count)")
        check("verify: the next model isn't sent the notice", !app.prompt(for: s.members[1], in: s).contains("nothing to correct"), "")
        app.delete(s)
    }
    for (text, hidden) in [("PASS", true), ("**PASS**.", true), ("pass", true), ("PASS: 161", false), ("Passport", false), ("PASS 703", false)] {
        check("verify: only a bare PASS is taken away · \(text)", AppModel.isPass(said(text)) == hidden, "")
    }

    // Summary
    func sum(_ ask: String, _ answer: String) -> String { BackgroundWork.extract([you(ask), said(answer)])?.text ?? "" }
    let long = "The import now keeps each customer's original currency, converts totals only for display, and writes both values to orders.json so that a refund issued later uses the rate from the day of purchase."
    for (name, ask, answer, want) in [
        ("long sentence", "Fix it.", long + " More later.", long),
        ("abbreviation", "Fix it.", "Rates, e.g. EUR and USD, now load once. Extra.", "Rates, e.g. EUR and USD, now load once."),
        ("title and initial", "Fix it.", "Dr. Smith and J. Doe approved it. Extra.", "Dr. Smith and J. Doe approved it."),
        ("decimal", "Fix it.", "Version 2.10.1 cut the total to 3.14 seconds. Extra.", "Version 2.10.1 cut the total to 3.14 seconds."),
        ("number then sentence", "Fix it.", "The result is 161. It matches.", "The result is 161."),
        ("file name", "Fix it.", "I fixed Cart.swift and app.config.json. Extra.", "I fixed Cart.swift and app.config.json."),
        ("lead-in before code", "Fix it.", "The total is right now.\n\nTo try it, run:\n\n```\nmake test\n```", "The total is right now."),
        ("lead-in before list", "Fix it.", "The total is right now.\n\nNext steps:\n- Run the tests", "The total is right now."),
        ("list", "Fix it.", "- Fixed the total. Tests pass.\n- Updated docs", "Fixed the total."),
        ("Chinese", "修复它。", "总额已修复。所有测试通过。", "总额已修复。"),
        ("Japanese", "直して。", "合計を修正しました。テストは成功です。", "合計を修正しました。"),
        ("Hindi", "ठीक करो।", "कुल ठीक है। सभी परीक्षण पास हुए।", "कुल ठीक है।"),
        ("Arabic", "أصلحه.", "هل تم الإصلاح؟ نعم تم.", "هل تم الإصلاح؟"),
    ] {
        let got = sum(ask, answer)
        check("summary: \(name)", got == want, got)
    }
    let request = "Review the checkout flow and make sure that nobody can change the payment address after the order was placed."
    let topic = sum(request, "Yes")
    check("summary: the request after a one-word answer ends whole", topic.hasSuffix(request), topic)
    let both = BackgroundWork.extract([you(request), said("OK."), you("Go on."), said(long)])?.text ?? ""
    check("summary: the goal gives way before the outcome is cut", both == long, both)
    let endless = sum("Fix it.", String(repeating: "and then the next part ", count: 40))
    check("summary: an endless sentence stops after a word and says so", endless.hasSuffix("part…") || endless.hasSuffix("next…") || endless.hasSuffix("the…") || endless.hasSuffix("then…") || endless.hasSuffix("and…"), "\(endless.count) \(endless.suffix(20))")
}
