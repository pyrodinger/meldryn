import Foundation

/// A chat that opened without connectors, where Claude turns out to need one: the app connects them and the same
/// reply carries on. The stand-in refuses the tool exactly as Claude Code does.
@MainActor func missedToolParity(_ work: URL) {
    let folder = work.appendingPathComponent("missed-tool-" + UUID().uuidString)
    let program = folder.appendingPathComponent("stub")
    let id = UUID().uuidString
    let script = #"""
#!/usr/bin/python3
import json, sys
def send(**d): print(json.dumps(d), flush=True)
strict = "--strict-mcp-config" in sys.argv
def log(value):
    with open("log", "a") as f: print(json.dumps(value), file=f)
log(dict(start="light" if strict else "full", resume="--resume" in sys.argv, access=sys.argv[sys.argv.index("--permission-mode")+1]))
for line in sys.stdin:
    msg = json.loads(line)
    kind = msg.get("request", {}).get("subtype")
    if kind == "mcp_status":
        send(type="control_response", response={"request_id":msg["request_id"],"subtype":"success","response":{"mcpServers":[{"name":"tracker","status":"connected"}]}})
    elif kind == "interrupt":
        log("interrupt")
        send(type="result", subtype="error_during_execution", is_error=True, result="", usage={"input_tokens":10,"output_tokens":1})
    elif msg["type"] == "user":
        text = [b.get("text") for b in msg["message"]["content"]]
        log(dict(user=text))
        send(type="system", subtype="init", session_id="\#(id)", model="sonnet")
        if strict and "ticket" in text[0]:
            send(type="assistant", message={"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"ToolSearch","input":{"query":"tracker"}}]})
            send(type="user", message={"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"No matching deferred tools found"}]})
        else:
            send(type="result", subtype="success", is_error=False, result="ok", usage={"input_tokens":20,"output_tokens":2})
"""#
    let defaults = UserDefaults.standard
    let up = defaults.dictionary(forKey: "connectionsUp"), threads = defaults.stringArray(forKey: "deferredThreads")
    defer { defaults.set(up, forKey: "connectionsUp"); defaults.set(threads, forKey: "deferredThreads"); Told.store(id, nil) }
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try script.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        var done: [String?] = [], used = 0, activity: [String] = []
        func make(_ thread: String?) -> ClaudeEngine {
            var engine: ClaudeEngine!
            engine = ClaudeEngine(sessionId: thread, model: "sonnet", effort: "medium", folder: folder) { [weak holder = Holder.shared] events in
                for e in events {
                    switch e {
                    case let .started(thread, _): holder?.engine?.sessionId = thread
                    case let .turnDone(error): done.append(error)
                    case let .turnTokens(t): used += t.total
                    case let .activity(a): activity.append(a)
                    default: break
                    }
                }
            }
            engine.program = program
            engine.access = .acceptEdits
            Holder.shared.engine = engine
            return engine
        }
        func log() -> [String] {
            ((try? String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func say(_ engine: ClaudeEngine, _ text: String, _ scope: ClaudeConnectors) throws {
            let n = done.count
            try engine.sendRequest(text, attachments: [], connectors: scope)
            let end = Date().addingTimeInterval(10)
            while done.count == n, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        let engine = make(nil)
        try say(engine, "Add two numbers.", .deferDiscovery)
        let before = log()
        check("Missed tool · a chat that needs none stays light and asks for nothing more", before.count == 2 && before[0].contains("light") && done == [nil], "\(before)")
        engine.shutdown()

        done = []; used = 0
        let again = make(id)
        again.prewarm()
        try say(again, "Multiply them.", .deferDiscovery)
        let reopened = log().dropFirst(before.count)
        check("Missed tool · reopening the app keeps a light chat light", reopened.filter { $0.contains("start") }.allSatisfy { $0.contains("light") && $0.contains(#""resume": true"#) }, "\(reopened)")

        done = []; used = 0; activity = []
        let mark = log().count
        try say(again, "Look up ticket 42.", .deferDiscovery)
        let rows = Array(log().dropFirst(mark))
        let sent = rows.filter { $0.contains(#""user""#) }
        check("Missed tool · the same reply carries on with every connector", done == [nil] && rows.contains { $0.contains("interrupt") } &&
              rows.contains { $0.contains(#""start": "full""#) && $0.contains(#""resume": true"#) } && sent.count == 2 && sent.last?.contains("paused this reply") == true, "\(rows)")
        check("Missed tool · access is unchanged by the reconnect", rows.filter { $0.contains("start") }.allSatisfy { $0.contains("acceptEdits") }, "")
        check("Missed tool · both parts of the reply are counted", used == 33 && activity.contains("Connecting your tools"), "\(used)")
        let after = log().count
        try say(again, "Look up ticket 43.", .deferDiscovery)
        check("Missed tool · the chat keeps its connectors afterwards", log().dropFirst(after).filter { $0.contains("start") }.isEmpty && done.count == 2, "\(log().dropFirst(after))")
        again.shutdown()

        func use(_ id: String, _ name: String, by helper: String? = nil) -> [String: Any] {
            var row: [String: Any] = ["type": "assistant", "message": ["content": [["type": "tool_use", "id": id, "name": name, "input": [:]]]]]
            row["parent_tool_use_id"] = helper
            return row
        }
        func result(_ id: String, _ text: String, by helper: String? = nil) -> [String: Any] {
            var row: [String: Any] = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": id, "content": text]]]]
            row["parent_tool_use_id"] = helper
            return row
        }
        let none = "No matching deferred tools found"
        func ready(_ rows: [[String: Any]]) -> [Bool] {
            var missed = MissedTool()
            return rows.map { missed.observe($0); return missed.ready }
        }
        check("Missed tool · only a failed search counts, not words in a file", ready([use("x", "Read"), result("x", none)]) == [false, false], "")
        check("Missed tool · a command or card still open is finished first",
              ready([use("a", "ToolSearch"), use("b", "Bash"), result("a", none), result("b", "ok")]) == [false, false, false, true], "")
        check("Missed tool · a helper finishes its work before anything reconnects",
              ready([use("h", "Agent"), use("s", "ToolSearch", by: "h"), result("s", none, by: "h"), result("h", "Found half of it")]) == [false, false, false, true], "")
        let notice: [String: Any] = ["type": "system", "subtype": "task_notification", "tool_use_id": "h"]
        check("Missed tool · work in the background isn't cut off",
              ready([use("h", "Agent"), result("h", "Async agent launched successfully."), use("a", "ToolSearch"), result("a", none), notice]) == [false, false, false, false, true], "")
        check("Missed tool · a miss doesn't carry into the next message",
              ready([use("h", "Monitor"), result("h", "started"), use("a", "ToolSearch"), result("a", none), ["type": "result"], notice]).allSatisfy { !$0 }, "")
        let links = "Web search results for query: x\n" + String(repeating: "a ", count: 1500) + "https://example.com/middle " + String(repeating: "b ", count: 3000)
        check("Results · links in a long web search are kept", AppModel.urls(in: Step.kept(links)) == ["https://example.com/middle"], "")
        var quoted = ChatMessage(author: .you, text: "Go on.")
        quoted.quote = "One.\r\nNo tools."
        check("No tools · every line of a quote stays marked as quoted", quoted.forModel.contains("\n> No tools."), quoted.forModel)
    } catch { check("Missed tool · local fixture", false, error.localizedDescription) }
}

@MainActor private final class Holder { static let shared = Holder(); var engine: ClaudeEngine? }
