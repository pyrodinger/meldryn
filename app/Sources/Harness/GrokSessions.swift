import Darwin
import Foundation

/// Grok Build's sessions, from its own files in ~/.grok/sessions, and asked through its own `grok` command.
/// One folder per project, named after its path; in it one folder per session, with summary.json (title, dates),
/// chat_history.jsonl (what was said) and events.jsonl (when each turn started and ended).
struct GrokSessions: SessionSource {
    let app = Provider.grok
    var root = URL(fileURLWithPath: GrokEngine.home + "/.grok/sessions")
    var executable: URL? = GrokEngine.executable

    private static let files = FileManager.default
    /// Copies made to ask a session that's open elsewhere start with this ("meld"), so they can be left out of the list.
    private static let copyMark = "6D656C64"

    // MARK: Finding

    func list(search: String?, limit: Int) throws -> [LinkedSession] {
        guard limit > 0 else { return [] }
        var all: [(session: LinkedSession, at: URL)] = []
        for group in folders(in: root) {
            // The folder's name is the project's path, so temporary ones are passed over without opening anything.
            if let path = group.lastPathComponent.removingPercentEncoding, Self.temporary(path) { continue }
            for at in folders(in: group) where !at.lastPathComponent.uppercased().hasPrefix(Self.copyMark) {
                guard let d = summary(at), !Self.helper(d), (d["num_messages"] as? Int ?? 1) > 0,
                      let s = session(d, at), !Self.temporary(s.folder) else { continue }
                all.append((s, at))
            }
        }
        all.sort { $0.session.updated > $1.session.updated }
        let terms = (search ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        // What was said is searched too, newest sessions first, for as long as that stays quick.
        let until = Date().addingTimeInterval(0.5)
        var found: [LinkedSession] = []
        for (s, at) in all {
            if found.count == limit { break }
            let has = { (text: String) in terms.allSatisfy { text.localizedCaseInsensitiveContains($0) } }
            guard terms.isEmpty || has(s.title + "\n" + s.folder)
                    || (Date() < until && has(said(at, limit: 60, within: 4 << 20).map(\.text).joined(separator: "\n"))) else { continue }
            found.append(finished(s, at))
        }
        return found
    }

    func find(_ id: String) throws -> LinkedSession? {
        guard let at = place(id), let d = summary(at), let s = session(d, at) else { return nil }
        return finished(s, at)
    }

    /// What takes opening more files, so it's done only for the sessions that are shown.
    private func finished(_ s: LinkedSession, _ at: URL) -> LinkedSession {
        var s = s
        s.busy = working(at)
        if s.title.isEmpty { s.title = said(at, limit: 20, within: 4 << 20).first { $0.who == .user }.map { Self.short($0.text) } ?? "Untitled" }
        return s
    }

    private func folders(in url: URL) -> [URL] {
        ((try? Self.files.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    }

    /// Where a session is kept. The id also goes to a command, so it has to look like one.
    private func place(_ id: String) -> URL? {
        guard id.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]*$", options: .regularExpression) != nil else { return nil }
        return folders(in: root).lazy.map { $0.appendingPathComponent(id) }
            .first { Self.files.fileExists(atPath: $0.appendingPathComponent("summary.json").path) }
    }

    private func summary(_ at: URL) -> [String: Any]? {
        (try? Data(contentsOf: at.appendingPathComponent("summary.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    }

    private func session(_ d: [String: Any], _ at: URL) -> LinkedSession? {
        guard let folder = (d["info"] as? [String: Any])?["cwd"] as? String else { return nil }
        let title = [d["generated_title"], d["session_summary"]].lazy.compactMap { $0 as? String }.map { Self.short(Self.words($0)) }
            .first { !$0.isEmpty && !$0.hasPrefix("<") }      // a wrapped first message, cut short, isn't a title
        let date = [d["last_active_at"], d["updated_at"], d["created_at"]].lazy.compactMap { ($0 as? String).flatMap(Self.date) }.first
        return LinkedSession(app: app, id: at.lastPathComponent, title: title ?? "", folder: folder, updated: date ?? .distantPast)
    }

    /// Sessions another session started for itself.
    private static func helper(_ d: [String: Any]) -> Bool {
        d["hidden"] as? Bool == true || d["subagent_type"] is String || (d["session_kind"] as? String)?.lowercased().contains("subagent") == true
    }

    private static func temporary(_ path: String) -> Bool {
        ["/private/tmp", "/tmp", "/var/folders", "/private/var/folders"].contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private static func short(_ s: String) -> String {
        let line = s.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return line.count > 90 ? line.prefix(89) + "…" : line
    }

    /// Grok writes six digits after the second; the formatter only promises three.
    private static func date(_ s: String) -> Date? {
        let parts = s.split(separator: ".", maxSplits: 1)
        guard parts.count == 2 else { return plain.date(from: s) }
        let digits = parts[1].prefix { $0.isNumber }
        return plain.date(from: String(parts[0]) + parts[1].drop { $0.isNumber })?.addingTimeInterval(Double("0." + digits) ?? 0)
    }
    private static let plain = ISO8601DateFormatter()

    // MARK: Busy

    /// Grok keeps a session's events.jsonl open for as long as it has the session open. Only Grok's own processes
    /// are looked at: asking macOS who has a file open goes through all of them, and takes over half a second.
    private func open(_ at: URL) -> Bool {
        var file = stat()
        guard stat(at.appendingPathComponent("events.jsonl").path, &file) == 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(max(0, Int(n))).contains { pid in
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, 4096) > 0, String(cString: path).split(separator: "/").last?.lowercased().contains("grok") == true else { return false }
            let one = MemoryLayout<proc_fdinfo>.stride
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)) / one + 16)
            let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * one))
            return fds.prefix(max(0, Int(size)) / one).contains { fd in
                guard fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return false }
                var v = vnode_fdinfo()
                let want = Int32(MemoryLayout<vnode_fdinfo>.size)
                return proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEINFO, &v, want) == want
                    && v.pvi.vi_stat.vst_ino == file.st_ino && v.pvi.vi_stat.vst_dev == UInt32(bitPattern: file.st_dev)
            }
        }
    }

    /// A turn that started and hasn't ended, in a session something has open. A turn cut off by a crash isn't work.
    private func working(_ at: URL) -> Bool {
        var started = false
        backwards(at.appendingPathComponent("events.jsonl"), within: 8 << 20) { line in
            guard line.range(of: Self.turn) != nil, let d = Self.json(line), let type = d["type"] as? String,
                  type == "turn_started" || type == "turn_ended" else { return true }
            started = type == "turn_started"
            return false
        }
        return started && open(at)
    }
    private static let turn = Data(#""turn_"#.utf8)

    // MARK: Reading

    func read(_ id: String, limit: Int) throws -> [LinkedLine] {
        guard let at = place(id) else { throw LinkProblem("That Grok session isn't on this Mac any more.") }
        return said(at, limit: limit)
    }

    /// The last messages, read from the end of the file, so a long session costs no more than a short one.
    private func said(_ at: URL, limit: Int, within: Int = .max) -> [LinkedLine] {
        guard limit > 0 else { return [] }
        var lines: [LinkedLine] = [], turns: [Int?] = []
        var held: [Int] = []       // replies whose turn isn't known yet: its question comes before them
        backwards(at.appendingPathComponent("chat_history.jsonl"), within: within) { line in
            // Thinking and tool output can be huge. They're told apart by how the line begins, and never parsed.
            let head = line.prefix(40)
            let mine = head.range(of: Self.user) != nil
            guard mine || head.range(of: Self.assistant) != nil, let d = Self.json(line) else { return true }
            // Text Grok adds itself is marked, or is the description of this Mac that opens the session.
            if d["synthetic_reason"] is String { return true }
            let raw = (d["content"] as? String) ?? (d["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            if mine, d["prompt_index"] == nil, !raw.contains("<user_query>") { return true }
            let n = d["prompt_index"] as? Int
            if mine { held.forEach { turns[$0] = n }; held = [] }
            let text = mine ? Self.words(raw) : raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, lines.count < limit {
                if !mine { held.append(lines.count) }
                lines.append(LinkedLine(who: mine ? .user : .assistant, text: text))
                turns.append(n)
            }
            // Goes on to the question of the oldest reply, which says when that was.
            return lines.count < limit || !held.isEmpty
        }
        let times = times(at, from: turns.compactMap { $0 }.min(), within: within)
        for i in lines.indices {
            guard let n = turns[i] else { continue }
            // Only a turn's last reply has a time of its own: when the turn ended.
            if lines[i].who == .user { lines[i].at = times.started[n] }
            else if i == 0 || lines[i - 1].who == .user { lines[i].at = times.ended[n] }
        }
        return lines.reversed()
    }
    private static let user = Data(#""type":"user""#.utf8), assistant = Data(#""type":"assistant""#.utf8)

    private func times(_ at: URL, from first: Int?, within: Int) -> (started: [Int: Date], ended: [Int: Date]) {
        var started: [Int: Date] = [:], ended: [Int: Date] = [:], end: Date?
        guard let first else { return (started, ended) }
        backwards(at.appendingPathComponent("events.jsonl"), within: min(within, 32 << 20)) { line in
            guard line.range(of: Self.turn) != nil, let d = Self.json(line), let when = (d["ts"] as? String).flatMap(Self.date) else { return true }
            if d["type"] as? String == "turn_ended" { end = when }
            guard d["type"] as? String == "turn_started", let n = d["turn_number"] as? Int else { return true }
            if started[n] == nil { started[n] = when; ended[n] = end }
            end = nil
            return n > first
        }
        return (started, ended)
    }

    private static func json(_ line: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] }

    /// Calls `each` with the lines of a file, last first, until it returns false. Stops after `within` bytes.
    /// Read in pieces, not mapped: Grok may shorten the file meanwhile.
    private func backwards(_ url: URL, within: Int, _ each: (Data) -> Bool) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return }
        var at = size, tail: [Data] = []       // the pieces of a line that began further back, last first
        let whole = { (head: Data) in tail.reversed().reduce(into: head) { $0.append($1) } }
        while at > 0, size - at < UInt64(clamping: within) {
            // A small first piece: what's wanted is mostly right at the end.
            let step = min(at, at == size ? 1 << 18 : 1 << 22)
            at -= step
            var go = true
            let more: Bool = autoreleasepool {
                guard (try? h.seek(toOffset: at)) != nil, let part = try? h.read(upToCount: Int(step)), part.count == Int(step) else { return false }
                var end = part.count
                part.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                    var i = end - 1
                    while i >= 0, go {
                        if b[i] == 0x0A {
                            let line = whole(Data(b[(i + 1)..<end]))
                            tail = []; end = i
                            if !line.isEmpty { go = each(line) }
                        }
                        i -= 1
                    }
                    if go, end > 0 { tail.append(Data(b[0..<end])) }
                }
                return go
            }
            if !more { return }
        }
        if at == 0, !tail.isEmpty { _ = each(whole(Data())) }
    }

    /// What the user typed, out of what Grok and Meldryn wrap around it.
    static func words(_ raw: String) -> String {
        var s = raw
        if let a = s.range(of: "<user_query>") {
            let b = s.range(of: "</user_query>", options: .backwards, range: a.upperBound..<s.endIndex)
            s = String(s[a.upperBound..<(b?.lowerBound ?? s.endIndex)])
        }
        s = s.replacingOccurrences(of: #"(?s)<system-reminder>.*?</system-reminder>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // The chat so far, given to a model that joined late: the new message comes after it.
        if s.hasPrefix("<conversation_so_far>"), let end = s.range(of: "</conversation_so_far>", options: .backwards) {
            s = String(s[end.upperBound...])
        }
        // A turn in a group chat: the user's words are in the block, and what follows it are instructions.
        if s.hasPrefix("<collaboration>"), let end = s.range(of: "</collaboration>", options: .backwards) {
            let block = s[..<end.lowerBound]
            let intro = block[..<(block.range(of: "\n\n")?.lowerBound ?? block.endIndex)]
            if let mine = block.range(of: "\n\nUser: ", options: .backwards) {
                let rest = block[mine.upperBound...]
                // It ends where the next member speaks; the block begins with who they are.
                let names = intro.split(separator: "\n").filter { $0.hasPrefix("- ") }.compactMap { row -> String? in
                    let row = row.dropFirst(2)
                    return row.range(of: " (").map { NSRegularExpression.escapedPattern(for: String(row[..<$0.lowerBound])) }
                }
                let next = names.isEmpty ? nil : rest.range(of: "\n\n(" + names.joined(separator: "|") + #")( \([^)\n]*\))?: "#, options: .regularExpression)
                s = String(rest[..<(next?.lowerBound ?? rest.endIndex)])
            } else {
                // Only other members spoke since: what they said is what it was sent.
                let new = block[intro.endIndex...]
                s = String(new.allSatisfy(\.isWhitespace) ? s[end.upperBound...] : new)
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Asking

    /// Tools that change something, run something, start helpers or wait for a person.
    private static let hands = ["run_terminal_cmd", "run_terminal_command", "monitor", "write", "search_replace", "hashline_edit", "StrReplace", "Delete",
                                "Agent", "task", "spawn_subagent", "workflow", "scheduler_create", "scheduler_delete",
                                "image_gen", "image_edit", "image_to_video", "reference_to_video", "send_feedback",
                                "use_tool", "CallMcpTool", "Execute"]      // the ways to a connected (MCP) tool
    private static let waits = ["ask_user_question", "enter_plan_mode", "exit_plan_mode"]

    static let readOptions = ["--permission-mode", "dontAsk", "--no-memory", "--no-subagents",
                              "--disallowed-tools", (hands + waits).joined(separator: ",")]
        + ["Bash", "Edit", "Write", "MCPTool"].flatMap { ["--deny", $0] }

    static func arguments(id: String, prompt: String, reach: LinkReach, copy: String?) -> [String] {
        var a = ["--resume", id, "--prompt-file", prompt, "--output-format", "json"]
        if let copy { a += ["--fork-session", "--session-id", copy] }
        switch reach {
        case .read:
            // dontAsk refuses whatever isn't already allowed; the rules hold even where the user allowed these for good.
            // Connected tools are all refused: nothing says which of them only read.
            a += readOptions
        case .edit:
            a += ["--permission-mode", "acceptEdits", "--disallowed-tools", waits.joined(separator: ",")]
        }
        return a
    }

    /// Sessions being asked right now. Grok takes a moment to open one, so a second question can't go by the file alone.
    private static var asking: Set<String> = []
    private static let lock = NSLock()

    func ask(_ s: LinkedSession, _ text: String, files: [String], reach: LinkReach) throws -> LinkAsk {
        guard let executable else { throw LinkProblem("Grok Build isn't installed on this Mac.") }
        guard let at = place(s.id) else { throw LinkProblem("That Grok session isn't on this Mac any more.") }
        var isFolder: ObjCBool = false
        guard Self.files.fileExists(atPath: s.folder, isDirectory: &isFolder), isFolder.boolValue else {
            throw LinkProblem("That Grok session's folder is gone, so it can't be opened: \(s.folder)")
        }
        // The question and the answer go through files only this user can read: no length limit, and not in the process list.
        let desk = Self.files.temporaryDirectory.appendingPathComponent("grok-ask-" + UUID().uuidString)
        try Self.files.createDirectory(at: desk, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let prompt = desk.appendingPathComponent("question.txt"), out = desk.appendingPathComponent("answer.json"), err = desk.appendingPathComponent("errors.txt")

        // Open elsewhere, the other window wouldn't see the new messages and would write over them. A copy answers instead.
        let free = Self.lock.withLock { Self.asking.insert(s.id).inserted }
        let copy = !free || open(at) ? Self.copyMark + UUID().uuidString.dropFirst(8) : nil
        let tidy = {
            if free { Self.lock.withLock { _ = Self.asking.remove(s.id) } }
            try? Self.files.removeItem(at: desk)
        }

        let ask = LinkAsk(s)
        ask.copied = copy != nil
        let p = Process()
        do {
            var body = text
            // A message that starts with a slash would be run as one of Grok's commands.
            if body.drop(while: \.isWhitespace).first == "/" { body = "Message:\n" + body }
            if !files.isEmpty { body += "\n\nAttached files:\n" + files.map { "- \($0)" }.joined(separator: "\n") }
            try Data(body.utf8).write(to: prompt)
            try Data().write(to: out); try Data().write(to: err)
            p.executableURL = executable
            p.arguments = Self.arguments(id: s.id, prompt: prompt.path, reach: reach, copy: copy?.lowercased())
            p.currentDirectoryURL = URL(fileURLWithPath: s.folder)
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "\(GrokEngine.home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
            env["PWD"] = s.folder
            p.environment = env
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = try FileHandle(forWritingTo: out)
            p.standardError = try FileHandle(forWritingTo: err)
            p.terminationHandler = { p in
                let answer = Self.answer((try? Data(contentsOf: out)) ?? Data(), (try? Data(contentsOf: err)) ?? Data(), ok: p.terminationStatus == 0 && p.terminationReason == .exit)
                tidy()
                ask.finish(answer)
            }
            try p.run()
        } catch {
            tidy()
            throw LinkProblem("Grok couldn't be started: \(error.localizedDescription)")
        }
        ask.cancel = {
            guard p.isRunning else { return }
            ask.finish(.failure(LinkProblem("The question to Grok was stopped.")))
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }
        return ask
    }

    /// Grok prints one JSON object: the reply, or an error with its reason.
    static func answer(_ out: Data, _ err: Data, ok: Bool) -> Result<String, Error> {
        let fail = { (why: String?) -> Result<String, Error> in
            .failure(LinkProblem(why.map { "Grok couldn't answer: \($0)" } ?? "Grok couldn't answer and didn't say why."))
        }
        let d = json(out) ?? out.split(separator: 0x0A).reversed().lazy.compactMap { json(Data($0)) }.first
        guard let d else {
            let last = String(decoding: err, as: UTF8.self).split(whereSeparator: \.isNewline).last.map(String.init)
            return fail(last?.replacingOccurrences(of: #"^Error:\s*"#, with: "", options: .regularExpression).nilIfEmpty)
        }
        let text = (d["text"] as? String ?? d["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let stop = d["stopReason"] as? String ?? "end_turn"
        if !ok || d["type"] as? String == "error" || d["is_error"] as? Bool == true {
            return fail((d["message"] as? String ?? d["error"] as? String)?.nilIfEmpty
                        ?? ["cancelled": "the turn was cancelled", "max_turn_requests": "it reached its limit of steps"][stop])
        }
        if stop == "refusal" { return .failure(LinkProblem("Grok declined to answer this one.")) }
        if text.isEmpty { return .failure(LinkProblem("Grok finished without saying anything.")) }
        return .success(stop == "max_tokens" ? text + "\n\n(Cut off here: the reply hit Grok's length limit.)" : text)
    }
}
