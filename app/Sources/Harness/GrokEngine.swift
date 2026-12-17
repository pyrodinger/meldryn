import Foundation

/// Drives Grok through `grok agent stdio`: the Agent Client Protocol (JSON-RPC over stdio) that Grok
/// Build offers to editors and apps. One process per open session; resumed by session id.
final class GrokEngine: ProviderEngine {
    var sessionId: String? { didSet { briefing.named(sessionId, was: oldValue) } }
    let briefing = Briefing()
    // Model and thinking switch live, the way Grok's own picker does.
    var model: String { didSet { if model != oldValue { setOption("model", model) } } }
    var effort: String { didSet { if effort != oldValue { setOption("reasoning_effort", Self.effortId(effort)) } } }
    var access: Access = .ask { didSet { if access != oldValue { applyAccess() } } }
    var folder: URL
    var recap: (() -> String)?
    var readOnly = false
    var chatId: UUID?
    private var mcp: [[String: Any]] { readOnly ? [] : Self.extraMCP + (chatId.map { ToolServer.grokServers(for: $0) } ?? []) }
    static var extraMCP: [[String: Any]] = []    // test kits only: extra tools to connect
    private var lost = false     // the saved session was gone; the next message brings the chat so far

    /// Grok Build can't take a session back to an earlier reply, so the new one gets the chat so far in words.
    func rewind(to mark: String?) {
        shutdown()
        sessionId = nil
        lost = mark != nil
    }

    private let onEvents: ([EngineEvent]) -> Void
    private var process: Process?
    private var input: FileHandle?
    private var pending = Data()
    private let queue = DispatchQueue(label: "grok.read")
    private var nextId = 1
    private var replies: [Int: ([String: Any]) -> Void] = [:]
    private var waiting: [() -> Void] = []
    private var ready = false
    private var idleClose: DispatchWorkItem?
    private var loading = false                  // a resumed session replays its history: not shown again
    private var steps: [String: Step] = [:]      // tool calls in this turn, by id
    private var window: Int?                     // the model's context window
    private var setup = SetupInfo()
    private var questions: [String: Question] = [:]

    init(sessionId: String?, model: String, effort: String, folder: URL, onEvents: @escaping ([EngineEvent]) -> Void) {
        self.sessionId = sessionId
        self.model = model
        self.effort = effort
        self.folder = folder
        self.onEvents = onEvents
    }

    static let debug = ProcessInfo.processInfo.environment["GROK_DEBUG"] != nil

    /// The real home folder (not a sandboxed or test one): Grok Build installs and signs in there.
    static let home: String = getpwuid(getuid()).flatMap { String(validatingUTF8: $0.pointee.pw_dir) } ?? NSHomeDirectory()

    nonisolated(unsafe) static var executable: URL? = {
        let home = GrokEngine.home
        for path in ["\(home)/.local/bin/grok", "\(home)/.grok/bin/grok", "/opt/homebrew/bin/grok", "/usr/local/bin/grok"]
        where FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        return nil
    }()

    /// Grok's thinking levels go to Extra High; Harness's "max" maps onto it.
    static func effortId(_ e: String) -> String { ["max": "xhigh", "ultra": "xhigh"][e] ?? e }

    // MARK: Talking to Grok

    func prewarm() {
        guard process?.isRunning != true else { return }
        try? start()
        scheduleIdleClose()
    }

    func send(_ text: String, attachments: [URL] = []) throws { try send(text, attachments: attachments, again: false) }

