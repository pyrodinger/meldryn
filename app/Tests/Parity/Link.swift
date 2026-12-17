import Foundation

// The sessions link, checked for free: made-up sessions in a throwaway folder, and stand-ins for claude, codex and
// grok that write down how they were called and never reach a model. Run with scripts/parity.sh link.

/// The stand-ins and the made-up sessions, in one folder.
private struct LinkStage {
    /// A folder every Mac has that isn't a temporary one, for sessions to have worked in. Nothing is written there.
    static let folder = "/Users/Shared"
    let root: URL
    var home: URL { root.appendingPathComponent("home") }
    var claude: URL { home.appendingPathComponent(".claude") }
    var grok: URL { home.appendingPathComponent(".grok/sessions") }
    var codex: URL { home.appendingPathComponent(".codex") }

    init(_ at: URL) throws {
        root = at
        try? FileManager.default.removeItem(at: at)
        for d in ["bin", "runs", "home"] { try FileManager.default.createDirectory(at: at.appendingPathComponent(d), withIntermediateDirectories: true) }
        for tool in ["claude", "codex", "grok"] {
            let f = at.appendingPathComponent("bin/" + tool)
            try standIn.write(to: f, atomically: true, encoding: .utf8)
            chmod(f.path, 0o755)
        }
    }
    func tool(_ name: String) -> URL { root.appendingPathComponent("bin/" + name) }
    /// How the stand-ins behave from now on: "mode" ok, fail, fail-stderr, slow, hang, or for Codex's app server broken, silent or noconfig; "answer"; "why"; "secs".
    func set(_ name: String, _ value: String?) {
        let f = root.appendingPathComponent(name)
        if let value { try? value.write(to: f, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: f) }
    }
    func calm() { for n in ["mode", "codex-mode", "claude-mode", "grok-mode", "answer", "why", "secs"] { set(n, nil) } }

    struct Run { var tool = "", args: [String] = [], text = "", cwd = "", pid: Int32 = 0 }
    /// Every time a stand-in was asked something, oldest first.
    var runs: [Run] {
        let dir = root.appendingPathComponent("runs")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted().compactMap { n in
            guard let d = (try? Data(contentsOf: dir.appendingPathComponent(n))).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] else { return nil }
            return Run(tool: d["tool"] as? String ?? "", args: d["args"] as? [String] ?? [], text: d["text"] as? String ?? "",
                       cwd: d["cwd"] as? String ?? "", pid: Int32(d["pid"] as? Int ?? 0))
        }
    }

    func put(_ path: String, _ text: String) {
        let f = home.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: f, atomically: true, encoding: .utf8)
    }
    func age(_ path: String, _ secs: Double) {
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-secs)], ofItemAtPath: home.appendingPathComponent(path).path)
    }
}

/// JSON with its type first, the way these tools write it.
private func row(_ type: String, _ rest: [String: Any]) -> String {
    let d = try! JSONSerialization.data(withJSONObject: rest, options: [.sortedKeys, .withoutEscapingSlashes])
    return "{\"type\":\"\(type)\"," + String(decoding: d, as: UTF8.self).dropFirst()
}
private func stamp(_ ago: Double) -> String {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Date().addingTimeInterval(-ago))
}
private func dashes(_ path: String) -> String { String(path.map { $0.isLetter || $0.isNumber ? $0 : "-" }) }

private extension LinkStage {
    /// One line of a Claude Code session.
    func said(_ who: String, _ content: Any, in cwd: String, ago: Double = 60, id: String = UUID().uuidString, _ more: [String: Any] = [:]) -> String {
        var d: [String: Any] = ["uuid": UUID().uuidString, "isSidechain": false, "cwd": cwd, "timestamp": stamp(ago), "userType": "external", "entrypoint": "cli",
                                "message": who == "user" ? ["role": who, "content": content] : ["role": who, "id": id, "model": "claude-test-1", "content": content]]
        d.merge(more) { $1 }
        return row(who, d)
    }
    func claudeSession(_ id: String, folder: String, _ lines: [String], ago: Double = 60) {
        let p = ".claude/projects/\(dashes(folder))/\(id).jsonl"
        put(p, lines.joined(separator: "\n") + "\n"); age(p, ago)
    }
    /// Claude Code's note that a session is open in a process.
    func claudeOpen(_ id: String, pid: Int32, status: String, folder: String = LinkStage.folder) {
        let d: [String: Any] = ["pid": Int(pid), "sessionId": id, "cwd": folder, "status": status, "kind": "interactive", "entrypoint": "cli", "version": "2.1.0"]
        put(".claude/sessions/\(pid).json", String(decoding: try! JSONSerialization.data(withJSONObject: d), as: UTF8.self))
    }
    func claudeShut() { try? FileManager.default.removeItem(at: claude.appendingPathComponent("sessions")) }

    func grokFolder(_ id: String, _ folder: String) -> String {
        ".grok/sessions/" + folder.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_.")))! + "/" + id
    }
    func grokSession(_ id: String, folder: String, title: String?, _ lines: [String], ago: Double = 60, more: [String: Any] = [:], events: [String]? = nil) {
        let at = grokFolder(id, folder)
        var d: [String: Any] = ["info": ["id": id, "cwd": folder], "session_summary": "", "created_at": stamp(ago + 60), "updated_at": stamp(ago),
                                "last_active_at": stamp(ago), "num_messages": lines.count, "num_chat_messages": lines.count, "current_model_id": "grok-test"]
        if let title { d["generated_title"] = title }
        d.merge(more) { $1 }
        put(at + "/summary.json", String(decoding: try! JSONSerialization.data(withJSONObject: d, options: .prettyPrinted), as: UTF8.self))
        put(at + "/chat_history.jsonl", lines.joined(separator: "\n") + "\n")
        put(at + "/events.jsonl", (events ?? [row("turn_started", ["ts": stamp(ago + 5), "turn_number": 0]), row("turn_ended", ["ts": stamp(ago), "outcome": "completed"])]).joined(separator: "\n") + "\n")
    }
    func grokUser(_ text: String, _ n: Int) -> String { row("user", ["content": [["type": "text", "text": "<user_query>\n\(text)\n</user_query>"]], "prompt_index": n]) }
    func grokSaid(_ text: String) -> String { row("assistant", ["content": text, "model_id": "grok-test"]) }
}

/// A file with a line far longer than memory should be spent on: tool output or a picture, with talk on both sides.
private func giant(_ f: URL, before: [String], open: String, close: String, megabytes: Int, after: [String]) {
    FileManager.default.createFile(atPath: f.path, contents: nil)
    guard let h = try? FileHandle(forWritingTo: f) else { return }
    defer { try? h.close() }
    try? h.write(contentsOf: Data((before.joined(separator: "\n") + "\n" + open).utf8))
    let mb = Data(repeating: 0x41, count: 1 << 20)
    for _ in 0..<megabytes { try? h.write(contentsOf: mb) }
    try? h.write(contentsOf: Data((close + "\n" + after.joined(separator: "\n") + "\n").utf8))
}

private func took(_ f: () throws -> Void) rethrows -> Double { let t = Date(); try f(); return Date().timeIntervalSince(t) }
private func spin(_ secs: Double, until done: () -> Bool = { false }) {
    let end = Date().addingTimeInterval(secs)
    while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
}
private func settled(_ a: LinkAsk, _ secs: Double = 20) -> Result<String, Error>? { spin(secs) { a.result != nil }; return a.result }
private func why(_ r: Result<String, Error>?) -> String {
    switch r { case .success(let s)?: "answered: " + s; case .failure(let e)?: e.localizedDescription; case nil: "no answer" }
}
private func problem(_ f: () throws -> Any?) -> String? { do { _ = try f(); return nil } catch { return error.localizedDescription } }

@MainActor func link(_ app: AppModel, work: URL, check: @escaping (String, Bool, String) -> Void, block: (String, String) -> Void) {
    guard let stage = try? LinkStage(work.appendingPathComponent("link")) else { return check("link: the test sessions are set up", false, "couldn't write them") }
    claudeLink(stage, check)
    grokLink(stage, check)
    codexLink(stage, check)
    askingLink(stage, check)
    connectedLink(stage, check)
    toolsLink(stage, app, check)
}

// MARK: Claude Code

