import AppKit
import Foundation

// Speed kit: how long Harness takes around each model. Times from send to first word and to done,
// for a fresh chat, a second message, and a chat resumed after a restart.
MainActor.assumeIsolated {
    _ = NSApplication.shared
    let work = URL(fileURLWithPath: CommandLine.arguments[1])
    let only = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "all"
    let app = AppModel.shared

    func run(_ s: Session, _ text: String) -> (first: Double, done: Double) {
        let t0 = Date(); var first: Double = -1
        app.send(text, in: s)
        let end = t0.addingTimeInterval(180)
        while (s.isWorking) && Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            if first < 0 && !s.live.isEmpty { first = Date().timeIntervalSince(t0) }
            if let a = s.approvals.first { app.answer(a, in: s, allow: true) }
        }
        let done = Date().timeIntervalSince(t0)
        if first < 0, let m = s.messages.last, m.author == .claude, !m.text.isEmpty { first = done }
        return (first, done)
    }
    func fmt(_ x: (first: Double, done: Double)) -> String { String(format: "first %.2fs  done %.2fs", x.first, x.done) }

    for (label, model) in [("claude", "sonnet"), ("gpt", "gpt-6.2-sol"), ("grok", "grok-4.7")] where only == "all" || only == label {
        let s = app.newSession()
        s.model = model; s.effort = "low"; s.folder = work
        app.setAccess(s, .acceptEdits)
        // Opened, then 2 seconds of typing: the tool starts early.
        app.prewarm(s)
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let cold = run(s, "Reply with exactly: OK")
        let warm = run(s, "Reply with exactly: OK again")
        // Resume: a new process for the same chat, as after reopening Harness.
        s.engine?.shutdown(); s.engine = nil
        app.prewarm(s)
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let resumed = run(s, "Reply with exactly: OK once more")
        print("\(label)\tcold: \(fmt(cold))\twarm: \(fmt(warm))\tresumed: \(fmt(resumed))")
        app.delete(s)
    }
    app.shutdownAll()
    exit(0)
}
