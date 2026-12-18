import Foundation

/// Grok fixes Full and Auto when a session opens and ignores a later set_mode. This server does the same, and
/// asks before a command only when the session it has open says so.
@MainActor func grokAccessParity(_ work: URL) {
    let folder = work.appendingPathComponent("Grok access " + UUID().uuidString)
    let tool = folder.appendingPathComponent("grok")
    let server = #"""
#!/usr/bin/python3
import json, os, sys
def say(**msg): print(json.dumps(msg), flush=True)
def record(value):
    with open("events", "a") as f: print(value, file=f)
yolo = auto = False
plan = os.path.exists("plan")
held = None
for line in sys.stdin:
    req = json.loads(line)
    method, key, p = req.get("method"), req.get("id"), req.get("params") or {}
    result = {}
    if method in ("session/new", "session/load"):
        yolo, auto = p["_meta"]["yoloMode"], p["_meta"]["autoMode"]
        record(method.split("/")[1])
        result = {"sessionId": "one", "configOptions": [{"id": "model", "currentValue": "grok-4.7"}, {"id": "reasoning_effort", "currentValue": "high"}]}
    elif method == "session/set_mode":
        if p["modeId"] not in ("default", "plan"):
            say(id=key, error={"code": -32602, "message": "Invalid params", "data": "unknown mode id"})
            continue
        plan = p["modeId"] == "plan"
        if plan: open("plan", "w").close()
        elif os.path.exists("plan"): os.remove("plan")
    elif method == "session/prompt":
        body = p["prompt"][0]["text"]
        record(body + ": " + ("full" if yolo else "auto" if auto else "asks") + (" plan" if plan else ""))
        if body == "long":
            held = key
            continue
        result = {"stopReason": "end_turn"}
    elif method == "session/cancel":
        record("cancelled")
        if os.path.exists("deaf"): continue
        say(id=held, result={"stopReason": "cancelled"})
        continue
    elif method is None: continue
    say(id=key, result=result)
"""#
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try server.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let original = GrokEngine.executable
        GrokEngine.executable = tool
        defer { GrokEngine.executable = original; Told.store("one", nil) }
        var done: [String?] = []
        let engine = GrokEngine(sessionId: nil, model: "grok-4.7", effort: "high", folder: folder) { events in
            for case let .turnDone(error) in events { done.append(error) }
        }
        defer { engine.shutdown() }
        func events() -> [String] {
            ((try? String(contentsOf: folder.appendingPathComponent("events"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func wait(_ ok: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !ok(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        func say(_ text: String) throws -> String {
            let n = done.count
            try engine.send(text)
            wait { done.count > n }
            return events().last { $0.hasPrefix(text + ":") } ?? "no reply"
        }
        engine.access = .full
        let full = try say("a")
        engine.access = .ask
        let ask = try say("b")
        check("Grok access · Full lowered to Ask asks again", full == "a: full" && ask == "b: asks", "\(full), \(ask)")
        check("Grok access · lowering keeps the same session", events().filter { $0 == "new" }.count == 1 && events().contains("load"), "\(events())")
        engine.access = .full
        _ = try say("c")
        engine.access = .plan
        let plan = try say("d")
        check("Grok access · Full lowered to Plan is Plan, without Full", plan == "d: asks plan", plan)
        engine.access = .full
        let raised = try say("e")
        check("Grok access · Plan raised to Full leaves Plan", raised == "e: full", raised)
        engine.access = .auto
        let auto = try say("f")
        check("Grok access · Auto is really on", auto == "f: auto", auto)
        engine.access = .acceptEdits
        let edits = try say("g")
        check("Grok access · Auto lowered to Accept edits asks", edits == "g: asks", edits)
        let loads = events().filter { $0 == "load" }.count
        engine.access = .plan
        let live = try say("h")
        engine.access = .ask
        let back = try say("i")
        check("Grok access · Ask and Plan switch without reopening", live == "h: asks plan" && back == "i: asks" && events().filter { $0 == "load" }.count == loads, "\(live), \(back)")

        engine.access = .full
        var n = done.count
        try engine.send("long")
        wait { events().last == "long: full" }
        engine.access = .ask
        wait { done.count > n }
        let after = try say("j")
        check("Grok access · lowering Full mid-reply stops it, says why, and asks next time",
              events().contains("cancelled") && done[n]?.contains("new access") == true && after == "j: asks", "\(events().suffix(4)), \(after)")

        let why = done[n] ?? ""
        check("Grok access · your own access change isn't a failure another model takes over", Trouble.of(why) == .access && !Trouble.of(why).coverable, why)

        engine.access = .full
        _ = try say("k")
        n = done.count
        try engine.send("long")
        wait { events().last == "long: full" }
        engine.access = .ask
        engine.access = .full         // back again before Grok has stopped
        wait { done.count > n }
        let flip = done[n]
        let whole = try say("l")
        check("Grok access · a reply cut short by changing your mind says so", flip?.contains("new access") == true && done.last == .some(nil) && whole == "l: full", "\(flip ?? "nil"), \(whole)")

        n = done.count
        try "".write(to: folder.appendingPathComponent("deaf"), atomically: true, encoding: .utf8)
        try engine.send("long")
        wait { events().last == "long: full" }
        engine.access = .ask
        wait { done.count > n }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("deaf"))
        let deaf = try say("m")
        check("Grok access · a Grok that ignores the stop is closed", done[n]?.contains("new access") == true && deaf == "m: asks", "\(deaf)")

        n = done.count
        engine.access = .full
        try engine.send("early")
        engine.access = .ask          // before the session has opened
        wait { done.count > n }
        let early = events().last { $0.hasPrefix("early:") } ?? "no reply"
        check("Grok access · lowering while it opens keeps the message and the lower access", early == "early: asks" && events().filter { $0.hasPrefix("early:") }.count == 1, early)
    } catch { check("Grok access · local fixture", false, error.localizedDescription) }
}
