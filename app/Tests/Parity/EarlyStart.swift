import Foundation

/// Claude Code opened ahead of a message, and what happens to the message when that goes wrong.
@MainActor func earlyStartParity(_ work: URL) {
    let folder = work.appendingPathComponent("early-start-" + UUID().uuidString)
    let program = folder.appendingPathComponent("stub")
    let script = #"""
#!/usr/bin/python3
import json, os, sys
def send(**d): print(json.dumps(d), flush=True)
args = sys.argv
resumed = args[args.index("--resume")+1] if "--resume" in args else None
def log(value):
    with open("log", "a") as f: print(value, file=f)
log("start " + str(resumed) + (" fork" if "--fork-session" in args else ""))
if resumed == "dead":
    if not os.path.exists("silent"): send(type="result", subtype="error_during_execution", is_error=True, startup_failure_reason="resume_target_not_found")
    sys.exit(1)
for line in sys.stdin:
    msg = json.loads(line)
    kind = msg.get("request", {}).get("subtype")
    if kind == "mcp_status" and not os.path.exists("slow"):
        send(type="control_response", response={"request_id":msg["request_id"],"subtype":"success","response":{"mcpServers":[{"name":"tracker","status":"connected"}]}})
    elif msg["type"] == "user":
        log("user " + " | ".join(b.get("text", "") for b in msg["message"]["content"]))
        send(type="system", subtype="init", session_id="fresh", model="sonnet")
        send(type="result", subtype="success", is_error=False, result="ok", usage={"input_tokens":20,"output_tokens":2})
"""#
    let defaults = UserDefaults.standard
    let saved = ["connectionsUp", "connectionsMissing", "deferredThreads"].map { ($0, defaults.object(forKey: $0)) }
    defer { saved.forEach { defaults.set($0.1, forKey: $0.0) }; Told.store("fresh", nil); Told.store("dead", nil); Told.store("old", nil) }
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try script.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        var done: [String?] = [], exits = 0, lost = 0
        var engine: ClaudeEngine!
        func make(_ thread: String) {
            engine?.shutdown()
            done = []; exits = 0; lost = 0
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("log"))
            engine = ClaudeEngine(sessionId: thread, model: "sonnet", effort: "medium", folder: folder) { events in
                for e in events {
                    switch e {
                    case let .started(thread, _): engine.sessionId = thread
                    case let .turnDone(error): done.append(error)
                    case .exited: exits += 1
                    case .lostThread: lost += 1
                    default: break
                    }
                }
            }
            engine.program = program
            engine.recap = { "Saved chat so far." }
        }
        func flag(_ name: String, _ on: Bool) {
            let at = folder.appendingPathComponent(name)
            if on { try? Data().write(to: at) } else { try? FileManager.default.removeItem(at: at) }
        }
        func log() -> [String] {
            ((try? String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func wait(_ seconds: Double = 10, _ ok: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !ok(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        for silent in [false, true] {
            flag("silent", silent)
            make("dead")
            engine.prewarm()
            wait(1.5) { false }       // your files are still being saved
            let early = (done.count, exits)
            try engine.send("Carry on.")
            wait { !done.isEmpty || exits > 0 }
            let heard = log().filter { $0.hasPrefix("user") }
            if silent {
                check("Early start · closing without a reason isn't blamed on a message not sent yet, then is reported", early == (0, 0) && exits == 1 && done.isEmpty, "early \(early), exits \(exits)")
            } else {
                check("Early start · a saved thread that's gone keeps your message",
                      early == (0, 0) && done == [nil] && exits == 0 && lost == 1 && heard.count == 1 && heard[0].contains("Saved chat so far.") && heard[0].contains("Carry on."),
                      "early \(early), done \(done), lost \(lost), \(log())")
            }
        }

        make("old")
        engine.rewind(to: "reply-1")
        engine.prewarm()
        wait { !log().isEmpty }
        engine.access = .full         // needs a fresh process
        try engine.send("Again.")
        wait { !done.isEmpty }
        engine.restartBeforeNextMessage = true
        try engine.send("More.")
        wait { done.count == 2 }
        check("Early start · a message you took back stays out after a restart", log().filter { $0.hasPrefix("start") } == ["start old fork", "start old fork", "start fresh"], "\(log())")

        flag("slow", true)
        make("old")
        engine.access = .ask
        try engine.send("First.")
        engine.stop()
        flag("slow", false)
        engine.shutdown()
        try engine.send("Second.")
        wait { done.count == 2 }
        check("Early start · a Stop before sending doesn't send what you stopped", log().filter { $0.hasPrefix("user") }.count == 1 && !log().joined().contains("First."), "\(log())")
        engine.shutdown()

        // An account seen for the first time isn't a change of account.
        let model = AppModel.shared, chat = model.newSession()
        let mine = ClaudeEngine(sessionId: nil, model: "sonnet", effort: "medium", folder: folder) { _ in }
        chat.engine = mine
        defer { model.sessions.removeAll { $0 === chat } }
        model.resetUsage(for: .claude, firstLook: true)
        let first = mine.restartBeforeNextMessage
        model.resetUsage(for: .claude)
        check("Early start · only a change of account restarts Claude", !first && mine.restartBeforeNextMessage, "")
    } catch { check("Early start · local fixture", false, error.localizedDescription) }
}
