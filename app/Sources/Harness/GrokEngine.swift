import Foundation

/// Drives Grok through `grok agent stdio`: the Agent Client Protocol (JSON-RPC over stdio) that Grok
/// Build offers to editors and apps. One process per open session; resumed by session id.
final class GrokEngine: ProviderEngine {
    var sessionId: String? { didSet { briefing.named(sessionId, was: oldValue) } }
    static let desktopNote = """
    Honor scope, format, read-only and no tools. Use named workspace paths directly. Reuse fresh reads unless tools require otherwise. Batch safe independent reads, expand as needed, wait over polling. Keep detail, checks, approvals and safeguards.
    """ + "\n" + Told.formats
    let briefing = Briefing(app: GrokEngine.desktopNote)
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
    private var usage: GrokStreamUsage?
    private var nextId = 1
    private var replies: [Int: ([String: Any]) -> Void] = [:]
    private var waiting: [() -> Void] = []
    private var ready = false
    private var idleClose: DispatchWorkItem?
    private var opened: Access = .ask            // what the running session was opened with: see Access.grokFlags
    private var reopen = false                   // the access changed mid-turn; applied before the next message
    private var lowered = false                  // that turn was stopped because its access was lowered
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
        guard process?.isRunning != true else {
            if idleClose?.isCancelled == false { scheduleIdleClose() }   // you're back: don't close while you type
            return
        }
        try? start()
        scheduleIdleClose()
    }

    func send(_ text: String, attachments: [URL] = []) throws { try send(text, attachments: attachments, again: false) }

    private func send(_ text: String, attachments: [URL], again: Bool) throws {
        idleClose?.cancel()
        if reopen { shutdown() }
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
            var extra = 0
            if lost {
                lost = false
                if let recap = recap?(), !recap.isEmpty {
                    extra += recap.utf8.count
                    blocks.insert(["type": "text", "text": recap], at: 0)
                }
            }
            let reminder = ClaudeEngine.reminder(for: text, includeChart: false)
            for note in [briefing.news(for: sid), reminder].compactMap({ $0 }) {
                extra += note.utf8.count
                blocks.append(["type": "text", "text": note])
            }
            onEvents([.activity("Working it out")])
            steps = [:]
            // The reply to session/prompt is the end of the turn.
            usage = GrokStreamUsage()
            onEvents(briefing.submitted(extra: extra))
            request("session/prompt", ["sessionId": sid, "prompt": blocks], failed: { [weak self] err in
                guard let self else { return }
                self.recordUsage(err)
                let why = Self.reason(err)
                // It no longer has this thread: a new one, with the chat so far, answers instead of an error.
                if !again, why?.contains("unknown session id") == true {
                    self.sessionId = nil; self.lost = true; self.ready = false
                    self.onEvents([.lostThread])
                    self.open()
                    do { try self.send(text, attachments: attachments, again: true) } catch { self.onEvents([.turnDone(error: error.localizedDescription)]) }
                    return
                }
                let stopped = self.closeIfAccessChanged()
                self.onEvents([.turnDone(error: stopped ?? why ?? "Grok couldn't answer")])
            }) { [weak self] r in
                guard let self else { return }
                self.scheduleIdleClose()
                let reason = r["stopReason"] as? String ?? "end_turn"
                self.recordUsage(r)
                if let stopped = self.closeIfAccessChanged() { return self.onEvents([.turnDone(error: stopped)]) }
                self.onEvents([.turnDone(error: ["refusal": "Grok declined to answer this one.", "max_tokens": "The reply hit Grok's length limit."][reason])])
            }
        }
    }

    private func recordUsage(_ result: [String: Any] = [:]) {
        let final = usage?.finish(result)
        usage = nil
        if let final { onEvents([.turnTokens(final)]) }
    }

    /// Stop the way Grok's editors do: cancel the turn, keep the session.
    func stop() {
        guard ready, let sid = sessionId else {
            shutdown()
            onEvents([.exited])
            return
        }
        usage?.cancelled = true
        write(["method": "session/cancel", "params": ["sessionId": sid]])
    }

    func shutdown() {
        briefing.sessionToolsReady = false
        idleClose?.cancel()
        process?.terminate()
        process = nil
        input = nil
        ready = false
        loading = false
        reopen = false
        lowered = false
        notes = 0
        usage = nil
        waiting = []
        replies = [:]
    }

    func answer(_ a: Approval, allow: Bool, note: String? = nil) {
        respond(a.id, ["outcome": ["outcome": "selected", "optionId": allow ? "allow-once" : "reject-once"]])
        // A note goes in as the next message; Grok queues it behind the turn in progress.
        if let note, !allow, let sid = sessionId {
            sendNote(note, to: sid)
        }
    }

    /// Its reply isn't one the chat started, but it is still work a change of access mustn't cut off unseen.
    private func sendNote(_ note: String, to sid: String) {
        notes += 1
        let over: ([String: Any]) -> Void = { [weak self] _ in
            guard let self else { return }
            self.notes -= 1
            guard self.notes == 0, self.usage == nil, let stopped = self.closeIfAccessChanged() else { return }
            self.onEvents([.turnDone(error: stopped)])
        }
        request("session/prompt", ["sessionId": sid, "prompt": [["type": "text", "text": note]]], failed: over, over)
    }
    private var notes = 0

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
            sendNote(note, to: sid)
        }
    }

    private func setOption(_ id: String, _ value: String) {
        guard ready, let sid = sessionId else { return }
        request("session/set_config_option", ["sessionId": sid, "configId": id, "value": value])
    }

    /// Grok takes only Plan and its default mode live. Full and Auto are fixed when a session opens, and lowering
    /// them with set_mode is accepted but ignored, so those changes reopen the same session.
    private func applyAccess() {
        guard !readOnly, process?.isRunning == true else { return }
        if access.grokFlags == opened.grokFlags {
            reopen = false
            return setMode()
        }
        guard usage != nil || notes > 0 else {
            let held = waiting
            shutdown()
            guard !held.isEmpty else { return }
            waiting = held
            do { try start() } catch {
                waiting = []
                onEvents([.turnDone(error: error.localizedDescription)])
            }
            return
        }
        // A higher level can wait for the next message. A lower one can't: this turn would keep acting without asking.
        reopen = true
        setMode()
        if opened == .full || (opened == .auto && access != .full) {
            lowered = true
            stop()
            // It must not go on with the higher access if it never answers the cancel.
            let p = process
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, self.process === p, self.lowered else { return }
                self.recordUsage()
                self.shutdown()
                self.onEvents([.turnDone(error: Self.accessStop)])
            }
        }
    }

    private func setMode() {
        guard ready, let sid = sessionId else { return }
        request("session/set_mode", ["sessionId": sid, "modeId": access == .plan ? "plan" : "default"])
    }

    private static let accessStop = "Stopped so Grok's new access applies. Send a message to carry on."

    /// The turn is over: close a session whose access no longer matches. The next message reopens it.
    private func closeIfAccessChanged() -> String? {
        // A higher level can wait for a note it's still answering.
        guard lowered || reopen && notes == 0 else { return nil }
        let stopped = lowered
        lowered = false
        if reopen { shutdown() }
        return stopped ? Self.accessStop : nil
    }

    // MARK: Process

    private var catalogGeneration = 0

    private func start() throws {
        briefing.sessionToolsReady = false
        catalogGeneration = ModelPreferences.generation(.grok)
        guard let exe = Self.executable else { throw GrokMissing() }
        let p = Process()
        p.executableURL = exe
        p.arguments = (readOnly ? GrokSessions.readOptions : []) + ["agent", "stdio"]
        p.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment
        // A shell-launched app can inherit the launcher's directory. Keep tools
        // resolving relative paths in the same workspace as the ACP session.
        env["PWD"] = folder.path
        env["PATH"] = "\(Self.home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        ProviderOutput().follow(outPipe, process: p) { [weak self, weak p] rows, ended in
            DispatchQueue.main.async {
                guard let self, let p else { return }
                for row in rows {
                    guard self.process === p else { return }
                    self.handle(row)
                }
                guard ended, self.process === p else { return }
                self.process = nil
                self.input = nil
                self.ready = false; self.loading = false
                self.waiting = []; self.replies = [:]
                self.recordUsage()
                self.onEvents([.exited])
            }
        }
        try p.run()
        process = p
        input = inPipe.fileHandleForWriting
        request("initialize", ["protocolVersion": 1, "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
                               "clientInfo": ["name": "harness", "version": "0.1"]]) { [weak self] _ in self?.open() }
    }

    /// Opens the saved session, or a new one. A resumed session replays its history first; that is skipped.
    private func open() {
        // ACP keeps the original system prompt on load. Only fresh sessions
        // consume rules. On resume, Briefing.news delivers changed sections.
        opened = access
        let resuming = sessionId != nil
        let meta: [String: Any] = access.grokFlags
        let opened: ([String: Any]) -> Void = { [weak self] r in
            guard let self else { return }
            self.loading = false
            self.briefing.opening(new: self.sessionId == nil || self.lost)
            if let id = r["sessionId"] as? String { self.sessionId = id }
            self.readModels(r["models"] as? [String: Any])
            self.ready = true
            self.onEvents([.started(sessionId: self.sessionId ?? "", model: self.model)])
            // A model switch can rewrite the system prompt. Retain the exact
            // active model only when the server confirms it unambiguously.
            let modelMatches = Self.confirmed("model", self.model, in: r)
            if !modelMatches { self.setOption("model", self.model) }
            let effort = Self.effortId(self.effort)
            if !modelMatches || !Self.confirmed("reasoning_effort", effort, in: r) {
                self.setOption("reasoning_effort", effort)
            }
            // A saved session keeps Plan when it reopens, so leaving Plan has to be said too.
            if resuming || self.access == .plan { self.setMode() }
            let held = self.waiting
            self.waiting = []
            held.forEach { $0() }
        }
        let fresh = { [weak self] (opened: @escaping ([String: Any]) -> Void) in
            guard let self else { return }
            // Select the right agent before it builds its initial context.
            // Older servers can ignore these hints and use the setters above.
            var meta = meta
            meta["rules"] = self.briefing.launchNote()
            meta["modelId"] = self.model
            meta["reasoningEffort"] = Self.effortId(self.effort)
            self.request("session/new", ["cwd": self.folder.path, "mcpServers": self.mcp, "_meta": meta], failed: { [weak self] err in
                self?.shutdown()   // the next message starts it again, instead of waiting for a session that never opened
                self?.onEvents([.turnDone(error: Self.reason(err) ?? "Grok couldn't start")])
            }, opened)
        }
        if let id = sessionId {
            loading = true
            request("session/load", ["sessionId": id, "cwd": folder.path, "mcpServers": mcp, "_meta": meta], failed: { [weak self] _ in
                self?.loading = false
                // The saved session is gone: start a new one that gets the chat so far. If that can't start
                // either, the trouble is elsewhere, and the saved one is still there once it's fixed.
                fresh { r in
                    self?.lost = true
                    self?.onEvents([.lostThread])
                    opened(r)
                }
            }) { r in var r = r; r["sessionId"] = id; opened(r) }
        } else {
            fresh(opened)
        }
    }

    static func confirmed(_ key: String, _ value: String, in session: [String: Any]) -> Bool {
        var matched = false
        if key == "model", let current = (session["models"] as? [String: Any])?["currentModelId"] as? String {
            guard current == value else { return false }
            matched = true
        }
        let options = session["configOptions"] as? [[String: Any]] ?? []
        for option in options where option["id"] as? String == key {
            guard option["currentValue"] as? String == value else { return false }
            matched = true
        }
        return matched && !value.isEmpty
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
        guard var line = try? JSONSerialization.data(withJSONObject: obj, options: .sortedKeys) else { return }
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
            if kind != "execute", kind != "edit", let real = raw["tool_name"] as? String { tool = real; raw = raw["tool_input"] as? [String: Any] ?? [:] }   // through use_tool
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
        if let id = p["sessionId"] as? String, id != sessionId { return [] }
        switch method {
        case "session/update":
            guard !loading, let u = p["update"] as? [String: Any] else { return [] }
            return update(u)
        case "_x.ai/session_notification":
            guard !loading, let u = p["update"] as? [String: Any] else { return [] }
            switch u["sessionUpdate"] as? String {
            case "response_completed":
                // How full the context is: what the last model call read.
                usage?.observe(u)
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
            return [.step(s), .stepResult(id: id, output: Step.kept(Self.output(u)), failed: status == "failed", image: Self.image(u))]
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

/// Grok 1.0.112 reports each inference in response_completed. After tools,
/// session/prompt repeats only the last call. Other versions may provide a sum.
struct GrokStreamUsage {
    private var calls: [TokenUse] = []
    private var indices: [String: Int] = [:]
    private var lastWasUnkeyed = false
    private var ambiguous = false
    var cancelled = false

    mutating func observe(_ update: [String: Any]) {
        guard let raw = update["usage"] as? [String: Any], raw["input_tokens"] is Int || raw["output_tokens"] is Int else { return }
        var use = TokenUse(claude: raw)
        use.thought = raw["reasoning_tokens"] as? Int
        if let id = (update["responseId"] ?? update["response_id"] ?? update["id"]) as? String, !id.isEmpty {
            if let index = indices[id] {
                calls[index] = use
                return
            }
            indices[id] = calls.count
            lastWasUnkeyed = false
        } else {
            // Identical adjacent counters without an ID could be a replay.
            if lastWasUnkeyed && calls.last == use {
                ambiguous = true
                return
            }
            lastWasUnkeyed = true
        }
        calls.append(use)
    }

    func finish(_ result: [String: Any]) -> TokenUse? {
        let interrupted = cancelled || result["stopReason"] as? String == "cancelled"
        // The turn's own total. It includes helpers, whose calls come under another session.
        let seen = calls.reduce(TokenUse(), +)
        if let raw = (result["_meta"] as? [String: Any])?["usage"] as? [String: Any],
           (raw["modelCalls"] as? Int ?? 0) >= max(1, calls.count),
           let read = raw["inputTokens"] as? Int, let output = raw["outputTokens"] as? Int,
           read + output > 0, read >= seen.read, output >= seen.written {
            return TokenUse(read: read, cached: raw["cachedReadTokens"] as? Int, written: output,
                            made: raw["cacheCreationTokens"] as? Int ?? seen.made,
                            thought: raw["reasoningTokens"] as? Int, partial: interrupted ? true : nil)
        }
        if let raw = result["_meta"] as? [String: Any],
           let last = calls.last, last.total > 0,
           raw["inputTokens"] as? Int == last.read, raw["outputTokens"] as? Int == last.written {
            let tail = TokenUse(read: last.read, cached: last.reportedCache ?? (raw["cachedReadTokens"] as? Int),
                                written: last.written, made: last.made,
                                thought: raw["reasoningTokens"] as? Int ?? last.thought,
                                partial: interrupted || ambiguous ? true : nil)
            return calls.dropLast().reduce(tail, +)
        }
        var measured = calls.reduce(TokenUse(), +)
        if let raw = result["_meta"] as? [String: Any],
           let read = raw["inputTokens"] as? Int, let output = raw["outputTokens"] as? Int {
            if read >= measured.read, output >= measured.written, read + output > 0 || !interrupted {
                return TokenUse(read: read, cached: raw["cachedReadTokens"] as? Int, written: output,
                                thought: raw["reasoningTokens"] as? Int, partial: interrupted ? true : nil)
            }
        }
        guard measured.total > 0 else { return nil }
        measured.partial = true
        return measured
    }
}

private extension Access {
    var grokFlags: [String: Bool] { ["yoloMode": self == .full, "autoMode": self == .auto] }
}
