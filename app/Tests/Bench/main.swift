import AppKit
import Foundation

// One benchmark run through Meldryn's own code: reads a job as JSON on stdin, sends each message as you would,
// and prints one line of JSON with the replies, the tools used, the tokens and the timings. See scripts/bench.sh.
MainActor.assumeIsolated {
    _ = NSApplication.shared
    let job = (try! JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile())) as! [String: Any]
    let app = AppModel.shared
    Titler.standIn = { _ in "" }   // counted apart, so a run measures the model and not the title
    let s = app.newSession()
    s.titled = true
    s.model = job["model"] as! String; s.effort = job["effort"] as! String
    s.folder = URL(fileURLWithPath: job["folder"] as! String)
    app.setAccess(s, .acceptEdits)
    let limit = job["seconds"] as? Double ?? 600
    if job["prewarm"] as? Bool == true { app.prewarm(s); RunLoop.main.run(until: Date().addingTimeInterval(2)) }
    var turns: [[String: Any]] = []
    for text in job["prompts"] as! [String] {
        let t0 = Date(); var first: Double?, words: Double?, asked = 0, words0 = 0
        app.send(text, in: s)
        while s.isWorking, Date().timeIntervalSince(t0) < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            if first == nil, !s.live.isEmpty || !s.liveSteps.isEmpty || !s.liveThinking.isEmpty { first = Date().timeIntervalSince(t0) }
            if words == nil, !s.live.isEmpty { words = Date().timeIntervalSince(t0) }
            if let a = s.approvals.first { asked += 1; app.answer(a, in: s, allow: true) }
            if let q = s.questions.first {
                words0 += 1
                app.answer(q, in: s, answers: Dictionary(q.items.map { ($0.question, $0.options.first?.0 ?? "Yes") }, uniquingKeysWith: { a, _ in a }))
            }
        }
        if s.isWorking { app.stop(s); RunLoop.main.run(until: Date().addingTimeInterval(2)) }
        let done = Date().timeIntervalSince(t0)
        let m = s.messages.last { $0.author == .claude }
        let u = m?.tokens ?? TokenUse()
        turns.append(["reply": m?.text ?? "", "error": m?.error as Any? ?? NSNull(), "stopped": m?.stopped ?? false,
                      "tools": (m?.steps ?? []).map(\.tool), "approvals": asked, "questions": words0,
                      "first": first ?? words ?? done, "text": words ?? done, "total": done,
                      "read": u.read, "cached": u.cached, "made": u.made ?? 0, "written": u.written, "thought": u.thought ?? 0])
    }
    let id = s.claudeSessionId ?? ""
    app.shutdownAll()
    print(String(data: try! JSONSerialization.data(withJSONObject: ["session": id, "turns": turns]), encoding: .utf8)!)
    exit(0)
}
