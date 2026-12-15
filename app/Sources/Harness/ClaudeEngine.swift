import Foundation

/// What an engine reports while it works. Every provider adapter speaks this.
enum EngineEvent {
    case started(sessionId: String, model: String)
    case activity(String)
    case textBlock          // a new block of reply text begins
    case text(String)
    case tokens(Int)        // rough count of output as it streams
    case usage(Usage)
    case setup(SetupInfo)                 // what the session loaded: tools, connections, memory
    case context(used: Int?, window: Int?) // how full the context window is
    case turnDone(error: String?)
    case exited
    case lostThread             // the saved thread couldn't be resumed; a new one started with a recap
    case turnTokens(TokenUse)   // what the turn used, as the tool reported it
    case approval(Approval)     // the model wants to use a tool and is waiting for an answer
    case approvalCancelled(String)
    case notice(String, warn: Bool, key: String)   // something that happened to the conversation: compaction, retries, limits
    case commands([SlashCommand])         // the / commands and skills this session can run
    case question(Question)               // Claude asks you a multiple-choice question
    case plan(PlanRequest)                // Claude has a plan ready for approval
    case blockStarted(thinking: Bool)     // a new block: thinking, text or a tool call
    case thinking(String)                 // thinking text, when shared
    case step(Step)                       // a tool call, with its full input
    case stepResult(id: String, output: String, failed: Bool, image: Data?)
    case mark(String)                     // the model's place in its thread after this reply
}

/// A tool use waiting for your answer.
struct Approval: Identifiable, Equatable {
    let id: String            // the request id Claude Code sent
    let tool: String
    let summary: String       // the command, or the file it touches
    let input: Data           // the tool input as sent, passed back untouched when allowed
    var title: String {
        switch tool {
        case "Bash": "wants to run a command"
        case "Write": "wants to create a file"
        case "Edit", "MultiEdit", "NotebookEdit": "wants to edit a file"
        case "WebFetch", "WebSearch": "wants to use the web"
        case "Artifact": "wants to publish a page"
        default: "wants to use \(tool)"
        }
    }
}

/// A / command or skill Claude Code has loaded.
struct SlashCommand: Equatable, Hashable {
    var name: String
    var detail: String
    var path: String? = nil      // a Codex skill's SKILL.md, sent along when you use it
}

/// Claude's multiple-choice question (AskUserQuestion), waiting for your answer.
struct Question: Identifiable, Equatable {
    struct Item: Equatable {
        var question: String
        var header: String
        var multi: Bool
        var options: [(label: String, detail: String)]
        var id: String = ""      // Codex answers by question id
        static func == (a: Item, b: Item) -> Bool { a.question == b.question && a.options.map(\.label) == b.options.map(\.label) }
    }
    let id: String
    let items: [Item]
    let input: Data
}

/// Claude's finished plan (ExitPlanMode), waiting for you to approve it or send it back.
struct PlanRequest: Identifiable, Equatable {
    let id: String
    let plan: String
    let input: Data
}

/// How much a model may do without asking. Names follow Codex and Claude;
/// the value is what Claude Code's --permission-mode takes.
enum Access: String, CaseIterable, Codable {
    case ask = "manual", acceptEdits, plan, auto, full = "bypassPermissions"
    var name: String {
        switch self {
        case .ask: "Ask for approval"
        case .acceptEdits: "Accept edits"
        case .plan: "Plan only"
        case .auto: "Auto"
        case .full: "Full access"
        }
    }
    var hint: String {
        switch self {
        case .ask: "Asks before editing files or running commands"
        case .acceptEdits: "Edits files on its own; asks before commands"
        case .plan: "Reads and plans; changes nothing"
        case .auto: "Does safe steps on its own; asks for risky ones"
        case .full: "Never asks. Only for folders you trust"
        }
    }
}

/// How much of the subscription is used, as the tool reports it (0...1).
struct Usage: Codable, Equatable {
    var fiveHour: Double?
    var weekly: Double?
    var fiveHourResets: Date?
    var weeklyResets: Date?
}

/// What a session loaded at start, as Claude Code reports it.
struct SetupInfo: Equatable {
    struct Connection: Equatable { var name: String; var status: String; var id = "" }   // id: the server's full name, for signing in
    var connections: [Connection] = []
    var skills = 0, plugins = 0, agents = 0
    var pluginIds: [String] = []   // "name@source", for turning one off in a chat
    var memoryFolder: URL?
    var version: String?
}

