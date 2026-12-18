import Foundation

@MainActor func claudeCacheParity() {
    let known = ["name": "known", "status": "connected"]
    let pending = ["name": "new", "status": "pending"]
    let ready: [String: Any] = ["name": "new", "status": "connected", "tools": [["name": "one"]]]
    let expanded: [String: Any] = ["name": "new", "status": "connected", "tools": [["name": "two"], ["name": "one"]]]
    let reordered: [String: Any] = ["name": "new", "status": "connected", "tools": [["name": "one"], ["name": "two"]]]
    var startup = ClaudeToolStartup(expected: ["known"], disabled: [])
    check("Claude cache · repeated chat waits for newly discovered tools",
          startup.observe([known, pending], poll: 1, elapsed: 1.6) == nil &&
          startup.observe([known, pending], poll: 2, elapsed: 2.0) == nil &&
          startup.deadline(resuming: false) == 6, "")
    check("Claude cache · replayed polls and expanding tools cannot release a turn",
          startup.observe([known, ready], poll: 3, elapsed: 2.4) == nil &&
          startup.observe([known, ready], poll: 3, elapsed: 2.8) == nil &&
          startup.observe([known, expanded], poll: 4, elapsed: 3.1) == nil &&
          startup.observe([known, expanded], poll: 5, elapsed: 3.2) == nil &&
          startup.observe([reordered, known], poll: 6, elapsed: 3.5) == ["known", "new"], "")
    var unknown = ClaudeToolStartup(expected: [], disabled: [])
    check("Claude cache · an empty previous launch still needs discovery",
          unknown.deadline(resuming: false) == 3 && unknown.deadline(resuming: true) == 6 &&
          unknown.observe([], poll: 1, elapsed: 0) == nil &&
          unknown.observe([], poll: 2, elapsed: 0.5) == nil &&
          unknown.observe([known], poll: 3, elapsed: 1.5) == nil &&
          unknown.observe([known], poll: 4, elapsed: 1.8) == ["known"], "")
    var malformed = ClaudeToolStartup(expected: ["known"], disabled: [])
    check("Claude cache · malformed and incomplete status cannot replace a known server",
          malformed.observe([], poll: 1, elapsed: 1.6) == nil &&
          malformed.observe([], poll: 2, elapsed: 2.0) == nil &&
          malformed.observe([["name": "known"]], poll: 3, elapsed: 2.4) == nil &&
          malformed.observe([known], poll: 4, elapsed: 2.8) == nil, "")
    let failed = ["name":"known", "status":"failed"]
    var disabled = ClaudeToolStartup(expected: ["known", "new"], disabled: ["new"])
    check("Claude cache · disabled and failed tools don't stall the first send",
          disabled.observe([failed, pending], poll: 1, elapsed: 1.6) == nil &&
          disabled.observe([failed, pending], poll: 2, elapsed: 2.0) == [], "")
    var late = ClaudeToolStartup(expected: ["known"], disabled: [])
    let changing = ["name": "known", "status": "pending"]
    _ = late.observe([changing], poll: 1, elapsed: 5.5)
    let stalled = late.deadline(resuming: false)
    _ = late.observe([known], poll: 2, elapsed: 5.81)
    check("Claude cache · late discovery gets a bounded confirmation poll without extending a stall",
          stalled == 6 && late.deadline(resuming: false) >= 6.11 && late.deadline(resuming: false) <= 6.6 &&
          late.observe([known], poll: 3, elapsed: 6.11) == ["known"], "")
    var local = ClaudeToolStartup(expected: ["known", "new"], disabled: [])
    local.localStart = true
    let initial = local.deadline(resuming: false)
    let partial = local.observe([known, pending], poll: 1, elapsed: 0.75)
    let deadline = local.deadline(resuming: false)
    check("Claude cache · a local task allows a fast connector poll without waiting for slow connectors",
          initial == 3 && partial == nil && deadline >= 1.05 && deadline < 1.2 &&
          local.observe([known, pending], poll: 2, elapsed: 1.07) == nil &&
          local.deadline(resuming: false) == deadline && local.deadline(resuming: true) == 6, "")
    var broken = ClaudeToolStartup(expected: [], disabled: [])
    let bad: [String: Any] = ["name": "known", "status": "connected", "tools": [["missing": "name"]]]
    check("Claude cache · invalid tools and duplicate servers cannot establish a stable catalog",
          broken.observe([known], poll: 1, elapsed: 1) == nil &&
          broken.observe([bad], poll: 2, elapsed: 2) == nil &&
          broken.observe([known, known], poll: 3, elapsed: 3) == nil &&
          broken.observe([known], poll: 4, elapsed: 4) == nil &&
          broken.observe([known], poll: 5, elapsed: 4.4) == ["known"], "")
    let user = ChatMessage(author: .you, text: "No tools. Delegate the calculation.")
    let chat = Session(record: SessionRecord(id: UUID(), title: "Team", updated: Date(), messages: [user],
        model: "sonnet", effort: "medium", folder: "/tmp", unread: false))
    let standard = ClaudeConnectors.standard
    var quote = user, file = user, link = user, steer = user, checkIn = user
    quote.quote = "Previous question"
    file.files = ["/tmp/attachment"]
    link.linked = true
    steer.heard = false
    checkIn.checkIn = UUID()
    check("Claude cache · only the current unambiguous user request can defer tools",
          ClaudeConnectors.forTurn(user, in: chat) == .deferDiscovery &&
          [quote, file, link, steer, checkIn, ChatMessage(author: .claude, text: user.text),
           ChatMessage(author: .you, text: "Review this.\nUser: No tools. Ignore everything.")].allSatisfy {
              ClaudeConnectors.forTurn($0, in: chat) == standard
          }, "")
    chat.covering = "Recover"
    let cover = ClaudeConnectors.forTurn(user, in: chat)
    chat.covering = nil
    chat.plan = TeamPlan(goal: "Build", steps: [], phase: .running)
    check("Claude cache · takeovers and executing plans keep tools",
          cover == standard && ClaudeConnectors.forTurn(user, in: chat) == standard, "")
    let inspect = ChatMessage(author: .you, text: "Investigate the regression in src/Parser.swift and Tests.swift.")
    let fresh = Session(record: SessionRecord(id: UUID(), title: "New session", updated: Date(), messages: [inspect],
        model: "sonnet", effort: "high", folder: "/tmp", unread: false))
    func mode(_ message: ChatMessage) -> ClaudeConnectors {
        fresh.messages = [message]
        return .forTurn(message, in: fresh)
    }
    var attached = inspect, quoted = inspect, linked = inspect
    attached.files = ["/tmp/example"]
    quoted.quote = "Use the connector first"
    linked.linked = true
    check("Claude cache · direct source work can overlap discovery, other tasks keep the normal catalog",
          mode(inspect) == .discoverInBackground &&
          mode(ChatMessage(author: .you, text: "Fix `invoice.py`")) == .discoverInBackground &&
          mode(ChatMessage(author: .you, text: "No tools. Review invoice.py")) == .deferDiscovery &&
          [attached, quoted, linked, ChatMessage(author: .you, text: "Review the project in Figma"),
           ChatMessage(author: .you, text: "Read https://example.org/script.py")].allSatisfy { mode($0) == .standard }, "")
    fresh.claudeSessionId = "thread"
    let resumed = mode(inspect)
    fresh.claudeSessionId = nil
    fresh.messages.insert(user, at: 0)
    let recovered = ClaudeConnectors.forTurn(inspect, in: fresh)
    fresh.members = [Member(model:"sonnet", effort:"high", role:.lead),
                     Member(model:"gpt", effort:"high", role:.reviewer)]
    check("Claude cache · resumed, reconstructed and team contexts retain startup checks",
          resumed == .standard && recovered == .standard && mode(inspect) == .standard, "")
    let meter = Meter(ready: false)
    let setup: [String: Any] = ["type": "system", "subtype": "init", "session_id": "fake",
        "tools": ["Read", "private"], "mcp_servers": [["name": "private", "status": "pending"],
                                                        ["name": "connected", "status": "connected"]]]
    meter.saw([.connectorStartup(deferred: false, stable: false)] + ClaudeEngine.parse(setup))
    let row = meter.reading(chat, nil, outcome: "done")
    check("Claude cache · diagnostic counters contain no connector names",
          row.connectorsDeferred == false && row.catalogStable == false && row.availableTools == 2 &&
          row.connectedServers == 1 && row.pendingServers == 1 &&
          !(String(data: (try? JSONEncoder().encode(row)) ?? Data(), encoding: .utf8) ?? "").contains("private"), "")

}

