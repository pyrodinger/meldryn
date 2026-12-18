import Foundation

/// Exercise the real ACP pipe with a local server. An automatic rejection must
/// never submit another prompt. A user's own correction must still reach Grok.
@MainActor func grokOverheadParity(_ work: URL) {
    let folder = work.appendingPathComponent("Grok ACP " + UUID().uuidString)
    let tool = folder.appendingPathComponent("grok")
    let server = #"""
#!/usr/bin/python3
import json, os, sys
def say(**msg):
    print(json.dumps(msg), flush=True)
def ask(key):
    say(id=key, method="_x.ai/exit_plan_mode", params={"planContent": "Plan"})
def record(value):
    with open("events", "a") as f: print(value, file=f)
for line in sys.stdin:
    req = json.loads(line)
    method = req.get("method")
    key = req.get("id")
    result = {}
    if method == "session/new":
        cwd = req["params"]["cwd"]
        if os.environ.get("PWD") == cwd and os.path.samefile(".", cwd): record("workspace")
        meta = req["params"]["_meta"]
        assert meta["modelId"] == "grok-4.7" and meta["reasoningEffort"] == "high"
        assert not meta["yoloMode"] and not meta["autoMode"]
        assert "read-only" in meta["rules"] and "Shared memory" in meta["rules"]
        result["configOptions"] = [{"id":"model","currentValue":"grok-4.7"},
                                   {"id":"reasoning_effort","currentValue":"high"}]
        result["sessionId"] = os.path.basename(os.getcwd())
    elif method == "session/load":
        meta = req["params"]["_meta"]
        assert not any(k in meta for k in ("rules", "modelId", "reasoningEffort"))
        record("resumed")
        result["models"] = {"currentModelId":"grok-other"}
        result["configOptions"] = [{"id":"reasoning_effort","currentValue":"high"}]
    elif method == "session/set_config_option":
        assert isinstance(req["params"]["value"], str)   # the real server refuses an object here
        record(req["params"]["configId"] + " " + req["params"]["value"])
    elif method == "session/set_mode":
        assert req["params"]["modeId"] in ("default", "plan")   # the only modes the real server takes live
        result = {}
    elif method == "session/prompt":
        assert len(req["params"]["prompt"]) == 1
        body = req["params"]["prompt"][0]["text"]
        record("prompt " + body)
        if body == "task":
            first = key
            ask("automatic")
            continue
        if body == "user correction":
            say(id=first, result={"stopReason": "end_turn"})
        result = {"stopReason": "end_turn"}
    elif method is None:
        record(key + " " + req["result"]["outcome"])
        if key == "automatic": ask("user")
        continue
    say(id=key, result=result)
"""#
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try server.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let original = GrokEngine.executable
        GrokEngine.executable = tool
        defer { GrokEngine.executable = original; Told.store(folder.lastPathComponent, nil) }
        let run = SideRun(step: UUID(), member: UUID(), model: "grok-4.7")
        let chat = Session(record: SessionRecord(id: UUID(), title: "Fixture", updated: Date(), messages: [],
                                                 model: run.model, effort: "high", folder: folder.path, unread: false))
        var finished = false
        let engine = GrokEngine(sessionId: nil, model: run.model, effort: chat.effort, folder: folder) { [weak run] events in
            guard let run else { return }
            for event in events {
                switch event {
                case let .plan(plan) where plan.id == "automatic":
                    AppModel.shared.sideEvents([event], run: run, in: chat)
                case let .plan(plan):
                    run.engine?.answer(plan, approve: false, then: nil, note: "user correction")
                case .turnDone: finished = true
                default: break
                }
            }
        }
        run.engine = engine
        defer { engine.shutdown() }
        try engine.send("task")
        let end = Date().addingTimeInterval(5)
        while !finished, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let events = try String(contentsOf: folder.appendingPathComponent("events"), encoding: .utf8).split(separator: "\n")
        check("Grok · ACP working directory matches PWD", events.first == "workspace", "")
        check("Grok · no extra prompt on automatic rejection, user guidance sent once",
              finished && events.filter { $0 != "workspace" } ==
              ["prompt task", "automatic rejected", "user rejected", "prompt user correction"], String(describing: events))
        check("Grok · changed or uncertain startup options still require selection",
              !GrokEngine.confirmed("model", run.model, in: [:]) &&
              !GrokEngine.confirmed("model", run.model, in: ["models": ["currentModelId": run.model],
                   "configOptions": [["id": "model", "currentValue": "other"]]]) &&
              !GrokEngine.confirmed("reasoning_effort", "xhigh", in: ["configOptions": [["id": "reasoning_effort", "currentValue": "high"]]]), "")
        engine.shutdown()
        finished = false
        try engine.send("continue")
        let resumedEnd = Date().addingTimeInterval(5)
        while !finished, Date() < resumedEnd { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let resumed = try String(contentsOf: folder.appendingPathComponent("events"), encoding: .utf8).split(separator: "\n")
        check("Grok · resume retains instructions and restores model then effort before prompting",
              finished && Array(resumed.dropFirst(events.count)) ==
              ["resumed", "model grok-4.7", "reasoning_effort high", "prompt continue"], String(describing: resumed))
    } catch { check("Grok · local dispatch fixture", false, error.localizedDescription) }
}
