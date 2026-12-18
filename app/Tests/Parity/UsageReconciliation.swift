import Foundation

@MainActor func reconciliationParity() {
    let app = AppModel.shared
    func chat(_ thread: String) -> (Session, Ear) {
        let s = Session(record: SessionRecord(id: UUID(), title: "New session", updated: Date(), messages: [],
                                               model: "gpt-6.3-astra", effort: "medium", folder: app.scratch.path,
                                               unread: false, access: .plan))
        let e = Ear()
        e.model = s.model
        s.engine = e
        e.sessionId = thread
        s.claudeSessionId = thread
        s.gitRoot = ""
        app.sessions.append(s)
        return (s,e)
    }
    let (a, provider) = chat("alpha")
    let (b, other) = chat("beta")
    defer { app.delete(a); app.delete(b) }
    for (s,e) in [(a,provider),(b,other)] {
        app.send("First turn", in:s)
        check("No fabricated history on first turn", AppModel.transcript(s, lost:true, before:0).isEmpty, "")
        app.hear([.lostThread],from:e,in:s)
        check("Fresh thread has no recovery warning", !s.messages.contains { $0.warn == true }, "")
        app.hear([.submitted, .text("Test"), .usageIdentity(thread:e.sessionId!,turn:"one"),.turnDone(error:nil)],from:e,in:s)
    }
    let receipt = a.messages.last?.receipt
    let use = TokenUse(read: 16048,cached: 100,written:3)
    let event = EngineEvent.lateUsage(thread:"alpha", turn:"one", use:use)
    app.hear([event], from:other, in:b)
    check("Late totals cannot cross threads even with the same turn id", b.messages.last?.tokens == nil, "")
    let next = Ear()
    next.model = "sonnet"
    a.engine = next
    app.send("Next",in:a)
    app.hear([event,event],from:provider,in:a)
    check("Parked engine corrects only its own saved reply", a.turnTokens == nil && a.countedReplies.count == 1 &&
          a.countedReplies.first?.tokens == use && a.isWorking, "")
    app.hear([.lostThread],from:next,in:a)
    check("Existing thread retains a recovery notice", a.messages.contains { $0.warn == true }, "")
    app.hear([.text("OK"),.turnTokens(TokenUse(read: 4, written: 1)),.turnDone(error:nil)],from:next,in:a)
    let reread = Session(record:a.record)
    let sum = UsageTotals(reread.countedReplies)
    check("Restored totals include exactly one correction", sum.total.value == 16056 && !sum.total.incomplete, "")
    Readings.flush()
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let data = (try? Data(contentsOf: Readings.file)) ?? Data()
    let seen = data.split(separator:10).compactMap { try? decoder.decode(Reading.self,from:Data($0)) }
        .filter { $0.reply == receipt?.id }
    check("Late correction updates one original diagnostic", seen.count == 1 && seen.first?.read == 16048 &&
          seen.first?.cached == 100 && seen.first?.written == 3, "")
    if let last = a.messages.last(where: { $0.author == .you }),
       let record = LongChat.edited(a, before:last.id, text:last.text) {
        let derived = Session(record:record)
        check("A retry branch owes no tokens for inherited history", derived.countedReplies.isEmpty, "")
    } else { check("Can make a retry branch",false,"") }
    let old = a.messages.removeLast()
    a.retainUsage(old)
    check("Hidden work remains counted without retaining content", UsageTotals(a.countedReplies).total.value == 16056 &&
          a.hiddenUsage.last?.text.isEmpty == true && a.hiddenUsage.last?.steps == nil, "")
    let words = [ChatMessage(author:.you,text:"No tools. Reply with only the result of 37 times 19."),
                 ChatMessage(author:.claude,text:"37 × 19 = **703**"),
                 ChatMessage(author:.you,text:"No tools. Add 41 to your previous result. Reply with just the new number."),
                 ChatMessage(author:.claude,text:"744")]
    check("Arithmetic with Markdown in an earlier live reply", BackgroundWork.extract(words)?.text ==
          "37 times 19. · Added 41 to the previous result of 703, producing 744.", "")
}