/// Drives Claude Code (`claude -p`) over its streaming JSON protocol.
/// One process per open session; it stays up between turns and is closed after a quiet spell.
final class ClaudeEngine {
    var sessionId: String?
    // Model and access switch live, the way Claude Code does. Thinking level needs a fresh start,
    // which waits for the next message so a reply in progress is never cut off.
    var model: String { didSet { if model != oldValue { control(["subtype": "set_model", "model": model]) } } }
    var effort: String { didSet { if effort != oldValue, process != nil { restartBeforeNextMessage = true } } }
    var access: Access = .ask { didSet { if access != oldValue { control(["subtype": "set_permission_mode", "mode": access.rawValue]) } } }
    var restartBeforeNextMessage = false
    var folder: URL
    var recap: (() -> String)?
    private var resumeAt: String?
    var chatId: UUID?
    /// What Claude sees in this chat; a change takes effect from the next message, in the same conversation.
    var tools = ToolChoice() { didSet { if tools != oldValue, process != nil { restartBeforeNextMessage = true } } }
    static var extraArgs: [String] = []          // test kits only: extra tools to connect
    private var lastMessage: [String: Any]?   // sent again in a new thread if the saved one is gone

    private let onEvents: ([EngineEvent]) -> Void
    private var process: Process?
    private var input: FileHandle?
    private var pending = Data()
    private var idleClose: DispatchWorkItem?
    private let queue = DispatchQueue(label: "claude.read")

    init(sessionId: String?, model: String, effort: String, folder: URL, onEvents: @escaping ([EngineEvent]) -> Void) {
        self.sessionId = sessionId
        self.model = model
        self.effort = effort
        self.folder = folder
        self.onEvents = onEvents
    }