    private func send(_ text: String, attachments: [URL], again: Bool) throws {
        idleClose?.cancel()
        if process?.isRunning != true { try start() }
        var blocks: [[String: Any]] = []
        var files: [String] = []
        for url in attachments {
            let ext = url.pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "gif", "webp"].contains(ext), let data = try? Data(contentsOf: url) {
                blocks.append(["type": "image", "mimeType": ext == "jpg" ? "image/jpeg" : "image/\(ext)", "data": data.base64EncodedString()])
            } else { files.append(url.path) }
        }
        let body = files.isEmpty ? text : text + "\n\nAttached files:\n" + files.map { "- \($0)" }.joined(separator: "\n")
        blocks.insert(["type": "text", "text": body], at: 0)
        whenReady { [self] in
            guard let sid = sessionId else { return }
            var blocks = blocks
            if lost, let recap = recap?(), !recap.isEmpty {
                lost = false
                blocks.insert(["type": "text", "text": recap], at: 0)
            }
            if let news = briefing.news(for: sid) { blocks.append(["type": "text", "text": news]) }
            if ClaudeEngine.wantsTime(text) { blocks.append(["type": "text", "text": ClaudeEngine.timeNote]) }
            if ClaudeEngine.wantsPicture(text) { blocks.append(["type": "text", "text": ClaudeEngine.pictureReminder]) }
            onEvents([.activity("Working it out")])
            steps = [:]
            // The reply to session/prompt is the end of the turn.
            request("session/prompt", ["sessionId": sid, "prompt": blocks], failed: { [weak self] err in
                guard let self else { return }
                let why = Self.reason(err)
                // It no longer has this thread: a new one, with the chat so far, answers instead of an error.
                if !again, why?.contains("unknown session id") == true {
                    self.sessionId = nil; self.lost = true; self.ready = false
                    self.onEvents([.lostThread])
                    self.open()
                    do { try self.send(text, attachments: attachments, again: true) } catch { self.onEvents([.turnDone(error: error.localizedDescription)]) }
                    return
                }
                self.onEvents([.turnDone(error: why ?? "Grok couldn't answer")])
            }) { [weak self] r in
                guard let self else { return }
                self.scheduleIdleClose()
                let reason = r["stopReason"] as? String ?? "end_turn"
                if let m = r["_meta"] as? [String: Any], let read = m["inputTokens"] as? Int {
                    self.onEvents([.turnTokens(TokenUse(read: read, cached: m["cachedReadTokens"] as? Int, written: m["outputTokens"] as? Int ?? 0, thought: m["reasoningTokens"] as? Int))])
                }
                self.onEvents([.turnDone(error: ["refusal": "Grok declined to answer this one.", "max_tokens": "The reply hit Grok's length limit."][reason])])
            }
        }
    }

    /// Stop the way Grok's editors do: cancel the turn, keep the session.
    func stop() {
        guard let sid = sessionId else { process?.interrupt(); return }
        write(["method": "session/cancel", "params": ["sessionId": sid]])
    }

    func shutdown() {
        idleClose?.cancel()
        process?.terminate()
        process = nil
        input = nil
        ready = false
        waiting = []
        replies = [:]
    }

    func answer(_ a: Approval, allow: Bool, note: String? = nil) {
        respond(a.id, ["outcome": ["outcome": "selected", "optionId": allow ? "allow-once" : "reject-once"]])
        // A note goes in as the next message; Grok queues it behind the turn in progress.
        if let note, !allow, let sid = sessionId {
            request("session/prompt", ["sessionId": sid, "prompt": [["type": "text", "text": note]]])
        }
    }

    /// Allowing for the rest of the session uses Grok's own "allow always" choice.
    func allowForSession(_ a: Approval) {
        respond(a.id, ["outcome": ["outcome": "selected", "optionId": a.input.isEmpty ? "allow-once" : String(decoding: a.input, as: UTF8.self)]])
    }

    func answer(_ q: Question, answers: [String: String]) {
        let picked = answers.filter { !$0.value.isEmpty }
        respond(q.id, picked.isEmpty ? ["outcome": "skip_interview"] : ["outcome": "accepted", "answers": picked])
    }

    func answer(_ plan: PlanRequest, approve: Bool, then mode: Access?, note: String?) {
        respond(plan.id, ["outcome": approve ? "approved" : "rejected"])
        if approve, let mode { access = mode }
        if !approve, let note, let sid = sessionId {
            request("session/prompt", ["sessionId": sid, "prompt": [["type": "text", "text": note]]])
        }
    }

    private func setOption(_ id: String, _ value: String) {
        guard ready, let sid = sessionId else { return }
        request("session/set_config_option", ["sessionId": sid, "configId": id, "value": ["value": value]])
    }

    /// Harness's access levels onto Grok's modes: Ask, Accept edits, Plan, Auto and Always-approve.
    private func applyAccess() {
        guard !readOnly, ready, let sid = sessionId else { return }
        let mode: String = switch access {
        case .ask: "default"
        case .acceptEdits: "acceptEdits"
        case .plan: "plan"
        case .auto: "auto"
        case .full: "bypassPermissions"
        }
        request("session/set_mode", ["sessionId": sid, "modeId": mode])
    }

    // MARK: Process

    private var catalogGeneration = 0

    private func start() throws {
        catalogGeneration = ModelPreferences.generation(.grok)
        guard let exe = Self.executable else { throw GrokMissing() }
        let p = Process()
        p.executableURL = exe
        p.arguments = (readOnly ? GrokSessions.readOptions : []) + ["agent", "stdio"]
        p.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(Self.home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        outPipe.fileHandleForReading.follow { [weak self] data in self?.queue.async { self?.consume(data) } }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self, self.process === proc else { return }
                self.process = nil
                self.ready = false; self.loading = false
                self.waiting = []; self.replies = [:]   // a message you stopped isn't sent with the next one
                self.onEvents([.exited])
            }
        }
        pending.removeAll()
        try p.run()
        process = p
        input = inPipe.fileHandleForWriting
        request("initialize", ["protocolVersion": 1, "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
                               "clientInfo": ["name": "harness", "version": "0.1"]]) { [weak self] _ in self?.open() }
    }

    /// Opens the saved session, or a new one. A resumed session replays its history first; that is skipped.
    private func open() {
        let meta: [String: Any] = ["rules": ClaudeEngine.systemNote, "yoloMode": access == .full, "autoMode": access == .auto]
        let opened: ([String: Any]) -> Void = { [weak self] r in
            guard let self else { return }
            self.loading = false
            self.briefing.opening(new: self.sessionId == nil || self.lost)
            if let id = r["sessionId"] as? String { self.sessionId = id }
            self.readModels(r["models"] as? [String: Any])
            self.ready = true
            self.onEvents([.started(sessionId: self.sessionId ?? "", model: self.model)])
            self.setOption("model", self.model)
            self.setOption("reasoning_effort", Self.effortId(self.effort))
            if self.access != .ask { self.applyAccess() }
            let held = self.waiting
            self.waiting = []
            held.forEach { $0() }
        }
        let fresh = { [weak self] in
            guard let self else { return }
            self.request("session/new", ["cwd": self.folder.path, "mcpServers": self.mcp, "_meta": meta], failed: { [weak self] err in
                self?.shutdown()   // the next message starts it again, instead of waiting for a session that never opened
                self?.onEvents([.turnDone(error: Self.reason(err) ?? "Grok couldn't start")])
            }, opened)
        }
        if let id = sessionId {
            loading = true
            request("session/load", ["sessionId": id, "cwd": folder.path, "mcpServers": mcp, "_meta": meta], failed: { [weak self] _ in
                self?.loading = false
                self?.lost = true
                self?.onEvents([.lostThread])
                fresh()   // the saved session is gone: start a new one that gets the chat so far
            }) { r in var r = r; r["sessionId"] = id; opened(r) }
        } else {
            fresh()
        }
    }

    /// Grok's models and their thinking levels, kept for the model menu.
    private func readModels(_ m: [String: Any]?) {
        guard let available = m?["availableModels"] as? [[String: Any]] else { return }
        let list = available.map { x -> [String] in
            let meta = x["_meta"] as? [String: Any]
            if x["modelId"] as? String == model { window = meta?["totalContextTokens"] as? Int }
            let efforts = (meta?["reasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            return [x["modelId"] as? String ?? "", x["name"] as? String ?? "", x["description"] as? String ?? "", efforts.joined(separator: ",")]
        }
        ModelPreferences.update(list, for: .grok, generation: catalogGeneration)
    }

    private func whenReady(_ f: @escaping () -> Void) { if ready { f() } else { waiting.append(f) } }

    private func write(_ obj: [String: Any]) {
        var obj = obj
        obj["jsonrpc"] = "2.0"
        guard var line = try? JSONSerialization.data(withJSONObject: obj) else { return }
        line.append(0x0A)
        if Self.debug { FileHandle.standardError.write("→ ".data(using: .utf8)! + line) }
        try? input?.write(contentsOf: line)
    }

    /// Grok says "Internal error" on the outside and the real reason inside.
    static func reason(_ err: [String: Any]) -> String? {
        let inside = (err["data"] as? [String: Any])?["message"] as? String ?? err["data"] as? String
        return (inside?.nilIfEmpty ?? err["message"] as? String).map { $0 == "Internal error" ? "Grok had a problem and didn't say what. Try again." : $0 }
    }

    private func request(_ method: String, _ params: [String: Any], failed: (([String: Any]) -> Void)? = nil,
                         _ done: (([String: Any]) -> Void)? = nil) {
        let id = nextId
        nextId += 1
        replies[id] = { r in
            if let err = r["error"] as? [String: Any] { failed?(err) } else { done?(r["result"] as? [String: Any] ?? [:]) }
        }
        write(["id": id, "method": method, "params": params])
    }

    private func respond(_ id: String, _ result: [String: Any]) {
        write(["id": Int(id).map { $0 as Any } ?? id, "result": result])
    }

    private func scheduleIdleClose() {
        idleClose?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.shutdown() }
        idleClose = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 600, execute: w)
    }

    private func consume(_ data: Data) {
        pending.append(data)
        while let nl = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<nl]
            pending.removeSubrange(pending.startIndex...nl)
            if Self.debug { FileHandle.standardError.write("← ".data(using: .utf8)! + line.prefix(400) + Data([0x0A])) }
            guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            DispatchQueue.main.async { [weak self] in self?.handle(d) }
        }
    }

    // MARK: Grok → events

    private func handle(_ d: [String: Any]) {
        let method = d["method"] as? String
        let params = d["params"] as? [String: Any] ?? [:]
        if method == nil, let id = d["id"] as? Int {
            replies.removeValue(forKey: id)?(d)
            return
        }
        guard let method else { return }
        if let id = d["id"] {
            onEvents(serverRequest("\(id)", method, params))
            return
        }
        let events = notification(method, params)
        if !events.isEmpty { onEvents(events) }
    }

    private func serverRequest(_ id: String, _ method: String, _ p: [String: Any]) -> [EngineEvent] {
        switch method {
        case "session/request_permission":
            let call = p["toolCall"] as? [String: Any] ?? [:]
            var raw = call["rawInput"] as? [String: Any] ?? [:]
            let kind = call["kind"] as? String ?? ""
            var tool = kind == "execute" ? "Bash" : kind == "edit" ? ((raw["variant"] as? String) == "Write" ? "Write" : "Edit")
                : kind == "fetch" ? "WebFetch" : (call["title"] as? String ?? "a tool")
            if let real = raw["tool_name"] as? String { tool = real; raw = raw["tool_input"] as? [String: Any] ?? [:] }   // through use_tool
            var summary = raw["command"] as? String ?? (raw["file_path"] as? String).map { ($0 as NSString).lastPathComponent }
                ?? (call["title"] as? String ?? "")
            // A connection's tool ("server__tool"): said like Claude's, "Clicked: OK", "Looked at the screen".
            if tool.contains("__"), let action = tool.components(separatedBy: "__").last {
                summary = SessionTools.letter(action, raw) ?? ClaudeEngine.actionTitle(action, input: raw, fallback: tool.components(separatedBy: "__").first ?? "")
            }
            // The "allow for this session" option, kept so that choice can be sent back as Grok named it.
            let always = (p["options"] as? [[String: Any]] ?? []).first { $0["kind"] as? String == "allow_always" }?["optionId"] as? String
            return [.approval(Approval(id: id, tool: tool, summary: summary, input: Data((always ?? "").utf8),
                                       action: kind == "execute" || kind == "edit" ? RuleAction.make(tool, raw, folder: folder) : nil))]
        case "_x.ai/ask_user_question", "x.ai/ask_user_question":
            let items = (p["questions"] as? [[String: Any]] ?? []).map { q in
                Question.Item(question: q["question"] as? String ?? "", header: q["header"] as? String ?? "", multi: q["multiSelect"] as? Bool ?? false,
                              options: (q["options"] as? [[String: Any]] ?? []).map { ($0["label"] as? String ?? "", $0["description"] as? String ?? "") })
            }
            return [.question(Question(id: id, items: items, input: Data()))]
        case "_x.ai/exit_plan_mode", "x.ai/exit_plan_mode":
            return [.plan(PlanRequest(id: id, plan: p["planContent"] as? String ?? "", input: Data()))]
        default:
            write(["id": Int(id).map { $0 as Any } ?? id, "error": ["code": -32601, "message": "Not supported by this client"]])
            return []
        }
    }

    private func notification(_ method: String, _ p: [String: Any]) -> [EngineEvent] {
        switch method {
        case "session/update":
            guard !loading, let u = p["update"] as? [String: Any] else { return [] }
            return update(u)
        case "_x.ai/session_notification":
            guard let u = p["update"] as? [String: Any] else { return [] }
            switch u["sessionUpdate"] as? String {
            case "response_completed":
                // How full the context is: what the last model call read.
                let use = u["usage"] as? [String: Any] ?? [:]
                let used = (use["input_tokens"] as? Int ?? 0) + (use["cache_read_input_tokens"] as? Int ?? 0)
                return used > 0 ? [.context(used: used, window: window)] : []
            case "auto_compact_started", "compaction_started":
                return [.notice("Compacting · earlier messages summarised to free up space", warn: false, key: "compact")]
            default: return []
            }
        case "_x.ai/mcp/server_status":
            guard let name = p["name"] as? String else { return [] }
            setup.connections.removeAll { $0.name == name }
            let status = (p["status"] as? String ?? "").lowercased()
            setup.connections.append(.init(name: name, status: status == "ready" ? "connected" : status))
            return [.setup(setup)]
        default:
            return []
        }
    }

    private func update(_ u: [String: Any]) -> [EngineEvent] {
        switch u["sessionUpdate"] as? String {
        case "agent_message_chunk":
            let t = (u["content"] as? [String: Any])?["text"] as? String ?? ""
            return t.isEmpty ? [] : [.text(t), .tokens(max(1, t.count / 4))]
        case "agent_thought_chunk":
            let t = (u["content"] as? [String: Any])?["text"] as? String ?? ""
            return t.isEmpty ? [] : [.thinking(t)]
        case "tool_call":
            guard let id = u["toolCallId"] as? String else { return [] }
            let s = step(id: id, u)
            steps[id] = s
            return [.step(s), .activity(s.title)]
        case "tool_call_update":
            guard let id = u["toolCallId"] as? String else { return [] }
            var s = steps[id] ?? step(id: id, u)
            let fresh = step(id: id, u.merging(["title": u["title"] ?? s.title]) { a, _ in a })
            if u["title"] != nil || u["content"] != nil { s.title = fresh.title; s.detail = fresh.detail ?? s.detail; s.diff = fresh.diff ?? s.diff
                s.added = fresh.added ?? s.added; s.removed = fresh.removed ?? s.removed; if fresh.kind != .other { s.kind = fresh.kind } }
            steps[id] = s
            let status = u["status"] as? String
            guard status == "completed" || status == "failed" else { return [.step(s)] }
            return [.step(s), .stepResult(id: id, output: String(Self.output(u).prefix(6000)), failed: status == "failed", image: Self.image(u))]
        case "plan":
            let entries = (u["entries"] as? [[String: Any]] ?? []).compactMap { $0["content"] as? String }
            var s = Step(id: "plan-\(UUID().uuidString)", kind: .plan, tool: "plan", title: "Updated the plan")
            s.detail = entries.map { "• \($0)" }.joined(separator: "\n")
            s.done = true
            return [.step(s)]
        case "available_commands_update":
            let list = (u["availableCommands"] as? [[String: Any]] ?? []).compactMap { c -> SlashCommand? in
                guard let name = c["name"] as? String else { return nil }
                return SlashCommand(name: name, detail: c["description"] as? String ?? "")
            }
            setup.skills = list.count
            return [.commands(list), .setup(setup)]
        default:
            return []
        }
    }

    /// One tool call as a step: named by what it does, with the diff when it edits.
    private func step(id: String, _ u: [String: Any]) -> Step {
        var raw = u["rawInput"] as? [String: Any] ?? [:]
        let toolMeta = (u["_meta"] as? [String: Any])?["x.ai/tool"] as? [String: Any]
        var name = toolMeta?["name"] as? String ?? (u["title"] as? String ?? "tool")
        // A connection's tool runs through Grok's use_tool: name the tool itself, with its own input.
        if name == "use_tool", let real = raw["tool_name"] as? String {
            name = real
            raw = raw["tool_input"] as? [String: Any] ?? [:]
        }
        let kind = u["kind"] as? String ?? toolMeta?["kind"] as? String ?? ""
        let path = raw["file_path"] as? String ?? raw["path"] as? String
        let file = path.map { ($0 as NSString).lastPathComponent }
        var s = Step(id: id, kind: .other, tool: name, title: u["title"] as? String ?? name)
        switch kind {
        case "read":
            s.kind = .read; s.title = file.map { "Read \($0)" } ?? "Read a file"; s.detail = path
        case "edit", "write", "delete", "move":
            s.kind = .edit; s.detail = path
            let diffs = (u["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "diff" }
            if let d = diffs.first {
                let old = d["oldText"] as? String ?? "", new = d["newText"] as? String ?? ""
                let diff = Diff.lines(old: old, new: new)   // already "+"/"-"/" " lines joined
                s.diff = diff
                let lines = diff.components(separatedBy: "\n")
                s.added = lines.filter { $0.hasPrefix("+") }.count
                s.removed = lines.filter { $0.hasPrefix("-") }.count
                s.title = (old.isEmpty ? "Created " : "Edited ") + (file ?? "a file")
            } else {
                s.title = (name == "write" ? "Created " : "Edited ") + (file ?? "a file")
            }
        case "execute":
            s.kind = .command
            let cmd = raw["command"] as? String ?? ""
            s.title = (raw["description"] as? String).map { "Ran: \($0)" } ?? (cmd.isEmpty ? "Ran a command" : "Ran \(cmd.prefix(60))")
            s.detail = cmd
        case "search":
            s.kind = .search; s.title = (raw["pattern"] as? String ?? raw["query"] as? String).map { "Searched for \($0)" } ?? "Searched the project"
        case "fetch":
            s.kind = .web; s.title = (raw["url"] as? String).map { "Read \($0)" } ?? (raw["query"] as? String).map { "Searched the web for \($0)" } ?? "Used the web"
        case "think":
            s.kind = .plan; s.title = u["title"] as? String ?? "Planned"
        default:
            if name.contains("task") || name.contains("subagent") { s.kind = .helper; s.title = "Started a helper" }
            // A connection's tool: Grok names it "server__tool"; read it the way Claude's "mcp__server__tool" is.
            else if name.hasPrefix("mcp") || name.contains("__") { s = ClaudeEngine.step(id: id, name: name.hasPrefix("mcp__") ? name : "mcp__" + name, input: raw) }
        }
        return s
    }

    /// A picture a tool sent back (a screenshot): in the update's content, or in a tool's raw result.
    private static func image(_ u: [String: Any]) -> Data? {
        var parts = (u["content"] as? [[String: Any]] ?? []).compactMap { $0["content"] as? [String: Any] }
        parts += ((u["rawOutput"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
        if let d = parts.first(where: { $0["type"] as? String == "image" }).flatMap({ $0["data"] as? String }).flatMap({ Data(base64Encoded: $0) }) { return d }
        // A connection's tool result comes back as text, the picture in it as a data: URL.
        guard let text = ((u["rawOutput"] as? [String: Any])?["output"] as? [String: Any])?["OkayOutput"] as? String,
              let r = text.range(of: #"data:image/[a-z]+;base64,[A-Za-z0-9+/=]+"#, options: .regularExpression) else { return nil }
        return text[r].components(separatedBy: "base64,").last.flatMap { Data(base64Encoded: $0) }
    }

    private static func output(_ u: [String: Any]) -> String {
        if let raw = u["rawOutput"] as? [String: Any] {
            if let s = raw["output_for_prompt"] as? String { return s }
            if let file = raw["FileContent"] as? [String: Any], let c = file["content"] as? String { return c }
            if let msg = raw["message"] as? String { return msg }
        }
        // A picture inside the text is shown as the picture, not as pages of letters.
        return (u["content"] as? [[String: Any]] ?? []).compactMap { ($0["content"] as? [String: Any])?["text"] as? String }.joined(separator: "\n")
            .replacingOccurrences(of: #"data:image/[a-z]+;base64,[A-Za-z0-9+/=]+"#, with: "", options: .regularExpression)
    }
}

struct GrokMissing: LocalizedError {
    var errorDescription: String? { "Grok Build isn't installed. Install it, sign in once with `grok login`, then try again." }
}
