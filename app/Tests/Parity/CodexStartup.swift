import Foundation

@MainActor func codexStartupParity(_ work: URL) {
    let folder = work.appendingPathComponent("Codex startup " + UUID().uuidString)
    let tool = folder.appendingPathComponent("codex")
    let home = folder.appendingPathComponent("fake codex home")
    let config = home.appendingPathComponent("config.toml")
    let server = #"""
#!/usr/bin/python3 -I
import json, os, sys
def say(**msg):
    print(json.dumps(msg), flush=True)
def skills(key, name):
    say(id=key, result={"data":[{"skills":[{"name": name, "enabled": True, "path": "/fixture/SKILL.md"}]}]})
def refresh():
    skills(lists[2], "current")
    skills(lists[0], "initial")

lists = []
opens = turns = 0
released = False
timeout = os.path.exists("timeout")
for line in sys.stdin:
    req = json.loads(line)
    key, method = req.get("id"), req.get("method")
    if key is None: continue
    if method == "skills/list":
        assert req["params"].get("forceReload", False) == bool(lists)
        lists.append(key)
        if len(lists) < 3:
            say(method="skills/changed", params={})
        elif len(lists) == 3:
            skills(lists[1], "superseded")
            # Responses to unknown methods give us ordered barriers without sleeps.
            say(id="before", method="fixture/barrier", params={})
    elif key == "before":
        released = True
        if not timeout: refresh()
    elif method == "thread/start":
        opens += 1
        if not released: sys.exit(1)
        say(id=key, result={"thread":{"id":os.path.basename(os.getcwd())}})
    elif method == "turn/start":
        turns += 1
        items = req["params"]["input"]
        if not timeout:
            assert items[0]["text"] == "fixture"
            assert items[1] == {"type":"skill","name":"current","path":"/fixture/SKILL.md"}
        else:
            assert items[0]["text"] == "/current fixture"
        say(id=key, result={"turn":{"id":"turn"}})
        if timeout: refresh()
        say(id="after", method="fixture/barrier", params={})
    elif key == "after":
        say(method="item/agentMessage/delta", params={"delta":f"{opens} {turns}"})
    else:
        say(id=key, result={})
"""#
    do {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        check("Codex · no plugins in an unconfigured home", CodexEngine.enabledPlugins(home: home) == 0, "")
        let first = "[plugins.\"first@local\"]\nenabled = true\n"
        try first.write(to: config, atomically: true, encoding: .utf8)
        check("Codex · detects a plugin on the first line", CodexEngine.enabledPlugins(home: home) == 1, "")
        try (first + """
        [plugins."off@local"]
        enabled\t=\tfalse
        [plugins."second@local"]
        enabled = true
        """).write(to: config, atomically: true, encoding: .utf8)
        let count = CodexEngine.enabledPlugins(home: home)
        check("Codex · counts only enabled plugins in the configured home", count == 2, "\(count)")
        try server.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let original = CodexEngine.executable
        CodexEngine.executable = tool
        defer { CodexEngine.executable = original }
        for timeout in [false, true] {
            if timeout { try Data().write(to: folder.appendingPathComponent("timeout")) }
            var menus = [[String]](), result = "", exited = false
            let engine = CodexEngine(sessionId: nil, model: "gpt-test", effort: "high", folder: folder) { events in
                for event in events {
                    switch event {
                    case .commands(let list): menus.append(list.map(\.name))
                    case .text(let text): result += text
                    case .exited: exited = true
                    default: break
                    }
                }
            }
            engine.pluginCount = { CodexEngine.enabledPlugins(home: home) }
            defer { engine.shutdown(); Told.store(folder.lastPathComponent, nil) }
            let start = Date()
            try engine.send("/current fixture")
            let limit = CodexEngine.pluginsAtMost
            while result.isEmpty && !exited && Date().timeIntervalSince(start) < limit + 3 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            let elapsed = Date().timeIntervalSince(start)
            let name = timeout ? "bounded wait and late skills" : "newest skills before thread startup"
            check("Codex · \(name), one thread and one turn",
                  menus == [["current"]] && result == "1 1" && (timeout ? elapsed >= limit : elapsed < limit),
                  "menus \(menus), starts \(result), elapsed \(elapsed)")
        }
    } catch { check("Codex · offline startup", false, error.localizedDescription) }
}