private let claudeA = "aaaaaaaa-0000-4000-8000-000000000001", claudeB = "aaaaaaaa-0000-4000-8000-000000000002", claudeBig = "aaaaaaaa-0000-4000-8000-000000000003"

private func claudeLink(_ st: LinkStage, _ check: (String, Bool, String) -> Void) {
    let here = LinkStage.folder, src = ClaudeSessions(root: st.claude, executable: st.tool("claude"), managedRoot: nil)
    let tool: [String: Any] = ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "TOOL NOISE"]]
    st.claudeSession(claudeA, folder: here, [
        st.said("user", "Plan the garden", in: here, ago: 100),
        st.said("assistant", [["type": "thinking", "thinking": "PRIVATE THOUGHT", "signature": "x"]], in: here, ago: 95, id: "m1"),
        st.said("assistant", [["type": "text", "text": "Roses first."]], in: here, ago: 94, id: "m1"),
        st.said("assistant", [tool], in: here, ago: 93, id: "m1"),
        st.said("user", [["type": "tool_result", "tool_use_id": "t1", "content": "TOOL NOISE"]], in: here, ago: 92),
        st.said("user", "META NOTE", in: here, ago: 91, ["isMeta": true]),
        row("ai-title", ["aiTitle": "Garden plan", "sessionId": claudeA]),
        st.said("user", "And the shed?", in: here, ago: 90),
        st.said("assistant", [["type": "text", "text": "Paint it green."]], in: here, ago: 80, id: "m2")], ago: 80)
    st.claudeSession(claudeB, folder: "/usr/share", [
        st.said("user", "First words name it", in: "/usr/share", ago: 300), st.said("assistant", [["type": "text", "text": "Fine."]], in: "/usr/share", ago: 290)], ago: 290)
    // None of these are the user's own sessions.
    let words = { (t: String, f: String) in [st.said("user", t, in: f), st.said("assistant", [["type": "text", "text": "ok"]], in: f)] }
    st.claudeSession("bbbbbbbb-0000-4000-8000-000000000001", folder: "/private/tmp/try", words("HIDE tmp", "/private/tmp/try"), ago: 1)
    st.claudeSession("bbbbbbbb-0000-4000-8000-000000000002", folder: "/private/var/folders/ab/T/x", words("HIDE var", "/private/var/folders/ab/T/x"), ago: 1)
    st.claudeSession("bbbbbbbb-0000-4000-8000-000000000003", folder: here, [st.said("user", "HIDE helper", in: here, ["isSidechain": true, "agentId": "a1"])], ago: 1)
    st.claudeSession("bbbbbbbb-0000-4000-8000-000000000004", folder: here, words("Write a title of 2 to 5 words for this chat. HIDE", here), ago: 1)
    st.put(".claude/projects/\(dashes(here))/\(claudeA)/subagents/agent-a1.jsonl", st.said("user", "HIDE subagent", in: here, ["isSidechain": true]) + "\n")
    st.put(".claude/projects/\(dashes(here))/bbbbbbbb-0000-4000-8000-000000000005.jsonl", "{broken\n\n[]\n")

    let all = (try? src.list(search: nil, limit: 50)) ?? []
    check("link: Claude lists your sessions, newest first, and hides tests and helpers", all.map(\.id) == [claudeA, claudeB], "\(all.map(\.title))")
    check("link: Claude sessions have their titles", all.map(\.title) == ["Garden plan", "First words name it"] && all.first?.folder == here, "\(all.map { $0.title + " in " + $0.folder })")
    let found = (try? src.list(search: "GARDEN", limit: 50)) ?? []
    check("link: Claude sessions are found by a word", found.map(\.id) == [claudeA] && (try? src.list(search: nil, limit: 1))?.count == 1, "\(found.map(\.title))")
    let lines = (try? src.read(claudeA, limit: 50)) ?? []
    check("link: reading Claude gives only words, oldest first", lines.map(\.text) == ["Plan the garden", "Roses first.", "And the shed?", "Paint it green."] && lines.map(\.who) == [.user, .assistant, .user, .assistant],
          "\(lines.map(\.text))")
    check("link: reading Claude is capped at the last ones", (try? src.read(claudeA, limit: 2))?.map(\.text) == ["And the shed?", "Paint it green."], "\((try? src.read(claudeA, limit: 2))?.map(\.text) ?? [])")
    check("link: Claude ids can't be paths or options", problem { try src.find("../../x") } == nil && (try? src.find("../../x")) == nil && problem { try src.find("--help") } == nil && (try? src.find("--help")) == nil && problem { try src.read("nope", limit: 5) } != nil, problem { try src.read("nope", limit: 5) } ?? "read it")

    let f = st.claude.appendingPathComponent("projects/\(dashes(here))/\(claudeBig).jsonl")
    let wide = st.said("user", [["type": "tool_result", "tool_use_id": "t", "content": "@@"]], in: here).components(separatedBy: "@@")
    giant(f, before: [st.said("user", "Big one", in: here)], open: wide[0], close: wide[1], megabytes: 200, after: [st.said("assistant", [["type": "text", "text": "Still quick."]], in: here)])
    var big: [LinkedLine] = [], listed: [LinkedSession] = []
    let r = took { big = (try? src.read(claudeBig, limit: 1)) ?? [] }, r2 = took { _ = try? src.read(claudeBig, limit: 20) }, l = took { listed = (try? src.list(search: nil, limit: 50)) ?? [] }
    check("link: a 200 MB Claude session with one giant line stays quick", big.map(\.text) == ["Still quick."] && listed.contains { $0.id == claudeBig } && r < 3 && r2 < 3 && l < 2,
          String(format: "last line %.2fs, past the giant %.2fs, list %.2fs", r, r2, l))
    try? FileManager.default.removeItem(at: f)

    // Open in a window right now: the question goes to a copy, so the window's own session isn't written over.
    st.claudeOpen(claudeA, pid: getpid(), status: "idle")
    let open = try? src.find(claudeA)
    let copy = try? src.ask(open!, "Hello", files: [], reach: .read)
    let said = copy.flatMap { settled($0) }
    check("link: an open Claude session is asked through a copy", copy?.copied == true && st.runs.last?.args.contains("--fork-session") == true && open?.busy == false, why(said))
    let after = (try? src.list(search: nil, limit: 50))?.filter { $0.title == "Garden plan" } ?? []
    check("link: the copy that answered isn't listed as another of your Claude sessions", after.map(\.id) == [claudeA], "\(after.count) called Garden plan")
    if let d = try? FileManager.default.contentsOfDirectory(at: st.claude.appendingPathComponent("projects/\(dashes(here))"), includingPropertiesForKeys: nil) {
        d.filter { f in after.contains { $0.id != claudeA && f.lastPathComponent.hasPrefix($0.id) } }.forEach { try? FileManager.default.removeItem(at: $0) }
    }
    st.claudeOpen(claudeA, pid: getpid(), status: "busy")
    check("link: a working Claude session says it's busy", (try? src.find(claudeA))?.busy == true && (try? src.list(search: nil, limit: 9))?.first?.busy == true, "busy \((try? src.find(claudeA))?.busy as Any)")
    st.claudeShut(); st.claudeOpen(claudeA, pid: 99_999_999, status: "busy")
    check("link: a Claude window that crashed doesn't leave its session busy", (try? src.find(claudeA))?.busy == false, "")
    st.claudeShut()
}

// MARK: Grok Build

private let grokA = "cccccccc-0000-7000-8000-000000000001", grokB = "cccccccc-0000-7000-8000-000000000002", grokBig = "cccccccc-0000-7000-8000-000000000003"

