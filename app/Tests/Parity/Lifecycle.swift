import Foundation

/// What a chat keeps when a tool is reopened, refused or reconfigured.
@MainActor func lifecycleParity(_ work: URL) {
    let folder = work.appendingPathComponent("lifecycle-" + UUID().uuidString)
    let tool = folder.appendingPathComponent("stub")
    // One stand-in for all three. "broken" in the folder: nothing opens. "gone": only the saved thread doesn't.
    let script = #"""
#!/usr/bin/python3
import json, os, sys
def send(d): print(json.dumps(d), flush=True)
def log(d):
    with open("log", "a") as f: print(json.dumps(d), file=f)
args = sys.argv[1:]
log({"launch": args[args.index("--effort")+1] if "--effort" in args else "server",
     "mode": args[args.index("--permission-mode")+1] if "--permission-mode" in args else None})
for line in sys.stdin:
    m = json.loads(line)
    if m.get("type") == "control_request":
        r = m["request"]; log(r)
        if r["subtype"] == "mcp_status":
            send({"type":"control_response","response":{"request_id":m["request_id"],"subtype":"success","response":{"mcpServers":[{"name":"here","status":"connected"}]}}})
        else:
            ok = not os.path.exists("refuse")
            send({"type":"control_response","response":{"request_id":m["request_id"],"subtype":"success" if ok else "error"}})
    elif m.get("type") == "user":
        log({"user": True})
        send({"type":"system","subtype":"init","session_id":"lifecycle-thread","model":"sonnet"})
        send({"type":"result","subtype":"success","is_error":False,"result":"ok"})
    elif "method" in m and "id" in m:
        k = m["method"]; log({"method": k})
        broken, gone = os.path.exists("broken"), os.path.exists("gone")
        if k in ("thread/resume", "session/load") and (broken or gone) or k in ("thread/start", "session/new") and broken:
            send({"jsonrpc":"2.0","id":m["id"],"error":{"code":-32603,"message":"could not load settings"}}); continue
        if k in ("thread/resume", "thread/start"): r = {"thread":{"id":"old" if k == "thread/resume" else "new"},"model":"gpt"}
        elif k == "session/new": r = {"sessionId":"new"}
        elif k == "turn/start": r = {"turn":{"id":"t"}}
        else: r = {}
        send({"jsonrpc":"2.0","id":m["id"],"result":r})
"""#
    let codex = CodexEngine.executable, grok = GrokEngine.executable
    let up = UserDefaults.standard.dictionary(forKey: "connectionsUp")
    defer {
        CodexEngine.executable = codex; GrokEngine.executable = grok
        UserDefaults.standard.set(up, forKey: "connectionsUp")
        ["old", "new", "lifecycle-thread"].forEach { Told.store($0, nil) }
    }
    func wait(_ secs: Double, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(secs)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
    func log() -> [String] {
        ((try? String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    func flag(_ name: String, _ on: Bool) {
        let file = folder.appendingPathComponent(name)
        if on { try? Data().write(to: file) } else { try? FileManager.default.removeItem(at: file) }
    }
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try script.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        CodexEngine.executable = tool; GrokEngine.executable = tool
        for name in ["Codex", "Grok"] {
            var lost = 0, errors: [String] = [], started: [String] = []
            let hear: ([EngineEvent]) -> Void = { for e in $0 {
                switch e {
                case .lostThread: lost += 1
                case let .turnDone(e?): errors.append(e)
                case let .started(id, _): started.append(id)
                default: break
                }
            } }
            let engine: any ModelEngine = name == "Codex"
                ? CodexEngine(sessionId: "old", model: "gpt-6.3-astra", effort: "low", folder: folder, onEvents: hear)
                : GrokEngine(sessionId: "old", model: "grok-4.7", effort: "low", folder: folder, onEvents: hear)
            flag("broken", true)
            try engine.send("Hello", attachments: [])
            wait(6) { !errors.isEmpty }
            check("Lifecycle · \(name) keeps the saved chat when nothing can open", lost == 0 && errors.count == 1 && engine.sessionId == "old", "lost \(lost) \(errors)")
            engine.shutdown(); flag("broken", false)
            try engine.send("Hello", attachments: [])
            wait(6) { !started.isEmpty }
            check("Lifecycle · \(name) carries on in the saved chat once that's fixed", started.first == "old" && lost == 0, "\(started)")
            engine.shutdown(); flag("gone", true); started = []
            try engine.send("Hello", attachments: [])
            wait(6) { !started.isEmpty }
            check("Lifecycle · \(name) still replaces a chat that is really gone", started.first == "new" && lost == 1, "\(started) lost \(lost)")
            engine.shutdown(); flag("gone", false)
        }

        // Claude: thinking changes live, with a fresh start when that's refused.
        var done = 0
        let claude = ClaudeEngine(sessionId: "lifecycle-thread", model: "sonnet", effort: "low", folder: folder) { for case .turnDone in $0 { done += 1 } }
        claude.program = tool
        func say() throws { let n = done; try claude.send("Hello"); wait(9) { done > n } }
        func launches() -> Int { log().filter { $0.contains(#""launch""#) }.count }
        try say()
        var n = launches()
        claude.effort = "high"
        wait(0.6) { false }
        try say()
        check("Lifecycle · Claude's thinking level changes without a restart", launches() == n && log().contains { $0.contains(#""effortLevel": "high""#) }, "\(launches() - n)")
        flag("refuse", true)
        claude.effort = "max"
        wait(0.6) { false }
        try say()
        check("Lifecycle · a refused thinking level starts Claude again with it", launches() == n + 1 && log().last { $0.contains(#""launch""#) }?.contains("max") == true, "\(launches() - n)")
        flag("refuse", false)
        n = launches()
        claude.access = .full
        try say()
        check("Lifecycle · Full access starts Claude again, since a running one refuses it", launches() == n + 1 && log().last { $0.contains(#""launch""#) }?.contains("bypassPermissions") == true, "")
        claude.access = .ask; claude.access = .full
        try say()
        check("Lifecycle · a Claude that began with Full access can go back to it live", launches() == n + 1, "")
        var off = claude.tools
        off.offConnections = ["here"]
        claude.tools = off
        wait(0.5) { false }
        check("Lifecycle · turning a connection off never touches Claude's saved settings", log().contains { $0.contains("mcp__here") } && !log().contains { $0.contains("mcp_toggle") }, "")
        claude.shutdown()
    } catch { check("Lifecycle · local fixture", false, error.localizedDescription) }

    let here: [[String: Any]] = [["name": "here", "status": "connected"]]
    var startup = ClaudeToolStartup(expected: ["here", "removed"], disabled: [])
    _ = startup.observe(here, poll: 1, elapsed: 1); _ = startup.observe(here, poll: 2, elapsed: 5)
    var waiting = ClaudeToolStartup(expected: ["here", "slow"], disabled: [])
    _ = waiting.observe(here + [["name": "slow", "status": "pending"]], poll: 1, elapsed: 5)
    check("Lifecycle · a removed connection stops holding later starts, a slow one stays expected",
          startup.gone == ["removed"] && waiting.gone.isEmpty && ClaudeToolStartup(expected: ["x"], disabled: []).gone.isEmpty, "")

    var use = GrokStreamUsage()
    for _ in 0..<2 { use.observe(["usage": ["input_tokens": 1000, "cache_read_input_tokens": 15, "output_tokens": 10]]) }
    let top: [String: Any] = ["inputTokens": 1015, "outputTokens": 10]
    let nested: [String: Any] = ["inputTokens": 4060, "outputTokens": 40, "cachedReadTokens": 60, "modelCalls": 4]
    let whole = use.finish(["_meta": top.merging(["usage": nested]) { a, _ in a }])
    check("Lifecycle · Grok's helpers are counted", whole?.read == 4060 && whole?.written == 40 && whole?.partial == nil, "\(String(describing: whole))")
    let small = use.finish(["_meta": top.merging(["usage": ["inputTokens": 5, "outputTokens": 1, "modelCalls": 1]]) { a, _ in a }])
    check("Lifecycle · a Grok total below what was seen is not used", (small?.read ?? 0) >= 1015, "\(String(describing: small))")
}