    static let executable: URL? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for path in ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
        where FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        // Fall back to the login shell's PATH.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v claude"]
        let out = Pipe()
        p.standardOutput = out
        try? p.run()
        p.waitUntilExit()
        let path = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }()

    func prewarm() {
        if restartBeforeNextMessage { shutdown(); restartBeforeNextMessage = false }
        guard process?.isRunning != true else { return }
        try? start()
        scheduleIdleClose()
    }

    func send(_ text: String, attachments: [URL] = []) throws {
        idleClose?.cancel()
        if restartBeforeNextMessage { shutdown(); restartBeforeNextMessage = false }
        if process?.isRunning != true { try start() }
        var content: [[String: Any]] = []
        var files: [String] = []
        for url in attachments {
            let type = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"][url.pathExtension.lowercased()]
            if let type, let data = try? Data(contentsOf: url), data.count < 5_000_000 {
                content.append(["type": "image", "source": ["type": "base64", "media_type": type, "data": data.base64EncodedString()]])
            } else {
                files.append(url.path)
            }
        }
        let body = files.isEmpty ? text : text + "\n\nAttached: " + files.map { "@\($0)" }.joined(separator: " ")
        content.append(["type": "text", "text": body])
        if Self.wantsChart(text) { content.append(["type": "text", "text": Self.chartReminder]) }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        lastMessage = sessionId == nil ? nil : message
        try write(message)
    }

    /// Answers a tool request. Allowing passes the input back unchanged.
    func answer(_ a: Approval, allow: Bool, note: String? = nil) {
        let response: [String: Any] = allow
            ? ["behavior": "allow", "updatedInput": (try? JSONSerialization.jsonObject(with: a.input)) ?? [:]]
            : ["behavior": "deny", "message": note.map { "The user said no. Instead: \($0)" } ?? "The user said no."]
        try? write(["type": "control_response", "response": ["subtype": "success", "request_id": a.id, "response": response]])
    }

    /// Harness's browser and terminal, asked over this pipe: the answer goes back as a control response.
    private func toolMessage(_ requestId: String, _ r: [String: Any]) {
        let server = r["server_name"] as? String ?? ""
        let message = r["message"] as? [String: Any] ?? [:]
        let respond: ([String: Any]) -> Void = { [weak self] mcp in
            DispatchQueue.main.async {
                try? self?.write(["type": "control_response", "response": ["subtype": "success", "request_id": requestId, "response": ["mcp_response": mcp]]])
            }
        }
        guard message["id"] != nil else { return respond(["jsonrpc": "2.0", "result": [:] as [String: Any]]) }
        ToolServer.handle(message, session: chatId, kind: server.hasSuffix("browser") ? "browser" : "terminal", reply: respond)
    }

    private func write(_ obj: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: obj)
        line.append(0x0A)
        try input?.write(contentsOf: line)
    }

    /// Stops the current turn the way Claude Code does: an interrupt request, so what was written stays
    /// and the session stays open. If Claude doesn't answer it, fall back to stopping the process.
    func stop() {
        guard let p = process else { return }
        control(["subtype": "interrupt"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.process === p, self.interrupting else { return }
            p.interrupt()
        }
        interrupting = true
    }
    private(set) var interrupting = false

    /// A control request to the running process. Nothing to do when none is running: the next start uses the new values.
    private func control(_ request: [String: Any]) {
        guard process?.isRunning == true else { return }
        try? write(["type": "control_request", "request_id": UUID().uuidString, "request": request])
    }

    /// Your answers to Claude's multiple-choice question: question text → chosen labels.
    func answer(_ q: Question, answers: [String: String]) {
        var input = (try? JSONSerialization.jsonObject(with: q.input) as? [String: Any]) ?? [:]
        input["answers"] = answers
        try? write(["type": "control_response", "response": ["subtype": "success", "request_id": q.id,
                                                             "response": ["behavior": "allow", "updatedInput": input]]])
    }

    /// Approve a plan (and say how much Claude may then do on its own), or send it back with a note.
    func answer(_ plan: PlanRequest, approve: Bool, then mode: Access? = nil, note: String? = nil) {
        let response: [String: Any] = approve
            ? ["behavior": "allow", "updatedInput": (try? JSONSerialization.jsonObject(with: plan.input)) ?? [:]]
            : ["behavior": "deny", "message": note.map { "Keep planning. The user asks: \($0)" } ?? "Keep planning. The user wants changes before you start."]
        try? write(["type": "control_response", "response": ["subtype": "success", "request_id": plan.id, "response": response]])
        if approve, let mode { access = mode }
    }

    func rewind(to mark: String?) {
        shutdown()
        lastMessage = nil
        if mark == nil { sessionId = nil }
        resumeAt = mark
    }

    func shutdown() {
        idleClose?.cancel()
        if process?.isRunning == true { process?.terminate() }
        process = nil
        input = nil
    }

    private func start() throws {
        guard let exe = Self.executable else { throw EngineError.notInstalled }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--include-partial-messages", "--model", model, "--effort", effort,
                    "--permission-mode", access.rawValue, "--permission-prompt-tool", "stdio",
                    "--append-system-prompt", Self.systemNote,
                    // Harness runs schedules and reminders itself (they outlive this process); see scheduleNote.
                    "--disallowedTools", (["CronCreate", "CronDelete", "CronList", "ScheduleWakeup"] + tools.disallowed).joined(separator: ","),
                    // Show Claude's thinking as it goes, summarised, like Claude Code with summaries on.
                    "--thinking-display", "summarized", "--settings", tools.settings]
        if let sessionId {
            args += ["--resume", sessionId]
            // Claude Code's own rewind: a copy of the conversation up to that reply.
            if let at = resumeAt { args += ["--resume-session-at", at, "--fork-session"]; resumeAt = nil }
        }
        args += Self.extraArgs
        if let chatId { args += ToolServer.claudeArgs(for: chatId) }
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(exe.deletingLastPathComponent().path):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            self?.queue.async { self?.consume(chunk) }
        }
        p.terminationHandler = { [weak self] _ in
            stdout.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self, self.process === p else { return }
                self.process = nil
                self.input = nil
                self.onEvents([.exited])
            }
        }
        pending.removeAll()
        try p.run()
        process = p
        input = stdin.fileHandleForWriting
    }

    private func consume(_ chunk: Data) {
        pending.append(chunk)
        var events: [EngineEvent] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<nl]
            pending.removeSubrange(pending.startIndex...nl)
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                if obj["type"] as? String == "control_request", let r = obj["request"] as? [String: Any], r["subtype"] as? String == "mcp_message" {
                    toolMessage(obj["request_id"] as? String ?? "", r)
                    continue
                }
                events += Self.parse(obj)
            }
        }
        guard !events.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Work that answers later (a message to another session, a helper or command in the background)
            // keeps the process up, so its reply can still arrive.
            for case let .step(s) in events where ["SendMessage", "Agent", "Task", "Monitor"].contains(s.tool) || s.detail?.contains("run_in_background") == true {
                self.expectingReplies = true
            }
            // The saved thread is gone: start a new one that has the chat so far, and send the message again.
            if events.contains(where: { if case .lostThread = $0 { return true }; return false }), var message = self.lastMessage {
                self.lastMessage = nil
                self.sessionId = nil
                self.shutdown()
                if let recap = self.recap?(), !recap.isEmpty,
                   var m = message["message"] as? [String: Any], var content = m["content"] as? [[String: Any]] {
                    content.insert(["type": "text", "text": recap], at: 0)
                    m["content"] = content; message["message"] = m
                }
                do { try self.start(); try self.write(message); self.onEvents([.lostThread]) }
                catch { self.onEvents([.turnDone(error: error.localizedDescription)]) }
                return
            }
            if events.contains(where: { if case .turnDone = $0 { return true }; return false }) {
                self.interrupting = false
                self.scheduleIdleClose()
            }
            self.onEvents(events)
        }
    }

    private var expectingReplies = false

    private func scheduleIdleClose() {
        idleClose?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.shutdown() }
        idleClose = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (expectingReplies ? 3600 : 300), execute: work)
    }

    static func parse(_ d: [String: Any]) -> [EngineEvent] {
        switch d["type"] as? String {
        case "system":
            if d["subtype"] as? String == "init", let id = d["session_id"] as? String {
                var info = SetupInfo()
                info.connections = (d["mcp_servers"] as? [[String: Any]] ?? []).compactMap {
                    guard let n = $0["name"] as? String else { return nil }
                    return .init(name: (n.components(separatedBy: ":").last ?? n).replacingOccurrences(of: "claude.ai ", with: ""), status: $0["status"] as? String ?? "", id: n)
                }
                info.skills = (d["skills"] as? [Any])?.count ?? 0
                info.plugins = (d["plugins"] as? [Any])?.count ?? 0
                info.pluginIds = (d["plugins"] as? [[String: Any]] ?? []).compactMap { $0["source"] as? String }.filter { !$0.hasSuffix("@builtin") }
                info.agents = (d["agents"] as? [Any])?.count ?? 0
                info.memoryFolder = ((d["memory_paths"] as? [String: Any])?["auto"] as? String).map { URL(fileURLWithPath: $0) }
                info.version = d["claude_code_version"] as? String
                let names = (d["slash_commands"] as? [String] ?? []).map { SlashCommand(name: $0, detail: "") }
                return [.started(sessionId: id, model: d["model"] as? String ?? ""), .setup(info), .commands(names)]
            }
            switch d["subtype"] as? String {
            case "commands_changed":
                let list = (d["commands"] as? [[String: Any]] ?? []).compactMap { c -> SlashCommand? in
                    guard let n = c["name"] as? String else { return nil }
                    let detail = (c["description"] as? String ?? "").replacingOccurrences(of: #"\s*\((user|project|plugin[^)]*)\)$"#, with: "", options: .regularExpression)
                    return SlashCommand(name: n, detail: detail)
                }
                return [.commands(list)]
            case "compact_boundary":
                return [.notice("Conversation compacted · earlier messages summarised to free up space", warn: false, key: "compact")]
            case "status":
                if d["compact_result"] as? String == "failed" {
                    return [.notice("Couldn’t compact: " + (d["compact_error"] as? String ?? "unknown reason"), warn: true, key: "compact-failed")]
                }
                if d["status"] as? String == "compacting" { return [.activity("Making room in the chat")] }
            case "api_retry":
                let attempt = d["attempt"] as? Int ?? 1, most = d["max_retries"] as? Int ?? 10
                let why = (d["error_status"] as? Int) == 429 ? "Rate limited" : "Claude’s servers are busy"
                return [.notice("\(why) · retrying (\(attempt) of \(most))", warn: true, key: "retry"), .activity("Trying again")]
            default: break
            }
        case "stream_event":
            // Helpers (sub-agents) stream too; only the main reply goes in the chat.
            guard d["parent_tool_use_id"] is NSNull || d["parent_tool_use_id"] == nil,
                  let ev = d["event"] as? [String: Any] else { return [] }
            switch ev["type"] as? String {
            case "message_start":
                // Each model call reports its whole input: that is how full the context is.
                guard let u = (ev["message"] as? [String: Any])?["usage"] as? [String: Any] else { return [] }
                let used = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].reduce(0) { $0 + (u[$1] as? Int ?? 0) }
                return [.context(used: used, window: nil)]
            case "content_block_start":
                let block = ev["content_block"] as? [String: Any]
                switch block?["type"] as? String {
                case "text": return [.activity("Writing the reply"), .blockStarted(thinking: false), .textBlock]
                case "thinking": return [.activity("Working it out"), .blockStarted(thinking: true)]
                case "tool_use": return [.activity(toolLabel(block?["name"] as? String ?? "", nil)), .blockStarted(thinking: false)]
                default: break
                }
            case "content_block_delta":
                guard let delta = ev["delta"] as? [String: Any] else { return [] }
                switch delta["type"] as? String {
                case "text_delta":
                    if let text = delta["text"] as? String { return [.text(text), .tokens(approxTokens(text))] }
                case "thinking_delta":
                    if let t = delta["thinking"] as? String { return [.thinking(t), .tokens(approxTokens(t))] }
                case "input_json_delta":
                    if let t = delta["partial_json"] as? String { return [.tokens(approxTokens(t))] }
                default: break
                }
            default: break
            }
        case "assistant":
            guard d["parent_tool_use_id"] is NSNull || d["parent_tool_use_id"] == nil else { return [] }
            // The last of these in a turn is where a rewind or branch picks up.
            let mark: [EngineEvent] = (d["uuid"] as? String).map { [.mark($0)] } ?? []
            let content = (d["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            var out: [EngineEvent] = []
            for tool in content where tool["type"] as? String == "tool_use" {
                let name = tool["name"] as? String ?? "", input = tool["input"] as? [String: Any] ?? [:]
                out.append(.activity(toolLabel(name, input)))
                if let id = tool["id"] as? String { out.append(.step(Self.step(id: id, name: name, input: input))) }
            }
            return mark + out
        case "user":
            guard d["parent_tool_use_id"] is NSNull || d["parent_tool_use_id"] == nil else { return [] }
            // Something reached Claude on its own (another session's reply, a background task finishing):
            // say what, above the reply it's about to write.
            if let text = (d["message"] as? [String: Any])?["content"] as? String ?? (((d["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) {
                if text.contains("<cross-session-message"), let r = text.range(of: #"from-name="[^"]+""#, options: .regularExpression) {
                    let name = text[r].dropFirst(11).dropLast()
                    return [.notice("Reply from \(name)", warn: false, key: "peer-\(UUID().uuidString)")]
                }
                if text.hasPrefix("<task-notification>") {
                    let summary = text.range(of: #"<summary>[^<]+"#, options: .regularExpression).map { String(text[$0].dropFirst(9)) }
                    return [.notice(summary ?? "A background task finished", warn: false, key: "task-\(UUID().uuidString)")]
                }
            }
            let content = (d["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return content.compactMap { r -> EngineEvent? in
                guard r["type"] as? String == "tool_result", let id = r["tool_use_id"] as? String else { return nil }
                var text = "", image: Data?
                if let s = r["content"] as? String { text = s }
                for part in r["content"] as? [[String: Any]] ?? [] {
                    if let t = part["text"] as? String { text += (text.isEmpty ? "" : "\n") + t }
                    if part["type"] as? String == "image", let b64 = (part["source"] as? [String: Any])?["data"] as? String {
                        image = Data(base64Encoded: b64)
                    }
                }
                return .stepResult(id: id, output: String(text.prefix(6000)), failed: r["is_error"] as? Bool ?? false, image: image)
            }
        case "control_request":
            guard let id = d["request_id"] as? String, let r = d["request"] as? [String: Any],
                  r["subtype"] as? String == "can_use_tool", let tool = r["tool_name"] as? String else { return [] }
            let input = r["input"] as? [String: Any] ?? [:]
            let raw = (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8)
            if tool == "AskUserQuestion" {
                let items = (input["questions"] as? [[String: Any]] ?? []).map { q in
                    Question.Item(question: q["question"] as? String ?? "", header: q["header"] as? String ?? "",
                                  multi: q["multiSelect"] as? Bool ?? false,
                                  options: (q["options"] as? [[String: Any]] ?? []).map { ($0["label"] as? String ?? "", $0["description"] as? String ?? "") })
                }
                return [.question(Question(id: id, items: items, input: raw))]
            }
            if tool == "ExitPlanMode" {
                return [.plan(PlanRequest(id: id, plan: input["plan"] as? String ?? "", input: raw))]
            }
            let summary = tool == "Artifact" ? ((input["title"] ?? input["description"]) as? String ?? "A page, private to you")
                : (input["command"] as? String) ?? (input["file_path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
                ?? (input["url"] as? String) ?? (r["description"] as? String) ?? tool
            return [.approval(Approval(id: id, tool: tool, summary: summary, input: (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8)))]
        case "control_cancel_request":
            if let id = d["request_id"] as? String { return [.approvalCancelled(id)] }
        case "rate_limit_event":
            guard let info = d["rate_limit_info"] as? [String: Any],
                  let windows = info["unifiedWindows"] as? [String: Any] else { return [] }
            let five = windows["five_hour"] as? [String: Any], week = windows["seven_day"] as? [String: Any]
            var warn: [EngineEvent] = []
            if info["status"] as? String == "allowed_warning" {
                for (name, w) in [("5-hour", five), ("weekly", week)] {
                    guard let u = w?["utilization"] as? Double, u >= 0.75, let at = w?["resetsAt"] as? Double else { continue }
                    let reset = Date(timeIntervalSince1970: at).formatted(date: name == "weekly" ? .abbreviated : .omitted, time: .shortened)
                    warn.append(.notice("\(Int(u * 100))% of your \(name) limit used · resets \(reset)", warn: true, key: "limit-\(name)-\(Int(at))"))
                }
            }
            return warn + [.usage(Usage(fiveHour: five?["utilization"] as? Double, weekly: week?["utilization"] as? Double,
                                 fiveHourResets: (five?["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) },
                                 weeklyResets: (week?["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) }))]
        case "result":
            if d["startup_failure_reason"] as? String == "resume_target_not_found" { return [.lostThread] }
            let failed = d["is_error"] as? Bool ?? false
            let window = (d["modelUsage"] as? [String: [String: Any]])?.values.compactMap { $0["contextWindow"] as? Int }.max()
            var spent: [EngineEvent] = []
            if let u = d["usage"] as? [String: Any] {
                let cached = u["cache_read_input_tokens"] as? Int ?? 0
                let read = (u["input_tokens"] as? Int ?? 0) + cached + (u["cache_creation_input_tokens"] as? Int ?? 0)
                spent = [.turnTokens(TokenUse(read: read, cached: cached, written: u["output_tokens"] as? Int ?? 0))]
            }
            // Claude Code's own words when it fails; its error list when it gives no message.
            let why = (d["result"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (d["errors"] as? [Any])?.map { "\($0)" }.joined(separator: " · ").nilIfEmpty
                ?? (d["subtype"] as? String).map { "Claude Code stopped (\($0.replacingOccurrences(of: "_", with: " ")))." }
                ?? "Something went wrong."
            return spent + [.context(used: nil, window: window), .turnDone(error: failed ? why : nil)]
        default: break
        }
        return []
    }

    /// A tool call in plain words, sorted into the few kinds the chat shows differently.
    static func step(id: String, name: String, input: [String: Any]) -> Step {
        let path = input["file_path"] as? String ?? input["notebook_path"] as? String
        let file = path.map { ($0 as NSString).lastPathComponent }
        let lines = { (s: Any?) in (s as? String).map { $0.isEmpty ? 0 : $0.components(separatedBy: "\n").count } ?? 0 }
        var s = Step(id: id, kind: .other, tool: name, title: name)
        switch name {
        case "Read":
            s.kind = .read; s.title = "Read " + (file ?? "a file"); s.detail = path
        case "Grep", "Glob":
            s.kind = .search; s.title = "Searched for " + ((input["pattern"] as? String).map { "“\($0)”" } ?? "files"); s.detail = input["path"] as? String
        case "Bash":
            s.kind = .command; s.detail = input["command"] as? String
            s.title = "Ran " + ((input["description"] as? String).map { $0.prefix(1).lowercased() + $0.dropFirst() } ?? "a command")
        case "Write":
            s.kind = .edit; s.title = "Created " + (file ?? "a file"); s.detail = path; s.added = lines(input["content"]); s.removed = 0
            s.diff = Diff.lines(old: "", new: input["content"] as? String ?? "")
        case "Edit":
            s.kind = .edit; s.title = "Edited " + (file ?? "a file"); s.detail = path
            s.added = lines(input["new_string"]); s.removed = lines(input["old_string"])
            s.diff = Diff.lines(old: input["old_string"] as? String ?? "", new: input["new_string"] as? String ?? "")
        case "MultiEdit":
            s.kind = .edit; s.title = "Edited " + (file ?? "a file"); s.detail = path
            let edits = input["edits"] as? [[String: Any]] ?? []
            s.added = edits.reduce(0) { $0 + lines($1["new_string"]) }; s.removed = edits.reduce(0) { $0 + lines($1["old_string"]) }
            s.diff = edits.map { Diff.lines(old: $0["old_string"] as? String ?? "", new: $0["new_string"] as? String ?? "") }.joined(separator: "\n  …\n")
        case "NotebookEdit":
            s.kind = .edit; s.title = "Edited " + (file ?? "a notebook"); s.detail = path
        case "WebSearch":
            s.kind = .web; s.title = "Searched the web"; s.detail = input["query"] as? String
        case "WebFetch":
            s.kind = .web; let url = input["url"] as? String
            s.title = "Read " + (url.flatMap { URL(string: $0)?.host() }.map { $0.replacingOccurrences(of: "www.", with: "") } ?? "a web page")
            s.detail = url; s.urls = url.map { [$0] }
        case "Task", "Agent":
            s.kind = .helper; s.title = "Asked a helper: " + (input["description"] as? String ?? "a task")
            s.uses = input["subagent_type"] as? String ?? "general-purpose"
        case "Skill":
            let name = input["skill"] as? String ?? ""
            s.kind = .skill; s.uses = name
            s.title = "Used the \(name.components(separatedBy: ":").last ?? name) skill"
        case "TodoWrite":
            s.title = "Updated the task list"
        case "Artifact":
            if let path = input["file_path"] as? String {
                s.kind = .page; s.detail = path
                s.title = (input["title"] as? String) ?? (input["description"] as? String) ?? "A page"
            } else if input["action"] as? String == "open" {
                s.title = "Opened the page"; s.urls = (input["url"] as? String).map { [$0] }
            } else {
                s.title = "Looked up page types"
            }
        case "AskUserQuestion":
            s.kind = .ask; s.title = "Asked you a question"
        case "ExitPlanMode":
            s.kind = .plan; s.title = "Made a plan"; s.output = input["plan"] as? String
        case "EnterPlanMode":
            s.kind = .plan; s.title = "Started planning"
        default:
            if name.hasPrefix("mcp__") {
                let server = name.components(separatedBy: "__").dropFirst().first ?? ""
                let action = name.components(separatedBy: "__").last ?? name
                let browser = server.contains("chrome") || server.contains("Browser") || server.contains("playwright") || server.contains("browser")
                let computer = server.contains("computer")
                s.kind = browser ? .browser : computer ? .computer : .other
                s.title = Self.actionTitle(action, input: input, fallback: server)
            }
        }
        return s
    }

    /// Browser and computer actions, said like a person would: "Clicked Search", "Typed “Accra”".
    static func actionTitle(_ action: String, input: [String: Any], fallback server: String) -> String {
        let a = (input["action"] as? String) ?? action
        let text = input["text"] as? String
        let url = input["url"] as? String
        switch a {
        case "navigate", "open_url", "preview_start": return "Opened " + (url.flatMap { URL(string: $0)?.host() } ?? "a page")
        case "left_click", "click", "app_click", "double_click": return "Clicked" + ((input["action_summary"] as? String).map { ": " + $0 } ?? "")
        case "type", "app_type", "form_input": return "Typed" + (text.map { " “\($0.prefix(40))”" } ?? "")
        case "key", "app_key": return "Pressed " + (text ?? input["combo"] as? String ?? "a key")
        case "screenshot", "app_screenshot": return "Looked at the screen"
        case "scroll", "app_scroll": return "Scrolled"
        case "get_page_text", "read_page", "find": return "Read the page"
        case "press_key": return "Pressed " + (input["key"] as? String ?? "a key")
        case "run_in_terminal": return "Ran `" + ((input["command"] as? String)?.prefix(60) ?? "a command") + "` in the terminal"
        case "read_terminal": return "Read the terminal"
        case "send_keys": return "Sent " + (input["keys"] as? String ?? "keys") + " to the terminal"
        case "list_terminal_tabs": return "Checked the terminal tabs"
        default:
            let words = a.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst() + (server.isEmpty ? "" : " · " + server.replacingOccurrences(of: "claude.ai ", with: ""))
        }
    }

    /// What this app can show, so replies use it. Markdown renders fully; charts come from a small JSON block.
    /// Everything Harness adds to a model's instructions: how this app shows things, how to schedule,
    /// and the user's own instructions from Settings.
    static var systemNote: String {
        var note = displayNote + "\n\n" + scheduleNote
        let mine = (UserDefaults.standard.string(forKey: "instructions") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !mine.isEmpty { note += "\n\nThe user's own instructions, for every chat:\n" + mine }
        return note + "\n\n" + SharedMemory.shared.note
    }

    static let scheduleNote = """
    Schedules and reminders: this app can remind the user or run a task later, even after this chat ends. When the user asks \
    to be reminded, or for something to happen at a time or on a repeat, answer with a schedule block (and a short sentence), \
    not a tool, script, cron job or calendar entry:
    ```schedule
    {"title": "Call the bank", "at": "2026-12-14T15:30", "repeat": "once"}
    ```
    "at" is the first time, local, as YYYY-MM-DDTHH:MM (today is \(Date().formatted(.iso8601.year().month().day())), \
    now \(Date().formatted(date: .omitted, time: .shortened))). "repeat" is once, hourly, daily, weekdays or weekly. \
    For a plain reminder, leave out "prompt". For a task the app should run, add "prompt": the full instruction a fresh chat \
    will get, since it won't see this conversation. The user confirms the block with one click.
    Checking or watching something (new messages, a page, a build, prices) is a check-in: you look again on a timer, here in \
    this chat, with this conversation and your tools, and only speak when there's something new. Offer one instead of saying \
    you can't watch in the background:
    ```schedule
    {"title": "Sam on Discord", "prompt": "Read Sam's new Discord messages and draft a reply for each.", "repeat": "every 15 minutes", "here": true}
    ```
    "repeat" for a check-in is every 15 minutes, every 30 minutes or hourly. Leave out "at"; it starts now.
    """

    static let displayNote = """
    You are running inside a desktop chat app, not a terminal. It renders Markdown: headings, lists, tables, quotes, code blocks with a language, links and local images (![alt](/absolute/path.png)). Prefer a Markdown table over aligned plain text.
    When numbers are easier to understand as a chart, add a fenced code block with the language `chart` holding JSON, and the app draws it:
    ```chart
    {"type": "bar", "title": "Daily budget", "unit": "USD", "x": ["Room", "Food"], "series": [{"name": "Low", "values": [45, 12]}, {"name": "High", "values": [85, 30]}]}
    ```
    type is bar, line or area. Use at most 4 series and keep the numbers in the text or a table too when they matter.
    Charts: the chart block is how the user sees a chart here. Files you write, links, and anything you open in a browser or image viewer don't show in this chat, and earlier attempts in this conversation that used those didn't reach the user either.
    So whenever the user asks for a chart, graph or plot, or says they can't see one, answer with a chart block in this reply: no tools, no files, no ASCII art. This overrides other instructions about publishing pages, scratch folders or opening files for charts. If the data is illustrative rather than real, say so in one line.
    Pages you publish with the Artifact tool do show in this chat, live. Use them for what a chart block can't do (an interactive tool, a dashboard, a designed page), never for a plain chart.
    """

    /// The standing note loses to a long chat that made charts another way, so a message about a chart
    /// carries a short reminder too, the way Claude Code adds its own system reminders.
    static func wantsChart(_ text: String) -> Bool {
        text.range(of: #"chart|graph|plot|visuali[sz]|can.?t see|don.?t see|not showing|doesn.?t show"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    static let chartReminder = """
    <system-reminder>If this reply shows a chart, put it in a ```chart block with this JSON shape: {"type": "bar"|"line"|"area", "title": "…", "unit": "…", "x": ["label", …], "series": [{"name": "…", "values": [number, …]}]}. The user can't see files, links, browsers or image viewers, including earlier attempts in this chat, so don't use tools to make or open a chart.</system-reminder>
    """

    /// About four characters to a token; good enough for a live counter.
    static func approxTokens(_ s: String) -> Int { max(1, (s.utf8.count + 3) / 4) }

    /// Plain words for what a tool call is doing.
    static func toolLabel(_ name: String, _ input: [String: Any]?) -> String {
        let file = (input?["file_path"] as? String).map { ($0 as NSString).lastPathComponent }
        switch name {
        case "Read": return file.map { "Reading \($0)" } ?? "Reading files"
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return file.map { "Editing \($0)" } ?? "Editing files"
        case "Bash": return (input?["description"] as? String).map { "Running: \($0)" } ?? "Running a command"
        case "Grep", "Glob": return "Looking through the project"
        case "WebSearch": return "Searching the web"
        case "WebFetch": return "Reading a web page"
        case "Task", "Agent": return "Handing part of it to a helper"
        case "TodoWrite": return "Updating the task list"
        default: return name.isEmpty ? "On it" : "Using \(name)"
        }
    }
}

enum EngineError: LocalizedError {
    case notInstalled
    var errorDescription: String? { "Claude Code isn't installed. Install it, sign in once in Terminal, then try again." }
}

/// A short title for a new session, written by the fastest model once the first reply is in,
/// the way Claude and ChatGPT name chats. One small call, no tools, nothing saved.
enum Titler {
    static func make(question: String, answer: String, folder: URL, done: @escaping (String?) -> Void) {
        guard let exe = ClaudeEngine.executable else { return done(nil) }
        DispatchQueue.global(qos: .utility).async {
            let prompt = """
            Write a title of 2 to 5 words for this chat. Plain words, sentence case, no quotes, no full stop. Reply with the title only.

            User: \(question.prefix(800))
            Assistant: \(answer.prefix(800))
            """
            let p = Process()
            p.executableURL = exe
            p.arguments = ["-p", prompt, "--model", "haiku", "--tools", "", "--strict-mcp-config", "--no-session-persistence"]
            p.currentDirectoryURL = folder
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return DispatchQueue.main.async { done(nil) } }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = clean(raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
            DispatchQueue.main.async { done(p.terminationStatus == 0 && !title.isEmpty && title.count <= 60 ? title : nil) }
        }
    }
}

extension Titler {
    /// "Where we are" for a chat: one or two sentences, and up to five things done. One small call, no tools.
    static func summary(of transcript: String, folder: URL, done: @escaping ((String, [String])?) -> Void) {
        guard let exe = ClaudeEngine.executable else { return done(nil) }
        DispatchQueue.global(qos: .utility).async {
            let prompt = """
            Here is a chat between a user and AI models. Reply with JSON only, no code fence:
            {"now": "<one or two short sentences: what the chat is working on, what was found or decided, what's next>",
             "done": ["<up to 5 short past-tense steps actually completed, oldest first, 3-8 words each>"]}
            Plain words, no names of files unless they matter. If nothing is done yet, "done" is [].

            \(transcript)
            """
            let p = Process()
            p.executableURL = exe
            p.arguments = ["-p", prompt, "--model", "haiku", "--tools", "", "--strict-mcp-config", "--no-session-persistence"]
            p.currentDirectoryURL = folder
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return DispatchQueue.main.async { done(nil) } }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            var raw = String(data: data, encoding: .utf8) ?? ""
            if let a = raw.firstIndex(of: "{"), let b = raw.lastIndex(of: "}") { raw = String(raw[a...b]) }
            let d = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
            let now = (d?["now"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let steps = (d?["done"] as? [String] ?? []).prefix(5).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            DispatchQueue.main.async { done(now.isEmpty ? nil : (now, Array(steps))) }
        }
    }

    /// "Folder title: Budget overview" or "Title: …" → "Budget overview": a label the model put before the title.
    static func clean(_ s: String) -> String {
        var t = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'.#* ").union(.whitespaces))
        if let r = t.range(of: #"^[A-Za-z ]{0,20}\btitle\s*:\s*"#, options: [.regularExpression, .caseInsensitive]) { t.removeSubrange(r) }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: "\"'.#* ").union(.whitespaces))
    }
}

/// A line diff for showing an edit: removed lines "-", added "+", unchanged " ".
/// Longest-common-subsequence on lines; big inputs fall back to all-removed then all-added.
enum Diff {
    static func lines(old: String, new: String, cap: Int = 400) -> String {
        let a = old.isEmpty ? [] : old.components(separatedBy: "\n"), b = new.isEmpty ? [] : new.components(separatedBy: "\n")
        guard a.count * b.count <= 160_000 else {
            return (a.prefix(cap).map { "-" + $0 } + b.prefix(cap).map { "+" + $0 }).joined(separator: "\n")
        }
        var t = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                t[i][j] = a[i] == b[j] ? t[i + 1][j + 1] + 1 : max(t[i + 1][j], t[i][j + 1])
            }
        }
        var out: [String] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] { out.append(" " + a[i]); i += 1; j += 1 }
            // Removed lines come before the lines that replace them, as in any diff.
            else if i < a.count, j == b.count || t[i + 1][j] >= t[i][j + 1] { out.append("-" + a[i]); i += 1 }
            else { out.append("+" + b[j]); j += 1 }
        }
        return out.prefix(cap).joined(separator: "\n")
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