private func grokLink(_ st: LinkStage, _ check: (String, Bool, String) -> Void) {
    let here = LinkStage.folder, src = GrokSessions(root: st.grok, executable: st.tool("grok"))
    st.grokSession(grokA, folder: here, title: "Boat repair", [
        row("system", ["content": "SYSTEM NOISE"]), row("user", ["content": [["type": "text", "text": "<user_info>MAC NOISE</user_info>"]]]),
        st.grokUser("Fix the hull", 0), row("reasoning", ["id": "r", "summary": [["type": "summary_text", "text": "PRIVATE THOUGHT"]], "encrypted_content": "x"]),
        st.grokSaid("Sand it."), row("tool_result", ["tool_call_id": "t", "content": "TOOL NOISE"]), st.grokUser("Then?", 1), st.grokSaid("Varnish.")], ago: 70)
    st.grokSession(grokB, folder: "/usr/share", title: nil, [st.grokUser("Name me by this", 0), st.grokSaid("Ok.")], ago: 700)
    st.grokSession("dddddddd-0000-7000-8000-000000000001", folder: "/private/tmp/try", title: "HIDE tmp", [st.grokUser("x", 0)], ago: 1)
    st.grokSession("dddddddd-0000-7000-8000-000000000002", folder: "/private/var/folders/ab/T", title: "HIDE var", [st.grokUser("x", 0)], ago: 1)
    st.grokSession("dddddddd-0000-7000-8000-000000000003", folder: here, title: "HIDE helper", [st.grokUser("x", 0)], ago: 1, more: ["session_kind": "subagent", "parent_session_id": grokA])
    st.put(st.grokFolder("dddddddd-0000-7000-8000-000000000004", here) + "/summary.json", "{broken")

    let all = (try? src.list(search: nil, limit: 50)) ?? []
    check("link: Grok lists your sessions, newest first, and hides tests and helpers", all.map(\.id) == [grokA, grokB], "\(all.map(\.title))")
    check("link: Grok sessions have their titles", all.map(\.title) == ["Boat repair", "Name me by this"] && (try? src.find(grokB))?.title != "", "\(all.map(\.title))")
    check("link: a Grok session has the same title wherever it's shown", (try? src.find(grokB))?.title == all.last?.title, "\((try? src.find(grokB))?.title ?? "-") / \(all.last?.title ?? "-")")
    check("link: Grok sessions are found by a word", (try? src.list(search: "varnish", limit: 5))?.map(\.id) == [grokA], "")
    let lines = (try? src.read(grokA, limit: 50)) ?? []
    check("link: reading Grok gives only words, oldest first", lines.map(\.text) == ["Fix the hull", "Sand it.", "Then?", "Varnish."], "\(lines.map(\.text))")
    check("link: reading Grok is capped at the last ones", (try? src.read(grokA, limit: 2))?.map(\.text) == ["Then?", "Varnish."], "")
    check("link: Grok ids can't be paths or options", problem { try src.find("../../x") } == nil && (try? src.find("../../x")) == nil && problem { try src.find("--help") } == nil && (try? src.find("--help")) == nil, "")

    st.grokSession(grokBig, folder: here, title: "Big", [], ago: 5, more: ["num_messages": 4])
    let f = st.home.appendingPathComponent(st.grokFolder(grokBig, here) + "/chat_history.jsonl")
    giant(f, before: [st.grokUser("Big one", 0)], open: "{\"type\":\"tool_result\",\"content\":\"", close: "\"}", megabytes: 200, after: [st.grokSaid("Still quick.")])
    var big: [LinkedLine] = []
    let r = took { big = (try? src.read(grokBig, limit: 20)) ?? [] }, l = took { _ = try? src.list(search: "nothing-has-this", limit: 50) }
    check("link: a 200 MB Grok session with one giant line stays quick", big.map(\.text) == ["Big one", "Still quick."] && r < 3 && l < 2, String(format: "read %.2fs, search %.2fs, %d lines", r, l, big.count))
    try? FileManager.default.removeItem(at: f.deletingLastPathComponent())

    // Grok holds a session's events file open for as long as the session is open. A process by its name holds it here.
    let events = st.home.appendingPathComponent(st.grokFolder(grokA, here) + "/events.jsonl"), window = st.root.appendingPathComponent("bin/grok-window")
    try? FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: window)
    // A copy of one of macOS's own programs only runs once it's signed again.
    let sign = Process(); sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign"); sign.arguments = ["-f", "-s", "-", window.path]
    sign.standardError = FileHandle.nullDevice; try? sign.run(); sign.waitUntilExit()
    let holder = Process()
    holder.executableURL = window; holder.arguments = ["120"]; holder.standardInput = try? FileHandle(forReadingFrom: events)
    do { try holder.run() } catch { return check("link: a Grok window can be stood in for", false, error.localizedDescription) }
    defer { holder.terminate() }
    spin(0.3)
    let copy = (try? src.find(grokA)).flatMap { try? src.ask($0, "Hello", files: [], reach: .read) }
    _ = copy.flatMap { settled($0) }
    check("link: an open Grok session is asked through a copy", holder.isRunning && copy?.copied == true && st.runs.last?.args.contains("--fork-session") == true, "window open: \(holder.isRunning)")
    if let h = try? FileHandle(forWritingTo: events) {
        _ = try? h.seekToEnd(); try? h.write(contentsOf: Data((row("turn_started", ["ts": stamp(1), "turn_number": 1]) + "\n").utf8)); try? h.close()
    }
    check("link: a working Grok session says it's busy", (try? src.find(grokA))?.busy == true, "")
    holder.terminate(); holder.waitUntilExit()
    check("link: a Grok window that crashed doesn't leave its session busy", (try? src.find(grokA))?.busy == false, "")
}

// MARK: Asking, the same for all three

private func sources(_ st: LinkStage) -> [(name: String, source: any SessionSource, id: String)] {
    [("Claude", ClaudeSessions(root: st.claude, executable: st.tool("claude"), managedRoot: nil), claudeA), ("Grok", GrokSessions(root: st.grok, executable: st.tool("grok")), grokA)] + codexSource(st)
}
private let bypasses = ["bypass", "dangerously", "yolo", "always-approve", "full-access", "full-auto", "approve-for-me"]

private func askingLink(_ st: LinkStage, _ check: (String, Bool, String) -> Void) {
    let file = st.root.appendingPathComponent("notes one.txt"); try? "x".write(to: file, atomically: true, encoding: .utf8)
    let line = "She said \"it's $HOME; `ls` \\n 100%\"\n\n\ttabs, élan 🌿👩🏽‍🚀\n--flag\n"
    let long = "START " + String(repeating: line, count: 102_400 / line.utf8.count + 1) + " END"
    for (name, src, id) in sources(st) {
        st.calm()
        guard let s = try? src.find(id) else { check("link: \(name) finds the session to ask", false, "not found"); continue }
        st.set("answer", "Reply with 🌿 and\ntwo lines.")
        let before = st.runs.count
        var a: LinkAsk?
        let back = took { a = try? src.ask(s, long, files: [file.path], reach: .read) }
        let r = a.flatMap { settled($0) }, run = st.runs.last
        check("link: \(name) is asked and the answer comes back whole", st.runs.count == before + 1 && why(r) == "answered: Reply with 🌿 and\ntwo lines.", why(r))
        check("link: 100 KB with quotes, lines and emoji reaches \(name) intact", run?.text.contains(long) == true, "\(run?.text.utf8.count ?? 0) of \(long.utf8.count) bytes arrived")
        check("link: file paths reach \(name)", run?.text.contains(file.path) == true || run?.args.contains(file.path) == true, "")
        if name == "Claude" {
            check("link: allowing an attachment keeps hooks off", noClaudeHooks(run?.args ?? [], file: file.path), "\(run?.args ?? [])")
        }
        check("link: \(name) is asked at once, in the session's folder", back < 1 && run?.cwd == LinkStage.folder && run?.args.contains(id) == true, String(format: "%.2fs, in %@", back, run?.cwd ?? "-"))
        check("link: a \(name) session asked to read can't edit", run.map { readsOnly($0) } == true, (run?.args ?? []).filter { $0.count < 200 }.joined(separator: " "))
        for text in ["--help me", "-"] {
            _ = (try? src.ask(s, text, files: [], reach: .edit)).flatMap { settled($0) }
            let got = st.runs.last
            check("link: “\(text)” reaches \(name) as words, not as an option", got?.text == text && !got!.args.dropLast().contains(text), got?.text ?? "nothing")
        }
        for mode in ["fail", "fail-stderr"] {
            st.set("mode", mode)
            let bad = (try? src.ask(s, "Hi", files: [], reach: .read)).flatMap { settled($0) }
            check("link: when \(name) fails (\(mode)) it gives its own reason", why(bad).contains("limit is reached. It resets at 4pm") && !why(bad).hasPrefix("answered"), why(bad))
        }
        st.set("mode", "hang")
        let stuck = try? src.ask(s, "Hi", files: [], reach: .read)
        let n = st.runs.count; spin(5) { st.runs.count > n }
        let pid = st.runs.last?.pid ?? 0
        stuck?.cancel?()
        let end = stuck.flatMap { settled($0, 8) }
        spin(8) { kill(pid, 0) != 0 }
        check("link: stopping a question to \(name) ends its process", end != nil && pid > 0 && kill(pid, 0) != 0, why(end))
        st.calm()
    }
    let bad = st.runs.filter { r in r.args.contains { a in bypasses.contains { a.lowercased().contains($0) } } }
    check("link: no question ever passes a bypass", bad.isEmpty && !st.runs.isEmpty, "\(st.runs.count) calls, \(bad.count) with one")
    for src in [ClaudeSessions(root: st.claude, executable: nil), GrokSessions(root: st.grok, executable: nil)] as [any SessionSource] {
        guard let s = (try? src.find(src.app == .claude ? claudeA : grokA)) else { continue }
        let p = problem { try src.ask(s, "Hi", files: [], reach: .read) }
        check("link: \(src.app.agent) not being installed is said plainly", p?.contains("installed") == true, p ?? "no reason")
    }
}

