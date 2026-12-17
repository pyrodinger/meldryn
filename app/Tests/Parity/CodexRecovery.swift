import Foundation

@MainActor func codexRecovery(_ work: URL) {
    let folder = work.appendingPathComponent(UUID().uuidString)
    let tool = folder.appendingPathComponent("codex")
    let server = #"""
#!/usr/bin/python3
import json, os, sys
os.chdir(os.path.dirname(os.path.abspath(__file__)))
def say(obj):
    print(json.dumps(obj), flush=True)
if 'exec' in sys.argv:
    locked = '--ignore-rules' in sys.argv and 'read-only' in sys.argv and 'approval_policy="never"' in sys.argv
    locked = locked and ('hooks' in sys.argv or 'features.hooks=false' in sys.argv)
    locked = locked and any('test' in arg and 'enabled=false' in arg for arg in sys.argv)
    prompt = sys.stdin.read()
    resume = 'resume' in sys.argv and '11111111-1111-1111-1111-111111111111' in sys.argv
    ok = locked and '--model' in sys.argv and prompt.endswith('followup' if resume else 'check')
    with open('read', 'a') as log: print('resume' if resume else 'new', file=log)
    with open(sys.argv[sys.argv.index('-o')+1], 'w') as out: print('safe' if ok else 'unsafe', file=out)
    say({'type':'thread.started', 'thread_id':'11111111-1111-1111-1111-111111111111'})
    sys.exit(0)
for line in sys.stdin:
    req = json.loads(line)
    if 'id' not in req: continue
    method = req['method']
    result = {}
    if method == 'configRequirements/read': result = {'requirements': None}
    if method == 'config/read': result = {'config':{'mcp_servers':{'test':{}}}}
    if method == 'thread/start':
        if not os.path.exists('opened'):
            open('opened', 'w').close()
            sys.exit(1)
        result = {'thread': {'id': 'new'}}
    if method == 'turn/start':
        prompt = req['params']['input'][0]['text']
        with open('sent', 'a') as out: print(prompt, file=out)
        say({'id': req['id'], 'error': {'message': 'Turn rejected'}})
        continue
    say({'id': req['id'], 'result': result})
"""#
    func wait(_ done: () -> Bool) {
        let end = Date().addingTimeInterval(6)
        while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try server.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let real = CodexEngine.executable
        CodexEngine.executable = tool
        defer { CodexEngine.executable = real }
        var exited = false, errors = [String]()
        let engine = CodexEngine(sessionId: nil, model: "gpt-test", effort: "low", folder: folder) { events in
            for event in events {
                if case .exited = event { exited = true }
                if case let .turnDone(error) = event, let error { errors.append(error) }
            }
        }
        defer { engine.shutdown() }
        try engine.send("already covered")
        wait { exited }
        try engine.send("new request")
        wait { !errors.isEmpty }
        let sent = try String(contentsOf: folder.appendingPathComponent("sent"), encoding: .utf8)
        check("turns: Codex drops the failed prompt after an exit during startup", exited && sent == "new request\n", sent)
        check("turns: a rejected Codex turn finishes once", errors == ["Turn rejected"], "\(errors)")
        var answer = "", finished = false, stops = 0
        let review = CodexEngine(sessionId: nil, model: "gpt-test", effort: "low", folder: folder) { events in
            for event in events {
                if case let .text(t) = event { answer += t }
                if case .turnDone = event { finished = true }
                if case .exited = event { stops += 1 }
            }
        }
        defer { review.shutdown() }
        review.access = .plan
        review.readOnly = true
        review.prewarm()
        try review.send("check")
        wait { finished }
        check("turns: a Codex review cannot use hooks, saved rules or connections", answer == "safe" && review.sessionId == "11111111-1111-1111-1111-111111111111", answer)
        try review.send("cancel during setup")
        review.stop()
        answer = ""
        finished = false
        try review.send("followup")
        wait { finished }
        let reads = try String(contentsOf: folder.appendingPathComponent("read"), encoding: .utf8)
        check("turns: stopping a Codex review during setup does not leak it to the next thread", stops == 1 && answer == "safe" && reads == "new\nresume\n", reads)
    } catch { check("turns: Codex recovery", false, error.localizedDescription) }
}
