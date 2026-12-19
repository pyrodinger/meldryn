import SwiftUI
import AppKit

/// Exercise the actual SwiftUI layout with synthetic team turns, without a provider.
@MainActor func chatScrollParity(_ app: AppModel, work: URL) {
    // When the display sleeps, AppKit stops ticking both animated jumps and
    // wheel events, even for a hidden window. Exercise the same positions and
    // notifications synchronously in that case. Leave awake wheel tests intact.
    let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
    let preferences = UserDefaults.standard
    let previousMotion = preferences.object(forKey: "reduceMotion")
    if asleep { preferences.set(true, forKey: "reduceMotion") }
    defer { if asleep { preferences.set(previousMotion, forKey: "reduceMotion") } }
    let lead = Member(model: "gpt-6.3-astra", effort: "medium", role: .lead)
    let reviewer = Member(model: "grok-4.7", effort: "medium", role: .reviewer)
    let history = (0..<24).map { ChatMessage(author: $0.isMultiple(of: 2) ? .you : .claude,
                                            text: "Earlier message \($0)\n\nEarlier paragraph.") }
    let s = Session(record: SessionRecord(id: UUID(), title: "Scrolling", updated: Date(), messages: history,
                                          model: lead.model, effort: lead.effort, folder: work.path, unread: false))
    s.members = [lead, reviewer]
    s.speaker = lead.id
    let window = NSWindow(contentRect: NSRect(x: 10, y: 10, width: 850, height: 620),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: ChatView(session: s).environment(app).environment(Accounts.shared))
    window.contentView = host
    // Keep the view attached to a real window for layout without ever ordering it on screen.
    window.isExcludedFromWindowsMenu = true
    defer {
        check("Scroll · fixture stays offscreen", !window.isVisible && !window.isKeyWindow, "")
        window.close()
    }
    func settle(_ seconds: Double = 0.5) {
        let until = Date().addingTimeInterval(seconds)
        repeat {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            RunLoop.main.run(until: min(until, Date().addingTimeInterval(0.016)))
        } while Date() < until
    }
    func scrolls(_ v: NSView) -> [NSScrollView] {
        if let scroll = v as? NSScrollView { return [scroll] }
        return v.subviews.flatMap { scrolls($0) }
    }
    settle()
    guard let scroll = scrolls(host).max(by: { $0.bounds.height < $1.bounds.height }),
          let doc = scroll.documentView, scroll.bounds.height > 100 else {
        return check("Scroll · conversation mounted", false, "Missing transcript scroll view")
    }
    func gap() -> CGFloat { doc.bounds.maxY - scroll.documentVisibleRect.maxY }
    func atEnd(_ name: String) {
        check("Scroll · " + name, abs(gap()) < 3, "gap \(gap()), document \(doc.bounds.height), visible \(scroll.documentVisibleRect)")
    }
    atEnd("long chat opens at latest")
    NotificationCenter.default.post(name: .findInConversation, object: nil)
    settle()
    atEnd("opening Find below the title keeps the latest reply visible")
    NotificationCenter.default.post(name: .returnToReading, object: nil)
    settle()
    atEnd("closing Find preserves following")
    s.jumpTarget = history[0].id
    settle()
    check("Scroll · jump to first prompt reaches the top inset", scroll.documentVisibleRect.minY <= 9,
          "visible \(scroll.documentVisibleRect)")
    s.jumpTarget = history[2].id
    settle()
    check("Scroll · explicit jump pauses following", gap() > 200, "gap \(gap())")
    let reading = scroll.documentVisibleRect.minY
    NotificationCenter.default.post(name: .findInConversation, object: nil)
    settle()
    check("Scroll · Find leaves older messages in view", gap() > 200 && abs(scroll.documentVisibleRect.minY - reading) < 80,
          "before \(reading), now \(scroll.documentVisibleRect.minY)")
    NotificationCenter.default.post(name: .returnToReading, object: nil)
    settle()
    check("Scroll · returning from Find keeps the reading position", abs(scroll.documentVisibleRect.minY - reading) < 3,
          "before \(reading), now \(scroll.documentVisibleRect.minY)")
    NotificationCenter.default.post(name: .scrollChatToEnd, object: nil)
    s.messages.append(ChatMessage(author: .you, text: "Check both files"))
    s.state = .working(since: Date(), activity: "Starting")
    let line = "A new paragraph in the reply covering progress, details and checks.\n\n"
    for _ in 0..<22 {
        s.live += line
        settle(0.035)
    }
    settle()
    atEnd("sending from history follows the stream")
    s.messages.append(ChatMessage(author: .claude, text: s.live, speaker: lead.model, role: "Lead"))
    s.live = ""
    s.speaker = reviewer.id
    s.model = reviewer.model
    settle(0.09)
    s.live = String(repeating: line, count: 19)
    settle()
    atEnd("reviewer handoff and large burst")
    window.setContentSize(NSSize(width: 740, height: 445))
    settle()
    atEnd("viewport shrinks without new text")

    // Deliver wheel events only to this fixture's transcript.
    func wheel(_ pixels: Int32) {
        if asleep {
            let visible = scroll.documentVisibleRect
            let y = min(doc.bounds.maxY - visible.height, max(0, visible.minY - CGFloat(pixels)))
            doc.scroll(NSPoint(x: visible.minX, y: y))
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            settle(0.25)
            return
        }
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                               wheel1: pixels, wheel2: 0, wheel3: 0),
              let event = NSEvent(cgEvent: cg) else { return }
        scroll.scrollWheel(with: event)
        settle(0.25)
    }
    wheel(280)
    let paused = gap()
    s.live += String(repeating: line, count: 8)
    settle()
    check("Scroll · reading older replies survives incoming text", paused > 60 && gap() > paused + 60,
          "prior gap \(paused), now \(gap())")
    wheel(-1600)
    settle()
    s.live += String(repeating: line, count: 7)
    settle()
    atEnd("scrolling back down resumes following")
    let streamingHeight = doc.bounds.height
    s.draftText = "One more check"
    s.messages.append(ChatMessage(author: .claude, text: s.live, speaker: reviewer.model, role: "Reviewer", step: UUID()))
    s.live = ""
    s.state = .idle
    settle()
    atEnd("final reply and composer settle together")
    check("Scroll · finishing a visible team step keeps its body expanded while drafting",
          doc.bounds.height > streamingHeight - 120 && s.draftText == "One more check",
          "stream \(streamingHeight), completed \(doc.bounds.height)")
    check("Scroll · followed replies stay read", s.chatState.firstUnread == nil, "")
    s.jumpTarget = history[1].id
    settle()
    let last = ChatMessage(author: .claude, text: "Ready.")
    s.messages.append(last)
    settle()
    check("Scroll · new reply preserves reading position", s.chatState.firstUnread == last.id && gap() > 200,
          "gap \(gap()), unread \(s.chatState.firstUnread == last.id)")
    s.jumpTarget = last.id
    settle()
    check("Scroll · jumping to a short last reply restores following", s.chatState.firstUnread == nil && abs(gap()) < 3, "gap \(gap())")
    if let notice = UsageNotice(.openai, window: "weekly", used: 0.76, resetsAt: Date().addingTimeInterval(3600)) {
        app.showUsageNotice(notice, in: s)
        settle()
        atEnd("usage warning appears above the composer")
        if let warning = s.messages.last { app.dismissUsageNotice(warning, in: s) }
        settle()
        atEnd("dismissing an advisory leaves the reply in view")
    }
}