/// The sandbox and the edit rules don't hold connected tools (mail, calendars, browsers), and the user may have allowed
/// those for good. So a question that may only read has to turn them off itself.
private func connectedLink(_ st: LinkStage, _ check: (String, Bool, String) -> Void) {
    st.calm()
    func args(_ src: any SessionSource, _ id: String, _ reach: LinkReach) -> [String] {
        let n = st.runs.count
        guard let s = try? src.find(id), let a = try? src.ask(s, "Hi", files: [], reach: reach) else { return [] }
        _ = settled(a)
        return st.runs.count == n + 1 ? st.runs.last!.args : []
    }
    func after(_ a: [String], _ names: String...) -> [String] { a.indices.dropLast().filter { names.contains(a[$0]) }.map { a[$0 + 1] } }

    let codex = CodexSessions(executable: st.tool("codex"), home: st.codex)
    st.set("servers", #"{"mail": {"command": "x"}, "my notes": {"url": "http://localhost/x"}}"#)
    let query = args(codex, codexA, .read), read = after(query, "-c"), edit = args(codex, codexA, .edit)
    check("link: a Codex question ignores saved command permissions", query.contains("--ignore-rules") && read.contains("approval_policy=\"never\"") && !edit.contains("--ignore-rules"), "\(query)")
    check("link: a Codex question starts no hooks or notification commands", after(query, "--disable").contains("hooks") && read.contains("notify=[]") && !after(edit, "--disable").contains("hooks"), "\(query)")
    let off = { (c: [String]) in c.contains { $0.hasPrefix("mcp_servers=") && $0.contains("\"mail\"={enabled=false}") && $0.contains("\"my notes\"={enabled=false}") } }
    check("link: a Codex session asked to read has every connection, app and plugin off", off(read) && ["apps", "plugins"].allSatisfy { read.contains("features.\($0)=false") }, "\(read)")
    check("link: a Codex session that may edit keeps its connections", !edit.isEmpty && !after(edit, "-c").contains { $0.contains("enabled=false") || $0.hasPrefix("features.") }, "\(after(edit, "-c"))")
    st.set("codex-mode", "managed")
    let beforePolicy = st.runs.count
    let denied = args(codex, codexA, .read)
    check("link: a policy requiring hooks stops Codex before launch", denied.isEmpty && st.runs.count == beforePolicy, "\(denied)")
    st.set("codex-mode", "noconfig")
    let n = st.runs.count, s = try? codex.find(codexA)
    let no = s.flatMap { s in problem { try codex.ask(s, "Hi", files: [], reach: .read) } }
    check("link: Codex not saying what's connected stops a read-only question", no != nil && st.runs.count == n, no ?? "asked anyway")
    let next = s.flatMap { try? codex.ask($0, "Hi", files: [], reach: .edit) }.flatMap { settled($0) }
    check("link: and leaves the session free to be asked again", why(next).hasPrefix("answered"), why(next))
    st.set("servers", nil); st.calm()

    let grok = GrokSessions(root: st.grok, executable: st.tool("grok")), ways = ["use_tool", "CallMcpTool", "Execute"]
    let gr = args(grok, grokA, .read), ge = args(grok, grokA, .edit)
    check("link: a Grok question cannot spawn helpers or write memories", gr.contains("--no-memory") && gr.contains("--no-subagents") && !ge.contains("--no-memory"), "\(gr)")
    let gone = { (a: [String]) in Set(after(a, "--disallowed-tools").joined(separator: ",").components(separatedBy: ",")) }
    check("link: a Grok session asked to read has connected tools off", after(gr, "--deny").contains("MCPTool") && gone(gr).isSuperset(of: ways), "\(after(gr, "--deny"))")
    check("link: a Grok session that may edit keeps its connected tools", !ge.isEmpty && !after(ge, "--deny").contains("MCPTool") && gone(ge).isDisjoint(with: ways), "\(gone(ge))")

    let claude = ClaudeSessions(root: st.claude, executable: st.tool("claude"), managedRoot: nil)
    let policy = st.claude.appendingPathComponent("remote-settings.json")
    st.put(".claude/remote-settings.json", #"{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"true"}]}]}}"#)
    let before = st.runs.count
    let blocked = args(claude, claudeA, .read)
    check("link: a managed Claude hook stops a read-only question before launch", blocked.isEmpty && st.runs.count == before, "\(blocked)")
    try? FileManager.default.removeItem(at: policy)
    let cr = args(claude, claudeA, .read), cut = after(cr, "--disallowedTools").joined(separator: ",").components(separatedBy: ",")
    check("link: a Claude question disables custom hooks and commands", noClaudeHooks(cr) && !noClaudeHooks(args(claude, claudeA, .edit)), "\(cr)")
    check("link: a Claude session asked to read has connected tools off", cr.contains("--strict-mcp-config") || cut.contains { $0.hasPrefix("mcp__") }, cr.prefix(14).joined(separator: " "))
}

private func noClaudeHooks(_ args: [String], file: String? = nil) -> Bool {
    let flags = args.indices.dropLast().filter { args[$0] == "--settings" }
    guard args.contains("--safe-mode"), args.contains("--disable-slash-commands"), flags.count == 1,
          let settings = try? JSONSerialization.jsonObject(with: Data(args[flags[0] + 1].utf8)) as? [String: Any],
          settings["disableAllHooks"] as? Bool == true, settings["autoMemoryEnabled"] as? Bool == false else { return false }
    guard let file else { return true }
    let permissions = settings["permissions"] as? [String: [String]]
    return permissions?["allow"]?.contains("Read(/\(file))") == true
}

/// Whether a call leaves the session no way to change anything.
private func readsOnly(_ r: LinkStage.Run) -> Bool {
    func value(_ names: String...) -> String { r.args.indices.dropLast().first { names.contains(r.args[$0]) }.map { r.args[$0 + 1] } ?? "" }
    switch r.tool {
    case "claude":
        let off = Set(value("--disallowedTools", "--disallowed-tools").components(separatedBy: ","))
        // Either only looking tools are on, or every tool that changes something is off.
        let on = r.args.contains("--tools") ? Set(value("--tools").components(separatedBy: ",")) : nil
        return ["plan", "dontAsk"].contains(value("--permission-mode")) && !r.args.contains("--allowedTools")
            && (on?.isSubset(of: ["Read", "Grep", "Glob", "LS", "WebFetch", "WebSearch", "TodoWrite"]) ?? off.isSuperset(of: ["Edit", "Write", "NotebookEdit", "Bash"]))
    case "grok":
        let off = Set(value("--disallowed-tools").components(separatedBy: ","))
        return ["plan", "dontAsk"].contains(value("--permission-mode")) && off.isSuperset(of: ["write", "search_replace", "run_terminal_command"])
    default:
        let all = r.args.joined(separator: " ")
        return all.contains("read-only") && !all.contains("workspace-write")
    }
}

// MARK: Codex

private let codexA = "eeeeeeee-0000-7000-8000-000000000001", codexB = "eeeeeeee-0000-7000-8000-000000000002", codexBig = "eeeeeeee-0000-7000-8000-000000000003"
private func codexSource(_ st: LinkStage) -> [(name: String, source: any SessionSource, id: String)] {
    [("Codex", CodexSessions(executable: st.tool("codex"), home: st.codex), codexA)]
}

private func codexLink(_ st: LinkStage, _ check: (String, Bool, String) -> Void) {
    let here = LinkStage.folder, src = CodexSessions(executable: st.tool("codex"), home: st.codex, patience: 8)
    func thread(_ id: String, _ name: String?, _ preview: String, _ cwd: String, ago: Double, source: Any = "cli", turns: [[String: Any]] = [], _ more: [String: Any] = [:]) -> [String: Any] {
        let file = st.codex.appendingPathComponent("sessions/rollout-\(id).jsonl").path, at = Int(Date().timeIntervalSince1970 - ago)
        var d: [String: Any] = ["id": id, "sessionId": id, "name": name ?? NSNull(), "preview": preview, "cwd": cwd, "createdAt": at - 60, "updatedAt": at, "source": source, "path": file,
                                "cliVersion": "0", "ephemeral": false, "modelProvider": "openai", "projectId": NSNull(), "status": ["type": "notLoaded"], "turns": turns]
        d.merge(more) { $1 }
        return d
    }
    func turn(_ n: Int, _ ask: String, _ answer: String) -> [String: Any] {
        ["id": "t\(n)", "status": "completed", "startedAt": 1_700_000_000 + n * 100, "completedAt": 1_700_000_050 + n * 100, "items": [
            ["type": "userMessage", "id": "u\(n)", "content": [["type": "text", "text": ask, "text_elements": []]]],
            ["type": "reasoning", "id": "r\(n)", "summary": ["PRIVATE THOUGHT"], "content": []],
            ["type": "commandExecution", "id": "c\(n)", "command": "ls", "aggregatedOutput": "TOOL NOISE", "status": "completed"],
            ["type": "agentMessage", "id": "a\(n)", "text": answer, "phase": "final_answer"]]]
    }
    func threads(_ more: [[String: Any]] = []) {
        let sub: [String: Any] = ["subAgent": ["thread_spawn": ["parent_thread_id": codexA, "depth": 1]]]
        let all = [thread(codexB, nil, "First words name it", "/usr/share", ago: 900),
                   thread(codexA, "Kite design", "Draw a kite", here, ago: 75, turns: [turn(0, "Draw a kite", "Done."), turn(1, "Bigger?", "Twice the size.")]),
                   thread("ffffffff-0000-7000-8000-000000000001", "HIDE tmp", "x", "/private/tmp/try", ago: 1),
                   thread("ffffffff-0000-7000-8000-000000000002", "HIDE var", "x", "/private/var/folders/ab/T", ago: 1, source: "exec"),
                   thread("ffffffff-0000-7000-8000-000000000003", "HIDE helper", "x", here, ago: 1, source: sub),
                   thread("ffffffff-0000-7000-8000-000000000004", "HIDE archived", "x", here, ago: 1, ["archived": true])] + more
        st.set("threads", String(decoding: try! JSONSerialization.data(withJSONObject: all), as: UTF8.self))
    }
    threads()
    let all = (try? src.list(search: nil, limit: 50)) ?? []
    check("link: Codex lists your sessions, newest first, and hides tests and helpers", all.map(\.id) == [codexA, codexB], "\(all.map(\.title)) \(problem { try src.list(search: nil, limit: 50) } ?? "")")
    check("link: Codex sessions have their titles", all.map(\.title) == ["Kite design", "First words name it"], "\(all.map(\.title))")
    check("link: Codex sessions are found by a word", (try? src.list(search: "KITE", limit: 5))?.map(\.id) == [codexA], "")
    let lines = (try? src.read(codexA, limit: 50)) ?? []
    check("link: reading Codex gives only words, oldest first", lines.map(\.text) == ["Draw a kite", "Done.", "Bigger?", "Twice the size."] && lines.map(\.who) == [.user, .assistant, .user, .assistant], "\(lines.map(\.text))")
    check("link: reading Codex is capped at the last ones", (try? src.read(codexA, limit: 2))?.map(\.text) == ["Bigger?", "Twice the size."], "")
    check("link: Codex ids can't be paths or options", problem { try src.find("../../x") } == nil && (try? src.find("../../x")) == nil && problem { try src.find("--last") } == nil && (try? src.find("--last")) == nil && problem { try src.read("--last", limit: 5) } != nil, "")

    // A turn with a tool result of 40 MB on one line.
    var huge = turn(0, "Big one", "Still quick.")
    var items = huge["items"] as! [[String: Any]]
    items[2]["aggregatedOutput"] = String(repeating: "A", count: 40 << 20); huge["items"] = items
    threads([thread(codexBig, "Big", "Big one", here, ago: 5, turns: [huge])])
    var big: [LinkedLine] = []
    let r = took { big = (try? src.read(codexBig, limit: 20)) ?? [] }
    check("link: a Codex answer of 40 MB on one line stays quick", big.map(\.text) == ["Big one", "Still quick."] && r < 5, String(format: "%.2fs", r))
    threads()

    // A window has the session open: it holds Codex's own lock on it. The lock is taken by another process, as it is for real.
    let lock = st.codex.appendingPathComponent("thread-writer-locks/\(codexA).lock"), file = ".codex/sessions/rollout-\(codexA).jsonl"
    st.put(".codex/thread-writer-locks/\(codexA).lock", "")
    let event = { (t: String) in "{\"timestamp\":\"\(stamp(1))\",\"type\":\"event_msg\",\"payload\":{\"type\":\"\(t)\"}}" }
    st.put(file, [event("task_started"), event("task_complete")].joined(separator: "\n") + "\n")
    let holder = Process(), out = Pipe()
    holder.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    holder.arguments = ["-I", "-c", "import fcntl,sys,time\nf=open(sys.argv[1],'r+'); fcntl.lockf(f,fcntl.LOCK_EX); print('held',flush=True); time.sleep(120)", lock.path]
    holder.standardOutput = out
    do { try holder.run() } catch { return check("link: Codex's lock can be held", false, error.localizedDescription) }
    defer { holder.terminate() }
    _ = out.fileHandleForReading.availableData
    let open = (try? src.find(codexA))
    let copy = open.flatMap { try? src.ask($0, "Hello", files: [], reach: .read) }
    let said = copy.flatMap { settled($0) }
    check("link: an open Codex session is asked through a copy", open?.busy == false && copy?.copied == true && st.runs.last?.args.contains("fork") == true, why(said))
    st.put(file, [event("task_started"), event("task_complete"), event("task_started")].joined(separator: "\n") + "\n")
    let n = st.runs.count
    let refused = open.flatMap { s in problem { try src.ask(s, "Hello", files: [], reach: .read) } }
    check("link: a working Codex session says it's busy and isn't asked", (try? src.find(codexA))?.busy == true && refused != nil && st.runs.count == n, refused ?? "asked anyway")
    holder.terminate(); holder.waitUntilExit()
    check("link: a Codex window that crashed doesn't leave its session busy", (try? src.find(codexA))?.busy == false, "")
    st.put(file, "")

    st.set("codex-mode", "broken")
    check("link: Codex closing without an answer is an error, not an empty list", problem { try src.list(search: nil, limit: 5) } != nil, problem { try src.list(search: nil, limit: 5) } ?? "empty list")
    st.set("codex-mode", "silent")
    let slow = CodexSessions(executable: st.tool("codex"), home: st.codex, patience: 1)
    var said2: String?
    let w = took { said2 = problem { try slow.list(search: nil, limit: 5) } }
    check("link: Codex not answering is given up on", said2 != nil && w < 4, String(format: "%.1fs: ", w) + (said2 ?? "no error"))
    st.calm()
}

// MARK: The tools a model gets

/// A source that never works, or never answers.
private struct Broken: SessionSource {
    var app: Provider, slow = 0.0
    func list(search: String?, limit: Int) throws -> [LinkedSession] { if slow > 0 { Thread.sleep(forTimeInterval: slow); return [] }; throw LinkProblem("the list is damaged") }
    func find(_ id: String) throws -> LinkedSession? { throw LinkProblem("the list is damaged") }
    func read(_ id: String, limit: Int) throws -> [LinkedLine] { throw LinkProblem("the list is damaged") }
    func ask(_ s: LinkedSession, _ text: String, files: [String], reach: LinkReach) throws -> LinkAsk { throw LinkProblem("the list is damaged") }
}

/// A model in a Meldryn chat that answers when told to.
private final class Parrot: ModelEngine {
    var sessionId: String?, model = "", effort = "", access = Access.plan, folder = URL(fileURLWithPath: "/tmp"), recap: (() -> String)?, chatId: UUID?
    var got: [String] = [], with: [Access] = []
    var heard: (() -> Void)?
    func send(_ text: String, attachments: [URL]) throws { got.append(text + attachments.map { "\n" + $0.path }.joined()); with.append(access); if let heard { DispatchQueue.main.async(execute: heard) } }
    func stop() {}
    func shutdown() {}
    func answer(_ a: Approval, allow: Bool, note: String?) {}
    func answer(_ q: Question, answers: [String: String]) {}
    func answer(_ plan: PlanRequest, approve: Bool, then mode: Access?, note: String?) {}
    func prewarm() {}
    func rewind(to mark: String?) {}
}

@MainActor private func toolsLink(_ st: LinkStage, _ app: AppModel, _ check: @escaping (String, Bool, String) -> Void) {
    let was = (SessionTools.sources, SessionTools.patience, SessionTools.listPatience)
    defer { (SessionTools.sources, SessionTools.patience, SessionTools.listPatience) = was; st.calm() }
    st.calm(); st.claudeShut()
    let real = sources(st).map(\.source)
    SessionTools.sources = real

    var made: [Session] = []
    defer { made.forEach { app.delete($0) } }
    func chat(_ title: String, _ model: String, _ access: Access) -> (Session, Parrot) {
        let s = app.newSession(), e = Parrot()
        s.model = model; s.title = title; s.folder = URL(fileURLWithPath: LinkStage.folder); s.engine = e; e.chatId = s.id
        s.messages = [ChatMessage(author: .you, text: "Hello from \(title)"), ChatMessage(author: .claude, text: "Hi there.", modelName: "Opus 5.5")]
        app.setAccess(s, access); made.append(s)
        return (s, e)
    }
    /// A call the way the bridge makes it.
    func rpc(_ method: String, _ params: [String: Any], _ s: Session?, _ secs: Double = 20) -> [String: Any] {
        let lock = NSLock(); var got: [String: Any]?
        ToolServer.handle(["jsonrpc": "2.0", "id": 1, "method": method, "params": params], session: s?.id, kind: "sessions") { r in lock.lock(); got = r; lock.unlock() }
        spin(secs) { lock.lock(); defer { lock.unlock() }; return got != nil }
        return got?["result"] as? [String: Any] ?? [:]
    }
    func use(_ name: String, _ input: [String: Any], _ s: Session, _ secs: Double = 20) -> (text: String, failed: Bool) {
        let r = rpc("tools/call", ["name": name, "arguments": input], s, secs)
        return (((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "no answer", r["isError"] as? Bool ?? true)
    }

    let (me, _) = chat("Asker", "sonnet", .ask), (other, bird) = chat("Listener", "sonnet", .full)

    // Every engine is told about the tools.
    let want = ["list_sessions", "read_session", "ask_session", "check_reply"]
    let names = ((rpc("tools/list", [:], me)["tools"]) as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    check("link: the four tools are offered, with how to use them", names == want && (rpc("initialize", [:], me)["instructions"] as? String)?.contains("list_sessions") == true, "\(names)")
    let args = ToolServer.claudeArgs(for: me.id)
    let claude = args.last.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
    check("link: Claude, GPT and Grok all get them", claude.contains("\"harness-sessions\"") && ToolServer.codexArgs(for: me.id).contains { $0.hasPrefix("mcp_servers.harness-sessions.args=") && $0.contains("\"sessions\"") }
          && ToolServer.grokServers(for: me.id).contains { $0["name"] as? String == "harness-sessions" && ($0["args"] as? [String])?.last == "sessions" }, "claude \(args.count) gpt \(ToolServer.codexArgs(for: me.id).count) grok \(ToolServer.grokServers(for: me.id).count)")
    let engine = ClaudeEngine(sessionId: nil, model: "sonnet", effort: "low", folder: URL(fileURLWithPath: LinkStage.folder)) { _ in }
    engine.chatId = me.id; engine.program = st.tool("claude")
    st.set("claude-mode", "tools")
    try? engine.send("hi", attachments: [])
    let file = st.root.appendingPathComponent("answer")
    spin(15) { (try? String(contentsOf: file, encoding: .utf8))?.isEmpty == false }
    let heard = (try? String(contentsOf: file, encoding: .utf8)) ?? "nothing"
    check("link: Claude Code asking over its own pipe reaches the sessions tools", heard == want.joined(separator: " "), heard)
    engine.shutdown(); st.calm()

    // Listing and reading.
    let list = use("list_sessions", ["limit": 1e30], me)
    check("link: the list has all three tools' sessions and Meldryn's own", [claudeA, codexA, grokA, other.id.uuidString].allSatisfy(list.text.contains) && !list.failed && !list.text.contains("HIDE") && !list.text.contains(me.id.uuidString), list.text)
    check("link: the list can be one tool's, and short", use("list_sessions", ["app": "codex", "limit": 1], me).text.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.count == 1, use("list_sessions", ["app": "codex", "limit": 1], me).text)
    for (i, name) in ["Claude Code", "Codex", "Grok Build"].enumerated() {
        var some = real; some[i == 0 ? 0 : i == 1 ? 2 : 1] = Broken(app: [Provider.claude, .openai, .grok][i]); SessionTools.sources = some
        let r = use("list_sessions", [:], me), rest = [claudeA, codexA, grokA].enumerated().filter { $0.offset != i }.map(\.element)
        check("link: \(name) being broken doesn't hide the others, and is said", rest.allSatisfy(r.text.contains) && !r.failed && r.text.contains("the list is damaged") && r.text.contains(name), r.text.components(separatedBy: "\n").last ?? "")
    }
    SessionTools.sources = [real[0], real[1], Broken(app: .openai, slow: 6)]; SessionTools.listPatience = 2
    var slow = (text: "", failed: true)
    let w = took { slow = use("list_sessions", [:], me) }
    check("link: one slow tool doesn't hold up the list", slow.text.contains(claudeA) && slow.text.contains("Codex took too long") && w < 5, String(format: "%.1fs", w))
    SessionTools.sources = real; SessionTools.listPatience = was.2
    let read = use("read_session", ["app": "claude", "id": claudeA], me)
    let spots = ["Plan the garden", "Roses first.", "And the shed?", "Paint it green."].map { read.text.range(of: $0)?.lowerBound }
    check("link: a read shows the words in order", !read.failed && !spots.contains(nil) && spots.compactMap { $0 } == spots.compactMap { $0 }.sorted() && !read.text.contains("NOISE") && !read.text.contains("PRIVATE"), read.text)
    st.claudeSession(claudeBig, folder: LinkStage.folder, [st.said("user", "Long one", in: LinkStage.folder)] + (0..<30).map { st.said("assistant", [["type": "text", "text": "LINE \($0) " + String(repeating: "long words ", count: 2000)]], in: LinkStage.folder, id: "b\($0)") })
    let long = use("read_session", ["app": "claude", "id": claudeBig, "messages": 200], me).text
    check("link: a read is capped, keeps the newest and says what's left out", long.count <= 12_500 && long.contains("LINE 29") && long.contains("Left out"), "\(long.count) characters")
    check("link: an id that isn't there is said plainly", ["claude", "codex", "grok", "meldryn"].allSatisfy { let r = use("read_session", ["app": $0, "id": UUID().uuidString], me); return r.failed && r.text.contains("no ") }, use("read_session", ["app": "codex", "id": UUID().uuidString], me).text)

    // Asking another tool's session: what the model asking may do is the most the session may do.
    let targets = [("claude", claudeA), ("codex", codexA), ("grok", grokA)]
    for (tool, id) in targets {
        for (access, edits) in [(Access.plan, false), (.ask, false), (.acceptEdits, true), (.full, true)] {
            app.setAccess(me, access)
            let r = use("ask_session", ["app": tool, "id": id, "message": "/clear the table"], me), run = st.runs.last
            let fine = !r.failed && r.text.contains("session says hello") && run.map { readsOnly($0) != edits } == true
            if !fine || access == .ask || access == .full { check("link: a chat on “\(access.name)” has \(tool) \(edits ? "edit at most" : "only read")", fine, r.text) }
            if access == .plan { check("link: \(tool) gets a message with a slash as words, and who it's from", run?.text.first != "/" && run?.text.contains("/clear the table") == true && run?.text.contains("Asker") == true, run?.text ?? "") }
        }
    }
    app.setAccess(me, .ask)
    let paths = st.root.appendingPathComponent("notes one.txt").path, n = st.runs.count
    _ = use("ask_session", ["app": "codex", "id": codexA, "message": "See this", "files": [paths]], me)
    let gone = use("ask_session", ["app": "codex", "id": codexA, "message": "See this", "files": ["/nowhere/x.txt"]], me)
    check("link: files go along by path, and one that isn't there stops the question", st.runs.last?.text.contains(paths) == true && gone.failed && st.runs.count == n + 1, gone.text)
    st.set("mode", "fail")
    for (tool, id) in targets { let r = use("ask_session", ["app": tool, "id": id, "message": "Hi"], me); check("link: \(tool) failing tells the model why", r.failed && r.text.contains("It resets at 4pm"), r.text) }
    st.calm()

    // A working session: nothing may be written into it. Refused, or asked through a copy.
    st.claudeOpen(claudeA, pid: getpid(), status: "busy")
    let before = st.runs.count, busy = use("ask_session", ["app": "claude", "id": claudeA, "message": "Hi"], me)
    check("link: a busy Claude session is refused, or a copy is asked and that's said", busy.failed && st.runs.count == before || st.runs.last?.args.contains("--fork-session") == true && busy.text.contains("a copy of it answered"), busy.text)
    st.claudeShut()

    // Two questions to one session at once: the second never writes into the same file as the first.
    st.set("mode", "slow"); st.set("secs", "3")
    for (src, id) in zip(real, [claudeA, grokA, codexA]) {
        guard let s = try? src.find(id), let a = try? src.ask(s, "One", files: [], reach: .read) else { check("link: two at once to \(src.app.tool)", false, "not asked"); continue }
        let b = Result { try src.ask(s, "Two", files: [], reach: .read) }
        let apart: Bool = { if case let .success(x) = b { return x.copied }; return true }()
        check("link: a second question to \(src.app.tool) at once is refused or goes to a copy", apart && !a.copied, apart ? "kept apart" : "both in one session")
        _ = settled(a); if case let .success(x) = b { _ = settled(x) }
    }

    // Longer than a model waits.
    st.set("mode", "slow"); st.set("secs", "4"); SessionTools.patience = 1
    for (tool, id) in targets {
        let first = use("ask_session", ["app": tool, "id": id, "message": "Take your time"], me)
        let ask = first.text.range(of: #"ask-\d+"#, options: .regularExpression).map { String(first.text[$0]) } ?? "none"
        SessionTools.patience = 15
        let stranger = use("check_reply", ["ask_id": ask], other), later = use("check_reply", ["ask_id": ask], me), again = use("check_reply", ["ask_id": ask], me)
        check("link: a slow \(tool) answer gives an ask id, and check_reply gets it", !first.failed && ask != "none" && !later.failed && later.text.contains("session says hello") && again.text == later.text, first.text + " → " + later.text)
        check("link: another chat can't pick up that answer (\(tool))", stranger.failed && !stranger.text.contains("says hello"), stranger.text)
        SessionTools.patience = 1
    }
    st.calm(); SessionTools.patience = 10
    check("link: an ask id that never was is said plainly", use("check_reply", ["ask_id": "ask-999"], me).failed, "")

    // Meldryn's own chats are asked through the chat itself, and never in circles.
    let mine = use("ask_session", ["app": "meldryn", "id": me.id.uuidString, "message": "Hi"], me)
    me.claudeSessionId = claudeB
    let thread = use("ask_session", ["app": "claude", "id": claudeB, "message": "Hi"], me), runs = st.runs.count
    check("link: a chat can't ask itself, by its own id or its thread's", mine.failed && thread.failed && st.runs.count == runs, mine.text + " / " + thread.text)
    me.claudeSessionId = nil
    var circle = (text: "never tried", failed: false)
    bird.heard = {
        ToolServer.handle(["id": 2, "method": "tools/call", "params": ["name": "ask_session", "arguments": ["app": "meldryn", "id": me.id.uuidString, "message": "And you?"]]], session: other.id, kind: "sessions") { r in
            let d = r["result"] as? [String: Any]
            circle = ((d?["content"] as? [[String: Any]])?.first?["text"] as? String ?? "", d?["isError"] as? Bool ?? false)
            DispatchQueue.main.async { app.handle([.text("The listener's answer."), .turnDone(error: nil)], in: other) }
        }
    }
    let told = use("ask_session", ["app": "meldryn", "id": other.id.uuidString, "message": "What's up?"], me)
    check("link: a Meldryn chat is asked in the chat itself and answers", !told.failed && told.text.contains("The listener's answer.") && bird.got.last?.contains("What's up?") == true && other.messages.contains { $0.author == .you && $0.text.contains("What's up?") }, told.text)
    check("link: a chat that's answering another can't ask on", circle.failed && circle.text.contains("can't ask"), circle.text)
    check("link: a chat with full access is held to the asker's while it answers, then gets it back", bird.with.last == .ask && other.access == .full, "had \(bird.with.last?.name ?? "-"), now \(other.access.name)")
    other.claudeSessionId = claudeB
    let c = st.runs.count
    _ = use("ask_session", ["app": "claude", "id": claudeB, "message": "By your thread"], me)
    check("link: a Meldryn chat's own thread is asked through the chat, never behind its back", st.runs.count == c && bird.got.last?.contains("By your thread") == true, bird.got.last ?? "")
    bird.heard = nil
    let g = bird.got.count
    app.send("Working on it", in: other)
    let no = use("ask_session", ["app": "meldryn", "id": other.id.uuidString, "message": "Now?"], me)
    check("link: a chat that's working is refused", no.failed && no.text.contains("working") && bird.got.count == g + 1, no.text)
    app.handle([.turnDone(error: nil)], in: other)

    let bad = st.runs.filter { r in r.args.contains { a in bypasses.contains { a.lowercased().contains($0) } } }
    check("link: no question from a chat ever passes a bypass, not even from full access", bad.isEmpty, "\(st.runs.count) calls, \(bad.count) with one")
}

/// Acts as whichever tool it is named after.
private let standIn = #"""
#!/usr/bin/python3 -I
# Stands in for claude, codex and grok: writes down how it was called, answers in each tool's own format,
# and never talks to a model. What it does is set by files next to its bin folder.
import json, os, sys, time, uuid
me = os.path.basename(sys.argv[0]); root = os.path.dirname(os.path.dirname(os.path.abspath(sys.argv[0]))); a = sys.argv[1:]
def setting(name, d=""):
    for n in (me + "-" + name, name):
        try: return open(os.path.join(root, n)).read()
        except OSError: pass
    return d
def say(o): sys.stdout.write((o if isinstance(o, str) else json.dumps(o)) + "\n"); sys.stdout.flush()
def opt(*names):
    for i, x in enumerate(a):
        for n in names:
            if x == n and i + 1 < len(a): return a[i + 1]
            if x.startswith(n + "="): return x[len(n) + 1:]
    return None
mode = setting("mode", "ok").strip()

if me == "codex" and "app-server" in a:
    if mode == "broken": sys.stderr.write("the thread store is damaged\n"); sys.exit(1)
    if mode == "silent": time.sleep(600)
    db = json.loads(setting("threads", "[]"))
    for line in sys.stdin:
        try: m = json.loads(line)
        except ValueError: continue
        if "id" not in m or "method" not in m: continue
        p = m.get("params") or {}; k = m["method"]
        with open(os.path.join(root, "rpc.log"), "a") as f: f.write(json.dumps({"method": k, "params": p}) + "\n")
        bare = lambda t: {**t, "turns": []}
        if k == "initialize": r = {"userAgent": "fake", "codexHome": os.path.join(root, "home/.codex"), "platformFamily": "unix", "platformOs": "macos"}
        elif k == "configRequirements/read" and "params" not in m: r = {"requirements": {"featureRequirements": {"hooks": True}} if mode == "managed" else None}
        elif k == "config/read" and mode != "noconfig": r = {"config": {"mcp_servers": json.loads(setting("servers", "{}"))}, "origins": {}}
        elif k == "thread/list":
            rows = [t for t in db if (p.get("archived") or False) == t.get("archived", False)]
            kinds = p.get("sourceKinds")
            kind = lambda t: "subAgent" if isinstance(t["source"], dict) else t["source"]
            rows = [t for t in rows if (kind(t) in kinds if kinds else kind(t) in ("cli", "vscode"))]
            if p.get("searchTerm"): rows = [t for t in rows if p["searchTerm"].lower() in ((t.get("name") or "") + t["preview"]).lower()]
            rows.sort(key=lambda t: -t["updatedAt"])
            start = int(p.get("cursor") or 0); n = p.get("limit") or 25
            r = {"data": [bare(t) for t in rows[start:start + n]], "nextCursor": str(start + n) if len(rows) > start + n else None, "backwardsCursor": None}
        elif k in ("thread/read", "thread/turns/list"):
            t = next((t for t in db if t["id"] == p.get("threadId")), None)
            if not t: say({"id": m["id"], "error": {"code": -32600, "message": "thread not loaded: " + str(p.get("threadId"))}}); continue
            if k == "thread/read": r = {"thread": t if p.get("includeTurns") else bare(t)}
            else:
                turns = t["turns"] if p.get("sortDirection") == "asc" else t["turns"][::-1]
                start = int(p.get("cursor") or 0); n = p.get("limit") or 25
                r = {"data": turns[start:start + n], "nextCursor": str(start + n) if len(turns) > start + n else None, "backwardsCursor": None}
        else: say({"id": m["id"], "error": {"code": -32601, "message": "not in the fake: " + k}}); continue
        say({"id": m["id"], "result": r})
    sys.exit(0)

flags = {"claude": {"--print", "-p", "--fork-session", "--verbose", "--strict-mcp-config", "--no-session-persistence", "--restricted", "--include-partial-messages", "--safe-mode", "--disable-slash-commands"},
         "codex": {"--ignore-rules", "--json", "--skip-git-repo-check", "--ephemeral", "--last", "--all"},
         "grok": {"--no-subagents", "--no-memory", "--no-plan", "--disable-web-search", "--fork-session", "--verbose"}}[me]
words, i = [], 0
while i < len(a):      # what's left once options and their values are gone
    if a[i] == "--": words += a[i + 1:]; break
    if a[i].startswith("-") and a[i] != "-": i += 1 if a[i] in flags or "=" in a[i] else 2; continue
    words.append(a[i]); i += 1
def piped(): return "" if sys.stdin is None or sys.stdin.isatty() else sys.stdin.buffer.read().decode("utf-8", "replace")
text = ""
if me == "claude":
    if opt("--input-format") == "stream-json":
        for line in sys.stdin:
            try: m = json.loads(line)
            except ValueError: continue
            if m.get("type") == "control_request": say({"type": "control_response", "response": {"subtype": "success", "request_id": m.get("request_id"), "response": {}}})
            if m.get("type") == "user":
                c = m["message"]["content"]; text = c if isinstance(c, str) else "".join(x.get("text", "") for x in c); break
        if mode == "tools":      # asks the app for its sessions tools, the way Claude Code does, and says what it got
            say({"type": "control_request", "request_id": "q1", "request": {"subtype": "mcp_message", "server_name": "harness-sessions",
                 "message": {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}}})
            for line in sys.stdin:
                try: m = json.loads(line)
                except ValueError: continue
                if m.get("type") == "control_response" and m["response"].get("request_id") == "q1":
                    open(os.path.join(root, "answer"), "w").write(" ".join(t["name"] for t in m["response"]["response"]["mcp_response"]["result"]["tools"])); break
    else: text = words[-1] if words else piped()
elif me == "codex":
    last = words[-1] if len(words) > 2 else "-"
    text = piped() if last == "-" else last
else:
    f = opt("--prompt-file"); j = opt("--prompt-json")
    if f: text = open(f, encoding="utf-8").read()
    elif j: text = "".join(x.get("text", "") for x in json.loads(j))
    else: text = opt("-p", "--single") or piped()

n = f"{time.time():.4f}-{os.getpid()}.json"
os.makedirs(os.path.join(root, "runs"), exist_ok=True)
tmp = os.path.join(root, "." + n)
json.dump({"tool": me, "args": a, "text": text, "cwd": os.getcwd(), "pid": os.getpid()}, open(tmp, "w")); os.rename(tmp, os.path.join(root, "runs", n))

if mode == "slow": time.sleep(float(setting("secs", "3")))
if mode == "hang": time.sleep(600)
why = setting("why", "Your plan's limit is reached. It resets at 4pm.").strip()
answer = setting("answer", f"The {me} session says hello.")
sid = opt("--resume", "-r") or (words[2] if len(words) > 2 else str(uuid.uuid4()))
if "--fork-session" in a:
    old, sid = sid, opt("--session-id") or str(uuid.uuid4())
    if me == "claude" and "--no-session-persistence" not in a:      # a copy is a session file of its own, next to the first
        for d, _, names in os.walk(os.path.join(root, "home/.claude/projects")):
            if old + ".jsonl" in names:
                with open(os.path.join(d, sid + ".jsonl"), "w") as f: f.write(open(os.path.join(d, old + ".jsonl")).read().replace(old, sid))
fmt = opt("--output-format")
if me == "claude":
    if mode == "fail" and fmt in (None, "text"): say(why); sys.exit(1)
    if mode == "fail-stderr": sys.stderr.write(why + "\n"); sys.exit(1)
    bad = mode == "fail"
    if fmt == "stream-json":
        say({"type": "system", "subtype": "init", "session_id": sid, "cwd": os.getcwd(), "tools": []})
        say({"type": "assistant", "session_id": sid, "message": {"role": "assistant", "content": [{"type": "text", "text": why if bad else answer}]}})
    if fmt in ("json", "stream-json"): say({"type": "result", "subtype": "success", "is_error": bad, "result": why if bad else answer, "session_id": sid, "num_turns": 1})
    else: say(answer)
    sys.exit(1 if bad else 0)
if me == "codex":
    out = opt("-o", "--output-last-message"); js = "--json" in a
    if js: say({"type": "thread.started", "thread_id": sid}); say({"type": "turn.started"})
    if mode == "fail-stderr": sys.stderr.write("Error: " + why + "\n"); sys.exit(1)
    if mode == "fail":
        if js: say({"type": "error", "message": why}); say({"type": "turn.failed", "error": {"message": why}})
        else: sys.stderr.write("ERROR: " + why + "\n")
        sys.exit(1)
    if js:
        say({"type": "item.completed", "item": {"id": "item_0", "type": "command_execution", "command": "ls", "aggregated_output": "TOOL NOISE", "exit_code": 0, "status": "completed"}})
        say({"type": "item.completed", "item": {"id": "item_1", "type": "agent_message", "text": answer}})
        say({"type": "turn.completed", "usage": {"input_tokens": 1, "cached_input_tokens": 0, "output_tokens": 1}})
    else: say(answer)
    if out: open(out, "w").write(answer)
    sys.exit(0)
if mode == "fail-stderr" or (mode == "fail" and fmt in (None, "plain", "text")): sys.stderr.write("Error: " + why + "\n"); sys.exit(1)
if mode == "fail": say({"type": "error", "message": why}); sys.exit(1)
if fmt == "json": say(json.dumps({"text": answer, "stopReason": "end_turn", "sessionId": sid, "requestId": "r", "subtype": "success", "is_error": False, "result": answer}, indent=2))
elif fmt == "streaming-json":
    say({"type": "thought", "data": "PRIVATE THOUGHT"}); say({"type": "text", "data": answer}); say({"type": "end", "stopReason": "end_turn", "sessionId": sid})
else: say(answer)
"""#
