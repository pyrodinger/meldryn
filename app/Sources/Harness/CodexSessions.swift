import Darwin
import Foundation

/// Codex's sessions, listed and read through a short-lived `codex app-server`, and asked through `codex exec`.
/// Listing and reading use thread/list, thread/read and thread/turns/list, which open nothing and change nothing.
struct CodexSessions: SessionSource {
    let app = Provider.openai
    var executable: URL? = CodexEngine.executable
    /// Put before Codex's own arguments.
    var arguments: [String] = []
    /// Where Codex keeps its sessions.
    var home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CODEX_HOME"]?.nilIfEmpty ?? GrokEngine.home + "/.codex")
    var patience: TimeInterval = 15

    private static let files = FileManager.default
    private static let gone = LinkProblem("That Codex session isn't on this Mac any more.")

    // MARK: Finding

    func list(search: String?, limit: Int) throws -> [LinkedSession] {
        guard limit > 0 else { return [] }
        let server = try Server(self)
        defer { server.close() }
        // Codex's own search only looks at titles, so the folder and the first message are matched here.
        let terms = (search ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        let until = Date().addingTimeInterval(1.5)
        var found: [LinkedSession] = [], cursor: String?
        repeat {
            // Every kind but subagents, which reviews and guardians are too. Archived ones are left out unless asked for.
            // The index alone is enough, and it spares Codex going through every session file to repair it.
            var params: [String: Any] = ["limit": 100, "sortKey": "updated_at", "sortDirection": "desc", "modelProviders": [String](),
                                         "sourceKinds": ["cli", "vscode", "exec", "appServer", "unknown"], "useStateDbOnly": true]
            if let cursor { params["cursor"] = cursor }
            let page = try server.request("thread/list", params)
            for t in page["data"] as? [[String: Any]] ?? [] where found.count < limit {
                guard !Self.helper(t), var s = Self.session(t), !Self.temporary(s.folder) else { continue }
                if !terms.isEmpty {
                    let text = s.title + "\n" + s.folder + "\n" + Self.words(t["preview"] as? String ?? "")
                    guard terms.allSatisfy({ text.localizedCaseInsensitiveContains($0) }) else { continue }
                }
                s.busy = working(t)
                found.append(s)
            }
            cursor = page["nextCursor"] as? String
        } while cursor != nil && found.count < limit && Date() < until
        return found
    }

    func find(_ id: String) throws -> LinkedSession? {
        guard UUID(uuidString: id) != nil else { return nil }
        let server = try Server(self)
        defer { server.close() }
        guard let t = try thread(id, server), var s = Self.session(t) else { return nil }
        s.busy = working(t)
        return s
    }

    private func thread(_ id: String, _ server: Server) throws -> [String: Any]? {
        do { return try server.request("thread/read", ["threadId": id, "includeTurns": false])["thread"] as? [String: Any] }
        catch let no as Server.Refused where no.why.contains("thread not loaded") || no.why.contains("not found") { return nil }
    }

    private static func session(_ t: [String: Any]) -> LinkedSession? {
        guard let id = t["id"] as? String, let folder = t["cwd"] as? String else { return nil }
        let title = [t["name"], t["preview"]].lazy.compactMap { $0 as? String }.map { short(words($0)) }.first { !$0.isEmpty }
        let at = (t["updatedAt"] as? Double) ?? (t["createdAt"] as? Double)
        return LinkedSession(app: .openai, id: id, title: title ?? "Untitled", folder: folder, updated: at.map(Date.init(timeIntervalSince1970:)) ?? .distantPast)
    }

    /// Sessions another session started for itself, and the copies `ask` makes.
    private static func helper(_ t: [String: Any]) -> Bool {
        t["ephemeral"] as? Bool == true || t["parentThreadId"] is String || (t["source"] as? [String: Any])?["subAgent"] != nil
            || (t["source"] as? String == "exec" && t["forkedFromId"] is String)
    }

    private static func temporary(_ path: String) -> Bool {
        ["/private/tmp", "/tmp", "/var/folders", "/private/var/folders"].contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private static func short(_ s: String) -> String {
        let line = s.split(maxSplits: 1, whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return line.count > 90 ? line.prefix(89) + "…" : line
    }

    // MARK: Busy

    /// Codex lets one process at a time write to a session, and that process holds a lock on it for as long as it has the
    /// session open. This only looks at who holds the lock and never takes it.
    private func open(_ id: String) -> Bool {
        let fd = Darwin.open(home.appendingPathComponent("thread-writer-locks/\(id).lock").path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var l = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        return fcntl(fd, F_GETLK, &l) == 0 && l.l_type != Int16(F_UNLCK)
    }

    /// A session's status only says what this app server has open itself, so for one that's open in another process
    /// the session's file tells whether its last turn has ended. One cut off by a crash has no process holding it.
    private func working(_ t: [String: Any]) -> Bool {
        if (t["status"] as? [String: Any])?["type"] as? String == "active" { return true }
        guard let id = t["id"] as? String, open(id), let path = t["path"] as? String,
              let h = FileHandle(forReadingAtPath: path), var at = try? h.seekToEnd() else { return false }
        defer { try? h.close() }
        // Backwards in pieces that overlap a little, in case a marker sits across two.
        let step: UInt64 = 1 << 20, floor = at > 128 << 20 ? at - 128 << 20 : 0
        while at > floor {
            let from = at > step ? at - step : 0
            guard (try? h.seek(toOffset: from)) != nil, let part = try? h.read(upToCount: Int(at - from) + 64), !part.isEmpty else { return false }
            let last = { (m: Data) in part.range(of: m, options: .backwards)?.lowerBound ?? -1 }
            let began = last(Self.began), ended = Self.ended.map(last).max() ?? -1
            if began >= 0 || ended >= 0 { return began > ended }
            at = from
        }
        return false
    }
    private static let began = Data(#""payload":{"type":"task_started""#.utf8)
    private static let ended = [#""payload":{"type":"task_complete""#, #""payload":{"type":"turn_aborted""#].map { Data($0.utf8) }

    // MARK: Reading

    func read(_ id: String, limit: Int) throws -> [LinkedLine] {
        guard UUID(uuidString: id) != nil else { throw Self.gone }
        guard limit > 0 else { return [] }
        let server = try Server(self)
        defer { server.close() }
        guard try thread(id, server) != nil else { throw Self.gone }
        // From the last turn back, a few at a time, so a long session costs no more than a short one.
        var lines: [LinkedLine] = [], cursor: String?
        repeat {
            var params: [String: Any] = ["threadId": id, "limit": 5, "sortDirection": "desc", "itemsView": "full"]
            if let cursor { params["cursor"] = cursor }
            let page = try server.request("thread/turns/list", params)
            for turn in page["data"] as? [[String: Any]] ?? [] { lines = Self.lines(turn) + lines }
            cursor = page["nextCursor"] as? String
        } while cursor != nil && lines.count < limit
        return Array(lines.suffix(limit))
    }

    /// What was said in one turn. Remarks made between steps count only while there's no answer yet.
    static func lines(_ turn: [String: Any]) -> [LinkedLine] {
        let items = turn["items"] as? [[String: Any]] ?? []
        let answered = items.contains { $0["type"] as? String == "agentMessage" && $0["phase"] as? String == "final_answer" }
        var out: [LinkedLine] = []
        for i in items {
            switch i["type"] as? String {
            case "userMessage":
                let text = (i["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.map(words).filter { !$0.isEmpty }.joined(separator: "\n\n")
                if !text.isEmpty { out.append(LinkedLine(who: .user, text: text)) }
            case "agentMessage":
                if answered, i["phase"] as? String == "commentary" { continue }
                let text = (i["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { out.append(LinkedLine(who: .assistant, text: text)) }
            default: continue
            }
        }
        // Codex only says when the turn began and ended: the times of its first question and its last answer.
        let time = { (key: String) in (turn[key] as? Double).map(Date.init(timeIntervalSince1970:)) }
        if out.first?.who == .user { out[0].at = time("startedAt") }
        if out.last?.who == .assistant { out[out.count - 1].at = time("completedAt") }
        return out
    }

    /// What the user typed, out of what Codex and Meldryn wrap around it.
    static func words(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // The chat so far, given to a model that joined late: the new message comes after it.
        if s.hasPrefix("<conversation_so_far>") {
            s = s.range(of: "</conversation_so_far>", options: .backwards).map { String(s[$0.upperBound...]) } ?? ""
        }
        // A turn in a group chat: the user's words are in the block, and what follows it are instructions.
        if s.hasPrefix("<collaboration>") {
            let block = s[..<(s.range(of: "</collaboration>", options: .backwards)?.lowerBound ?? s.endIndex)]
            guard let mine = block.range(of: "\n\nUser: ", options: .backwards) else { return "Group chat in Meldryn" }
            let rest = block[mine.upperBound...]
            let next = rest.range(of: #"\n\n[A-Z][^\n:]{0,60}: "#, options: .regularExpression)
            s = String(rest[..<(next?.lowerBound ?? rest.endIndex)])
        }
        // After the long wrappings are off: these look through all that's left.
        if s.contains("<") || s.hasPrefix("#") {
            s = s.replacingOccurrences(of: #"(?s)<(system-reminder|environment_context|user_instructions|INSTRUCTIONS|permissions instructions|transcript_delta)>.*?</\1>"#,
                                       with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?m)^# AGENTS\.md instructions.*$|</?realtime_delegation>|</?input>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // The Codex app lists attached files first, then the message.
        if s.hasPrefix("# "), let ask = s.range(of: #"(?m)^## My request[^\n]*:[ \t]*$"#, options: .regularExpression) { s = String(s[ask.upperBound...]) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Asking

    /// Sessions being asked right now. Codex takes a moment to open one, so a second question can't go by the lock alone.
    private static var asking: Set<String> = []
    private static let lock = NSLock()

    /// `codex exec resume` is the route: it waits for the answer and keeps to the sandbox it's given. `codex queue` only leaves
    /// a message for whenever the session is next opened, with that session's own rights, and never brings an answer back.
    /// Resuming is safe for a session nothing has open. One that's idle but still open in the Codex app or a terminal is
    /// refused by Codex ("already has an active writer"), so a copy of it, `codex exec fork`, answers instead.
    static func arguments(id: String?, out: String, reach: LinkReach, copy: Bool, connections: [String] = [],
                          options: [String] = []) -> [String] {
        let sandbox = reach == .edit ? "workspace-write" : "read-only"
        // `resume` and `fork` have no --sandbox of their own: it goes on `exec`, and again as the setting it stands for.
        var args = ["exec", "--sandbox", sandbox]
        if id != nil { args.append(copy ? "fork" : "resume") }
        args += ["-c", "sandbox_mode=\"\(sandbox)\""]
        if reach == .read { args += handsOff(connections) }
        args += options + ["--skip-git-repo-check", "--json", "-o", out]
        if let id { args.append(id) }
        return args + ["-"]
    }

    /// The sandbox holds commands, not connected tools: those run outside it, and the user may have allowed them for good.
    /// So for a question that may only read, they're all off for that run. A connection can only be turned off by name.
    private static let disabledFeatures = ["apps", "plugins", "browser_use", "computer_use", "shell_snapshot"]
    static func handsOff(_ connections: [String]) -> [String] {
        let encoder = JSONEncoder(); encoder.outputFormatting = .withoutEscapingSlashes
        let names = connections.sorted().compactMap { (try? encoder.encode($0)).map { String(decoding: $0, as: UTF8.self) } }
        var args = ["--ignore-rules", "--disable", "hooks", "-c", "approval_policy=\"never\"", "-c", "notify=[]"]
        if !names.isEmpty {
            args += ["-c", "mcp_servers={" + names.map { $0 + "={enabled=false}" }.joined(separator: ",") + "}"]
        }
        return args + disabledFeatures.flatMap { ["-c", "features.\($0)=false"] }
    }

    /// The connections Codex would use in a folder: the user's own and the project's. Only their names are taken.
    func connections(in folder: String) throws -> [String] {
        try readSetup(in: folder, resuming: nil).connections
    }

    func readSetup(in folder: String, resuming id: String?) throws -> (connections: [String], baseline: TokenUse?) {
        let server = try Server(self)
        defer { server.close() }
        let policy = try server.request("configRequirements/read")["requirements"] as? [String: Any]
        let pinned = policy?["featureRequirements"] as? [String: Bool] ?? [:]
        let modes = policy?["allowedSandboxModes"] as? [String]
        let approvals = policy?["allowedApprovalPolicies"] as? [Any]
        guard !(["hooks"] + Self.disabledFeatures).contains(where: { pinned[$0] == true }),
              modes?.contains("read-only") != false,
              approvals?.contains(where: { $0 as? String == "never" }) != false else {
            throw LinkProblem("Codex's managed settings prevent a read-only question.")
        }
        guard let config = try server.request("config/read", ["cwd": folder])["config"] as? [String: Any] else {
            throw LinkProblem("Codex didn't say which tools are connected, so a read-only question can't be asked safely.")
        }
        let connections = (config["mcp_servers"] as? [String: Any]).map { Array($0.keys) } ?? []
        // exec resume returns lifetime usage. Take the baseline before launching,
        // including the first resume after a restart or a switch to reviewer.
        var baseline: TokenUse?
        if let id, let info = try? thread(id, server), info["id"] as? String == id,
           let path = info["path"] as? String {
            let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            if file.lastPathComponent.hasSuffix("-" + id + ".jsonl"),
               file.path.hasPrefix(home.resolvingSymlinksInPath().path + "/sessions/") {
                baseline = CodexUsage.baseline(file)
            }
        }
        return (connections, baseline)
    }

    func ask(_ s: LinkedSession, _ text: String, files: [String], reach: LinkReach) throws -> LinkAsk {
        guard executable != nil else { throw CodexMissing() }
        guard let now = try find(s.id) else { throw Self.gone }
        let busy = LinkProblem("That Codex session is working right now. Ask again when it's done.")
        if now.busy { throw busy }
        var isFolder: ObjCBool = false
        guard Self.files.fileExists(atPath: now.folder, isDirectory: &isFolder), isFolder.boolValue else {
            throw LinkProblem("That Codex session's folder is gone, so it can't be opened: \(now.folder)")
        }
        let connections = reach == .read ? try connections(in: now.folder) : []
        let ask = LinkAsk(now)
        ask.copied = open(s.id)
        try launch(ask, text, files: files, reach: reach, connections: connections)
        return ask
    }

    func launch(_ ask: LinkAsk, _ text: String, files: [String], reach: LinkReach, connections: [String],
                new: Bool = false, options: [String] = [], opened: ((Execution) -> Void)? = nil) throws {
        guard let executable else { throw CodexMissing() }
        let now = ask.session
        guard Self.lock.withLock({ Self.asking.insert(now.id).inserted }) else {
            throw LinkProblem("That Codex session is working right now. Ask again when it's done.")
        }

        // The question and the answer go through files only this user can read: no length limit, and not in the process list.
        let desk = Self.files.temporaryDirectory.appendingPathComponent("codex-ask-" + UUID().uuidString)
        let tidy = {
            Self.lock.withLock { _ = Self.asking.remove(now.id) }
            try? Self.files.removeItem(at: desk)
        }
        let prompt = desk.appendingPathComponent("question.txt"), out = desk.appendingPathComponent("answer.txt")
        let log = desk.appendingPathComponent("events.jsonl"), err = desk.appendingPathComponent("errors.txt")
        let p = Process()
        do {
            try Self.files.createDirectory(at: desk, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let body = files.isEmpty ? text : text + "\n\nAttached files:\n" + files.map { "- \($0)" }.joined(separator: "\n")
            try Data(body.utf8).write(to: prompt)
            try Data().write(to: log); try Data().write(to: err)
            p.executableURL = executable
            p.arguments = arguments + Self.arguments(id: new ? nil : now.id, out: out.path, reach: reach, copy: ask.copied, connections: connections, options: options)
            p.currentDirectoryURL = URL(fileURLWithPath: now.folder)
            p.environment = environment(["PWD": now.folder])
            p.standardInput = try FileHandle(forReadingFrom: prompt)
            p.standardOutput = try FileHandle(forWritingTo: log)
            p.standardError = try FileHandle(forWritingTo: err)
            p.terminationHandler = { p in
                let read = { (u: URL) in (try? Data(contentsOf: u)) ?? Data() }
                let events = read(log)
                if let opened {
                    let result = Self.execution(events)
                    DispatchQueue.main.async { opened(result) }
                }
                let answer = Self.answer(read(out), log: events, err: read(err), ok: p.terminationStatus == 0 && p.terminationReason == .exit)
                tidy()
                ask.finish(answer)
            }
            try p.run()
        } catch {
            tidy()
            throw LinkProblem("Codex couldn't be started: \(error.localizedDescription)")
        }
        ask.cancel = { [weak ask] in
            guard p.isRunning else { return }
            if opened == nil { ask?.finish(.failure(LinkProblem("The question to Codex was stopped."))) }
            // Interrupted, Codex ends its turn and the commands it started; if it doesn't, it's ended.
            p.interrupt()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }
    }

    /// A single exec invocation owns one turn. Return the final usage snapshot
    /// before LinkAsk delivers the answer, even if the command was interrupted.
    struct Execution {
        var thread: String?
        var turn: String?
        var use: TokenUse?
    }

    static func execution(_ events: Data) -> Execution {
        var result = Execution()
        for line in events.split(separator: 0x0A) {
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "thread.started":
                if let id = event["thread_id"] as? String, UUID(uuidString: id) != nil { result.thread = id }
            case "turn.started", "turn.completed", "turn.failed":
                if let id = event["turn_id"] as? String { result.turn = id }
                if let usage = event["usage"] as? [String: Any], let tokens = CodexUsage.breakdown(usage) {
                    result.use = tokens
                }
            default: break
            }
        }
        return result
    }

    /// The answer is the last message, in its own file. What went wrong is in the events, or else in the error output.
    static func answer(_ out: Data, log: Data, err: Data, ok: Bool) -> Result<String, Error> {
        let text = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if ok { return text.isEmpty ? .failure(LinkProblem("Codex finished without saying anything.")) : .success(text) }
        let said = log.split(separator: 0x0A).reversed().lazy.compactMap { line -> String? in
            guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], ["turn.failed", "error"].contains(d["type"] as? String) else { return nil }
            return ((d["error"] as? [String: Any])?["message"] as? String ?? d["message"] as? String)?.nilIfEmpty
        }.first
        let last = String(decoding: err, as: UTF8.self).split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }.map(String.init)
        guard let why = said ?? last?.replacingOccurrences(of: #"^Error:\s*"#, with: "", options: .regularExpression).nilIfEmpty else {
            return .failure(LinkProblem("Codex couldn't answer and didn't say why."))
        }
        if why.contains("already has an active writer") {
            return .failure(LinkProblem("That Codex session was opened somewhere else just now, so the message didn't go in. Ask again."))
        }
        return .failure(LinkProblem("Codex couldn't answer: " + (why.count > 300 ? why.prefix(299) + "…" : why)))
    }

    private func environment(_ more: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        return env.merging(more) { $1 }
    }

    // MARK: Codex's app server

    /// One `codex app-server`, asked one thing at a time, and ended by `close`. Calls block.
    private final class Server {
        struct Refused: LocalizedError {
            let why: String
            var errorDescription: String? { "Codex couldn't do that: \(why)" }
        }
        private let process = Process(), input = Pipe(), output = Pipe()
        private let patience: TimeInterval
        private var pending = Data(), id = 0

        init(_ source: CodexSessions) throws {
            guard let exe = source.executable else { throw CodexMissing() }
            patience = source.patience
            process.executableURL = exe
            process.arguments = source.arguments + ["app-server"]
            process.currentDirectoryURL = FileManager.default.temporaryDirectory
            process.environment = source.environment()
            process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
            // A tool that quits before reading must not take the app with it.
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            do { try process.run() } catch { throw LinkProblem("Codex couldn't be started: \(error.localizedDescription)") }
            do {
                _ = try request("initialize", ["clientInfo": ["name": "harness", "title": "Harness", "version": "0.1"], "capabilities": ["experimentalApi": true]])
                write(["method": "initialized"])
            } catch { close(); throw error }
        }

        func close() { if process.isRunning { process.terminate() } }

        private func write(_ d: [String: Any]) {
            guard let line = try? JSONSerialization.data(withJSONObject: d) else { return }
            try? input.fileHandleForWriting.write(contentsOf: line + [0x0A])
        }

        func request(_ method: String, _ params: [String: Any]? = nil) throws -> [String: Any] {
            id += 1
            var message: [String: Any] = ["id": id, "method": method]
            message["params"] = params
            write(message)
            // Ending the process is what ends a read that gets no answer.
            let p = process, until = Date().addingTimeInterval(patience)
            let kill = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: kill)
            defer { kill.cancel() }
            var looked = 0       // how much of `pending` has no line end in it: an answer can be megabytes long
            while true {
                while let end = pending[(pending.startIndex + looked)...].firstIndex(of: 0x0A) {
                    let line = Data(pending[..<end])
                    pending = Data(pending[(end + 1)...]); looked = 0
                    guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], d["method"] == nil, d["id"] as? Int == id else { continue }
                    if let no = d["error"] as? [String: Any] { throw Refused(why: no["message"] as? String ?? "no reason given") }
                    return d["result"] as? [String: Any] ?? [:]
                }
                looked = pending.count
                let more = output.fileHandleForReading.availableData
                if more.isEmpty { throw LinkProblem(Date() >= until ? "Codex didn't answer in time." : "Codex closed without answering.") }
                pending.append(more)
            }
        }
    }
}