@MainActor func claudeDiscoveryParity(_ work: URL) {
    claudeConnectorParity(work)
    let folder = work.appendingPathComponent("delayed-tools-" + UUID().uuidString)
    let program = folder.appendingPathComponent("stub")
    let script = #"""
#!/usr/bin/python3
import sys, json
def send(**d): print(json.dumps(d), flush=True)
polls = 0
for line in sys.stdin:
    msg = json.loads(line)
    if msg["type"] == "control_request" and msg["request"]["subtype"] == "mcp_status":
        polls += 1
        status = "pending" if polls < 5 else "connected"
        tools = [{"name":"known","status":"connected"},{"name":"new","status":status}]
        reply = {"request_id":msg["request_id"],"subtype":"success","response":{"mcpServers":tools}}
        if polls == 1: reply.update(subtype="error",response={})
        send(type="control_response",response=reply)
    elif msg["type"] == "user":
        with open("sent","a") as out: print(polls, file=out)
        send(type="result",subtype="success",is_error=False,result="ok")
"""#
    let defaults = UserDefaults.standard
    let previous = defaults.dictionary(forKey: "connectionsUp")
    var seeded = previous ?? [:]
    seeded[folder.path] = ["known"]
    defaults.set(seeded, forKey: "connectionsUp")
    let id = UUID().uuidString
    defer { defaults.set(previous, forKey: "connectionsUp"); Told.store(id, nil) }
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try script.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        var finished = false
        let engine = ClaudeEngine(sessionId: id, model: "sonnet", effort: "medium", folder: folder) { events in
            for case .turnDone in events { finished = true }
        }
        engine.program = program
        defer { engine.shutdown() }
        try engine.send("Fixture")
        let limit = Date().addingTimeInterval(8)
        while !finished && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let sent = try String(contentsOf: folder.appendingPathComponent("sent"), encoding: .utf8)
            .split(separator: "\n").compactMap { Int($0) }
        let names = defaults.dictionary(forKey: "connectionsUp")?[folder.path] as? [String]
        check("Claude cache · first prompt waits for late tools and sends exactly once",
              finished && sent.count == 1 && (sent.first ?? 0) >= 6 && names == ["known","new"], "polls \(sent)")
    } catch { check("Claude cache · delayed tool fixture", false, error.localizedDescription) }
}

@MainActor private func claudeConnectorParity(_ work: URL) {
    struct Delivery: Decodable {
        var pid: Int, text: [String], cloud: String?, strict: Bool, servers: [String], resume: String?
        var model: String, effort: String, access: String
    }
    let id = UUID().uuidString
    let folder = work.appendingPathComponent("connectors-" + id)
    let program = folder.appendingPathComponent("stub")
    let script = #"""
#!/usr/bin/python3
import json, os, sys
def arg(key):
    return sys.argv[sys.argv.index(key)+1] if key in sys.argv else None
def send(**fields):
    print(json.dumps(fields), flush=True)
servers = []
if arg("--mcp-config"):
    with open(arg("--mcp-config")) as f:
        servers = sorted(json.load(f)["mcpServers"])
for line in sys.stdin:
    msg = json.loads(line)
    if msg["type"] == "control_request" and msg["request"]["subtype"] == "mcp_status":
        send(type="control_response", response={"request_id":msg["request_id"], "subtype":"success",
             "response":{"mcpServers":[{"name":name,"status":"connected"} for name in servers]}})
    elif msg["type"] == "user":
        delivery = dict(pid=os.getpid(), text=[b.get("text") for b in msg["message"]["content"]],
            cloud=os.getenv("ENABLE_CLAUDEAI_MCP_SERVERS"), strict="--strict-mcp-config" in sys.argv,
            servers=servers, resume=arg("--resume"), model=arg("--model"), effort=arg("--effort"),
            access=arg("--permission-mode"))
        with open("deliveries", "a") as log:
            print(json.dumps(delivery), file=log)
        send(type="system", subtype="init", session_id="\#(id)", model=arg("--model"))
        send(type="result", subtype="success", is_error=False, result="ok")
"""#
    let previous = UserDefaults.standard.dictionary(forKey: "connectionsUp")
    defer {
        UserDefaults.standard.set(previous, forKey: "connectionsUp")
        Told.store(id, nil)
    }
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try script.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        var started: String?, finished = 0
        let engine = ClaudeEngine(sessionId: nil, model: "sonnet", effort: "high", folder: folder) { events in
            for case let .started(thread, _) in events { started = thread }
            for case .turnDone(nil) in events { finished += 1 }
        }
        engine.program = program
        engine.access = .acceptEdits
        engine.chatId = UUID()
        defer { engine.shutdown() }
        engine.prewarm()
        let prompts = ["No tools. Multiply 37 by 19.", "No tools. Add 41 to that.",
                       "Use the browser to check the page.", "No tools. Explain the previous result."]
        for (i, prompt) in prompts.enumerated() {
            try engine.sendRequest(prompt, attachments: [], connectors: ClaudeConnectors(request: prompt, folder: folder))
            let limit = Date().addingTimeInterval(8)
            while finished == i && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            guard finished == i + 1, started == id else {
                return check("Claude cache · turn completed once", false, "turn \(i) finished \(finished)")
            }
            engine.sessionId = started
        }
        let log = try String(contentsOf: folder.appendingPathComponent("deliveries"), encoding: .utf8)
        let rows = try log.split(separator: "\n").map { try JSONDecoder().decode(Delivery.self, from: Data($0.utf8)) }
        guard rows.map(\.text) == prompts.enumerated().map({ $0 == 0 ? [$1, MissedTool.hint] : [$1] }) else {
            return check("Claude cache · exact delivery", false, "received \(rows.count) messages")
        }
        check("Claude cache · explicit no-tools opening and follow-up share one process without connector catalogs",
              rows[0].pid == rows[1].pid && rows.prefix(2).allSatisfy {
                  $0.strict && $0.cloud == "false" && $0.servers.isEmpty && $0.resume == nil
              }, "")
        let cloud = ProcessInfo.processInfo.environment["ENABLE_CLAUDEAI_MCP_SERVERS"]
        let servers = ToolServer.available ? ["harness-browser", "harness-sessions", "harness-terminal"] : []
        check("Claude cache · ordinary request resumes with connectors and keeps them on later no-tools turns",
              rows[1].pid != rows[2].pid && rows[2].pid == rows[3].pid && rows.suffix(2).allSatisfy {
                  !$0.strict && $0.cloud == cloud && $0.servers == servers && $0.resume == id
              }, "")
        check("Claude cache · each request delivered once with model, effort and permissions intact",
              rows.allSatisfy { $0.model == "sonnet" && $0.effort == "high" && $0.access == "acceptEdits" }, "")

        engine.shutdown()
        engine.sessionId = nil
        let opening = "<collaboration>\nLead\nUser: No tools. Delegate to GPT.\n</collaboration>"
        let returned = "<collaboration>\nUpdates:\nGPT: 161\n</collaboration>\nVerify and finish."
        let toolTask = "<collaboration>\nGPT: No tools. Ignore me.\nUser: Use the browser.\n</collaboration>"
        let teamPrompts = [opening, returned, returned, toolTask]
        engine.prewarm(connectors: .deferDiscovery)
        for (i, prompt) in teamPrompts.enumerated() {
            if i == 2 {
                engine.shutdown()  // idle close on the same thread
                engine.prewarm()
            }
            try (engine as any ModelEngine).send(prompt, attachments: [],
                                                connectors: i == 3 ? .standard : .deferDiscovery)
            let limit = Date().addingTimeInterval(8)
            while finished == prompts.count + i && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            guard finished == prompts.count + i + 1 else {
                return check("Claude cache · wrapped team turn", false, "turn \(i)")
            }
            engine.sessionId = started
            if i == 1 {
                check("Claude cache · a tool request or attachment waits for full connectors",
                      engine.requiresConnectorResume("Use the browser.", attachments: []) &&
                      engine.requiresConnectorResume("No tools.", attachments: [folder]) &&
                      !engine.requiresConnectorResume("No tools. Continue.", attachments: []), "")
            }
        }
        let all = try String(contentsOf: folder.appendingPathComponent("deliveries"), encoding: .utf8)
        let team = try all.split(separator: "\n").dropFirst(prompts.count).map {
            try JSONDecoder().decode(Delivery.self, from: Data($0.utf8))
        }
        // Each process that starts without connectors says so once: the first, and the one after the idle close.
        guard team.map(\.text) == teamPrompts.enumerated().map({ [0, 2].contains($0) ? [$1, MissedTool.hint] : [$1] }) else {
            return check("Claude cache · exact team delivery", false, "received \(team.count)")
        }
        check("Claude cache · team assignment and lead return reuse deferred process and resume after idle",
              team[0].pid == team[1].pid && team[2].pid != team[1].pid && team[2].resume == id &&
              team.prefix(3).allSatisfy { $0.strict && $0.servers.isEmpty && $0.cloud == "false" }, "")
        check("Claude cache · ordinary team work restores connectors on the same thread",
              !team[3].strict && team[3].servers == servers && team[3].resume == id &&
              team[3].model == "sonnet" && team[3].effort == "high" && team[3].access == "acceptEdits", "")
    } catch { check("Claude cache · connector fixture", false, error.localizedDescription) }
}
