import Foundation

/// What every model's engine can do. Claude runs through Claude Code, GPT through Codex's app server;
/// both report the same EngineEvents, so the chat treats them alike.
protocol ModelEngine: AnyObject {
    var sessionId: String? { get set }
    var model: String { get set }
    var effort: String { get set }
    var access: Access { get set }
    var folder: URL { get set }
    func send(_ text: String, attachments: [URL]) throws
    /// The chat so far, for a new thread when the saved one can't be resumed.
    var recap: (() -> String)? { get set }
    /// Unique to this engine, so parked teammates cannot borrow the current speaker's tools.
    var chatId: UUID? { get set }
    func stop()
    func shutdown()
    /// A message for the reply in progress, read while it works. `heard`: true once the model has it,
    /// false when the reply ended first and it has to be sent the usual way.
    var canSteer: Bool { get }
    func steer(_ text: String, attachments: [URL], heard: @escaping (Bool) -> Void)
    func answer(_ a: Approval, allow: Bool, note: String?)
    func answer(_ q: Question, answers: [String: String])
    func answer(_ plan: PlanRequest, approve: Bool, then mode: Access?, note: String?)
    /// Start the tool now, before the message, so the first reply comes as fast as later ones.
    func prewarm()
    /// Takes the thread back to just after the reply marked `mark`, as a copy, for an edit or a branch.
    /// nil starts a new thread. The next message starts from there.
    func rewind(to mark: String?)
}

extension ModelEngine {
    var canSteer: Bool { false }
    func steer(_ text: String, attachments: [URL], heard: @escaping (Bool) -> Void) { heard(false) }
    func answer(_ a: Approval, allow: Bool) { answer(a, allow: allow, note: nil) }
}

protocol ProviderEngine: ModelEngine {
    var readOnly: Bool { get set }
}

extension ClaudeEngine: ProviderEngine {}

/// One turn can contain several progress messages followed by an answer. A
/// retry can also replay a partial message. Keep the visible text until there
/// are actual replacement words, even when the retry fails or is stopped.
private struct CodexReply {
    private var id: String?
    private var text = ""
    private var previous = ""
    private var closed = Set<String>()
    private var identified = false
    var retrying = false

    mutating func start(_ next: String?, identified nextIdentified: Bool) -> [EngineEvent] {
        if let next, closed.contains(next) { return [] }
        if let next, next == id, !retrying { return [] }
        // Older streams omit both phase and delta item IDs. A second start
        // before completion was their only indication of a retry.
        let restart = retrying || (!identified && !nextIdentified)
        if let id, id != next { closed.insert(id) }
        if !restart { previous = "" }
        else if previous.isEmpty { previous = text }
        id = next
        identified = nextIdentified
        text = ""
        retrying = false
        return [.blockStarted(thinking: false), .activity("Writing the reply")]
    }

    mutating func append(_ delta: String, item: String?) -> [EngineEvent] {
        guard !delta.isEmpty else { return [] }
        var result: [EngineEvent] = []
        if let item {
            guard !closed.contains(item) else { return [] }
            if id != nil && item != id { result = start(item, identified: true) }
            id = item
            identified = true
        }
        let first = text.isEmpty
        text += delta
        let tokens = EngineEvent.tokens(max(1, delta.count / 4))
        if !previous.isEmpty {
            if previous.hasPrefix(text) { return result + [tokens] }
            defer { previous = "" }
            if text.hasPrefix(previous) {
                return result + [.text(String(text.dropFirst(previous.count))), tokens]
            }
            return result + [.dropText(previous), .textBlock, .text(text), tokens]
        }
        if first { result.append(.textBlock) }
        return result + [.text(delta), tokens]
    }

    mutating func complete(_ item: String?, full: String?) -> [EngineEvent] {
        if let item, closed.contains(item) || (id != nil && item != id) { return [] }
        var result: [EngineEvent] = []
        // A completion can be the only text event, or supply the last delta.
        // Never resend the prefix already saved ahead of a mid-turn message.
        if let full, full.hasPrefix(text) {
            let suffix = String(full.dropFirst(text.count))
            result = append(suffix, item: item)
        }
        if let done = item ?? id { closed.insert(done) }
        id = nil
        text = ""
        previous = ""
        identified = false
        retrying = false
        return result
    }
}

/// Drives GPT through `codex app-server`: Codex's own JSON-RPC protocol over stdio, the one its desktop app uses.
/// One process per open session; a thread per conversation, resumed by id.
final class CodexEngine: ProviderEngine {
    var sessionId: String? {
        didSet {
            if sessionId != oldValue {
                usage.opened(new: oldValue == nil || lost)
                reply = CodexReply()
            }
            briefing.named(sessionId, was: oldValue)
        }
    }
    // Codex can await multiple native tools within a single model call. Keep the
    // decision with the model so each tool retains its own checks and approvals.
    static let desktopNote = """
    Honor scope, format, read-only and no tools. Reuse results, batch safe reads, expand as needed, wait over polling. For known authorized edits prefer one exec if supported: await apply_patch, only on success await exec_command to verify. Split at decisions or approval. Preserve checks and safeguards. Use Git checks only in known worktrees, otherwise verify files directly.
    """ + "\n" + Told.formats
    let briefing = Briefing(app: CodexEngine.desktopNote)

    static func reminders(_ text: String) -> [String] {
        let request = ClaudeEngine.currentRequest(text)
        return [ClaudeEngine.imageGuidance(request).map { "<system-reminder>\($0)</system-reminder>" },
                ClaudeEngine.wantsTime(request) ? ClaudeEngine.timeNote : nil].compactMap { $0 }
    }
    var model: String            // sent with each turn, so a change applies to the next message
    var effort: String
    var access: Access = .ask    // sent with each turn too
    var folder: URL
    var recap: (() -> String)?
    var chatId: UUID?
    var readOnly = false
    private var reading: LinkAsk?
    /// Compacting an open thread keeps the launch note. A read-only run is given none.
    var keepsNote: Bool { !readOnly && reading == nil }
    private var execUsage: (thread: String, total: TokenUse)?
    static var extraArgs: [String] = []          // test kits only: extra tools to connect
    private var lost = false     // the saved thread was gone; the next message brings the chat so far
    private var resumeAt: String?

    func rewind(to mark: String?) {
        shutdown()
        briefing.rewound(sessionId)
        if mark == nil { sessionId = nil }
        resumeAt = mark
    }

    private let onEvents: ([EngineEvent]) -> Void
    private var process: Process?
    private var input: FileHandle?
    private var nextId = 1
    private var replies: [Int: ([String: Any]) -> Void] = [:]   // request id → what to do with the result
    private var turnId: String?
    private var waiting: [() -> Void] = []                      // sends held until the thread is ready
    private var ready = false
    private var idleClose: DispatchWorkItem?
    private var interrupting = false
    private var edits: [String: Step] = [:]                     // file-change items, for their approvals
    private var toolAsks: Set<String> = []
    private var usage = CodexUsage()
    private var reply = CodexReply()

    init(sessionId: String?, model: String, effort: String, folder: URL, onEvents: @escaping ([EngineEvent]) -> Void) {
        self.sessionId = sessionId
        self.model = model
        self.effort = effort
        self.folder = folder
        self.onEvents = onEvents
    }

    static let debug = ProcessInfo.processInfo.environment["CODEX_DEBUG"] != nil

    nonisolated(unsafe) static var executable: URL? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for path in ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", "\(home)/.local/bin/codex", "\(home)/.codex/bin/codex"]
        where FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v codex"]
        let out = Pipe()
        p.standardOutput = out
        try? p.run()
        p.waitUntilExit()
        let path = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }()

    // MARK: Talking to Codex

    /// GPT's own setup, as Codex loads it: skills (for the / menu), plugins and MCP connections.
    private var skills: [String: SlashCommand] = [:]
    private var afterFirstTurn: (() -> Void)?

    // Codex may have a different home from the application (e.g. isolated profiles).
    var pluginCount: () -> Int = { CodexEngine.enabledPlugins() }
    static func enabledPlugins(home: URL? = nil) -> Int {
        let configured = ProcessInfo.processInfo.environment["CODEX_HOME"]?.nilIfEmpty
        let root = home ?? configured.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let file = root.appendingPathComponent("config.toml")
        guard let toml = try? String(contentsOf: file, encoding: .utf8) else { return 0 }
        var active = false, count = 0
        for raw in toml.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                active = line.hasPrefix("[plugins.")
                if active { count += 1 }
            } else if active, line.firstMatch(of: #/^enabled\s*=\s*false\s*(?:#.*)?$/#) != nil {
                count -= 1
                active = false
            }
        }
        return count
    }
    private func loadHarness() {
        loadSkills()
        loadSetup()
    }

    private var skillRevision = 0
    private func loadSkills(refresh: Bool = false) {
        skillRevision += 1
        let revision = skillRevision
        request("skills/list", ["cwds": [folder.path], "forceReload": refresh]) { [weak self] r in
            guard let self, self.skillRevision == revision else { return }
            let all = (r["data"] as? [[String: Any]] ?? []).flatMap { $0["skills"] as? [[String: Any]] ?? [] }
            let list = all.filter { $0["enabled"] as? Bool ?? true }.compactMap { s -> SlashCommand? in
                guard let name = s["name"] as? String else { return nil }
                let iface = s["interface"] as? [String: Any]
                let detail = iface?["shortDescription"] as? String ?? s["shortDescription"] as? String ?? s["description"] as? String ?? ""
                return SlashCommand(name: name, detail: detail.components(separatedBy: "\n").first ?? detail, path: s["path"] as? String)
            }
            self.skills = Dictionary(list.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            self.info.skills = list.count
            self.onEvents([.commands(list.sorted { $0.name < $1.name }), .setup(self.info)])
            if refresh { self.pluginsLoaded() }
        }
    }
    private var info = SetupInfo()

    private func loadSetup() {
        // Plugins come from Codex's settings file: asking the app server (plugin/list) fetches the remote
        // catalogue and holds up the first reply for minutes.
        info.plugins = pluginCount()
        onEvents([.setup(info)])
        // Connections are asked for once the first reply is in, so they never hold it up either.
        afterFirstTurn = { [weak self] in
            self?.request("mcpServerStatus/list", [:]) { [weak self] r in
                guard let self else { return }
                self.info.connections = (r["data"] as? [[String: Any]] ?? []).compactMap { m in
                    guard let name = m["name"] as? String else { return nil }
                    let runtime = m["runtimeStatus"]
                    let state = (runtime as? String) ?? ((runtime as? [String: Any])?["status"] as? String) ?? ((runtime as? [String: Any])?.keys.first) ?? "connected"
                    let auth = (m["authStatus"] as? String ?? "").lowercased()
                    return SetupInfo.Connection(name: name, status: auth.contains("notlogged") || auth.contains("unauth") ? "needs-auth" : state.lowercased())
                }
                // The apps linked to your ChatGPT account (Gmail, GitHub, Drive…) are GPT's connections too.
                let withApps = { [weak self] (names: [String]) in
                    guard let self else { return }
                    var all = self.info
                    all.connections += names.filter { n in !all.connections.contains { $0.name == n } }.map { .init(name: $0, status: "connected") }
                    self.onEvents([.setup(all)])
                }
                withApps(Self.linkedApps)
                Self.refreshLinkedApps { withApps($0) }
            }
        }
    }

    /// ChatGPT apps you've linked, as last read. Reading them takes Codex ~40s (it fetches the whole
    /// catalogue), so it runs in a separate, short-lived app server and the result is kept.
    static var linkedApps: [String] { UserDefaults.standard.stringArray(forKey: "gptApps") ?? [] }
    private static var refreshing = false


    /// Your plan's limits, from Codex: "account/rateLimits/updated" and "account/rateLimits/read" carry the same shape.
    static func limitEvents(_ p: [String: Any]) -> [EngineEvent] {
        guard let r = p["rateLimits"] as? [String: Any] else { return [] }
        // Which limit it is comes from its length, not its place: some plans only have the weekly one, and it comes first.
        let all = ["primary", "secondary"].compactMap { r[$0] as? [String: Any] }
        func long(_ w: [String: Any]) -> Bool? { (w["windowDurationMins"] as? Double).map { $0 > 1440 } }
        let five = all.first { long($0) == false } ?? (r["primary"] as? [String: Any]).flatMap { long($0) == nil ? $0 : nil }
        let week = all.first { long($0) == true } ?? (r["secondary"] as? [String: Any]).flatMap { long($0) == nil ? $0 : nil }
        func pct(_ w: [String: Any]?) -> Double? { (w?["usedPercent"] as? Double).map { $0 / 100 } }
        func at(_ w: [String: Any]?) -> Date? { (w?["resetsAt"] as? Double).map(Date.init(timeIntervalSince1970:)) }
        var out: [EngineEvent] = [.usage(Usage(fiveHour: pct(five), weekly: pct(week), fiveHourResets: at(five), weeklyResets: at(week)))]
        for (name, w) in [("5-hour", five), ("weekly", week)] {
            guard let notice = UsageNotice(.openai, window: name, used: pct(w), resetsAt: at(w)) else { continue }
            out.append(.usageNotice(notice))
        }
        return out
    }

    static func refreshLinkedApps(_ done: @escaping ([String]) -> Void) {
        let last = UserDefaults.standard.object(forKey: "gptAppsRead") as? Date ?? .distantPast
        guard !refreshing, Date().timeIntervalSince(last) > 600, let exe = executable else { return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async {
            defer { refreshing = false }
            let p = Process()
            p.executableURL = exe
            p.arguments = ["app-server"]
            let inPipe = Pipe(), outPipe = Pipe()
            p.standardInput = inPipe; p.standardOutput = outPipe; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            let w = inPipe.fileHandleForWriting
            for line in [#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"harness","version":"0.1"}}}"#,
                         #"{"method":"initialized"}"#, #"{"id":2,"method":"app/list","params":{}}"#] {
                try? w.write(contentsOf: Data((line + "\n").utf8))
            }
            let kill = DispatchWorkItem { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: kill)
            var buf = Data()
            let r = outPipe.fileHandleForReading
            var names: [String]?
            while names == nil {
                let chunk = r.availableData
                if chunk.isEmpty { break }
                buf.append(chunk)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf[buf.startIndex..<nl]
                    buf.removeSubrange(buf.startIndex...nl)
                    guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], d["id"] as? Int == 2 else { continue }
                    let apps = (d["result"] as? [String: Any])?["data"] as? [[String: Any]] ?? []
                    names = apps.filter { $0["isAccessible"] as? Bool == true && $0["isEnabled"] as? Bool != false }
                        .compactMap { $0["name"] as? String }
                }
            }
            kill.cancel()
            p.terminate()
            guard let names else { return }
            UserDefaults.standard.set(names, forKey: "gptApps")
            UserDefaults.standard.set(Date(), forKey: "gptAppsRead")
            DispatchQueue.main.async { done(names) }
        }
    }

    func prewarm() {
        guard process?.isRunning != true else {
            if idleClose?.isCancelled == false { scheduleIdleClose() }   // you're back: don't close while you type
            return
        }
        guard !readOnly else { return }
        try? start()
        scheduleIdleClose()
    }

    private static func items(_ text: String, _ attachments: [URL]) -> [[String: Any]] {
        var items: [[String: Any]] = [], files: [String] = []
        for url in attachments {
            if ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(url.pathExtension.lowercased()) {
                items.append(["type": "localImage", "path": url.path])
            } else { files.append(url.path) }
        }
        let body = files.isEmpty ? text : text + "\n\nAttached files:\n" + files.map { "- \($0)" }.joined(separator: "\n")
        return [["type": "text", "text": body, "text_elements": [Any]()]] + items
    }


    var canSteer: Bool { turnId != nil && sessionId != nil && !interrupting }
    /// Codex takes typing mid-turn as guidance for that turn (turn/steer).
    func steer(_ text: String, attachments: [URL], heard: @escaping (Bool) -> Void) {
        guard canSteer, let thread = sessionId, let turn = turnId else { return heard(false) }
        request("turn/steer", ["threadId": thread, "expectedTurnId": turn, "input": Self.items(text, attachments)],
                failed: { _ in heard(false) }) { _ in heard(true) }
    }

    func send(_ text: String, attachments: [URL] = []) throws {
        idleClose?.cancel()
        if readOnly { return try read(text, attachments) }
        execUsage = nil
        if process?.isRunning != true { try start() }
        whenReady { [self] in
            guard let thread = sessionId else { return }
            // Codex compacts by request, not by a message.
            if text.trimmingCharacters(in: .whitespaces) == "/compact" {
                request("thread/compact/start", ["threadId": thread], failed: rejected) { [weak self] _ in
                    self?.onEvents([.notice("Conversation compacted · earlier messages summarised to free up space", warn: false, key: "compact"), .turnDone(error: nil)])
                }
                return
            }
            var items: [[String: Any]] = []
            // "/skill rest": the skill goes in as a skill, the way Codex's own app sends it.
            var text = text
            if text.hasPrefix("/"), let name = text.dropFirst().split(separator: " ", maxSplits: 1).first.map(String.init),
               let skill = skills[name], let path = skill.path {
                items.append(["type": "skill", "name": name, "path": path])
                text = String(text.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces)
                if text.isEmpty { text = "Use the \(name) skill." }
            }
            items = Self.items(text, attachments) + items
            var extra = 0
            if lost {
                lost = false
                if let recap = recap?(), !recap.isEmpty {
                    extra += recap.utf8.count
                    items.insert(["type": "text", "text": recap, "text_elements": []], at: 0)
                }
            }
            for note in [briefing.news(for: thread)].compactMap({ $0 }) + Self.reminders(text) {
                extra += note.utf8.count
                items.append(["type": "text", "text": note, "text_elements": []])
            }
            var params: [String: Any] = ["threadId": thread, "input": items, "model": model, "effort": effort,
                                         "summary": "auto", "cwd": folder.path]
            params.merge(policy) { $1 }
            onEvents(briefing.submitted(extra: extra))
            request("turn/start", params, failed: rejected) { [weak self] r in
                guard let self, let id = (r["turn"] as? [String: Any])?["id"] as? String,
                      !self.usage.completed(id) else { return }
                self.turnId = id
            }
        }
    }

    // Only exec supports --ignore-rules. A reviewer must not inherit allowed commands from an app server.
    private func read(_ text: String, _ files: [URL]) throws {
        guard reading == nil else { throw LinkProblem("Codex is already answering.") }
        if process != nil { shutdown() }
        let source = CodexSessions()
        let thread = resumeAt == nil ? sessionId : nil
        if let thread, UUID(uuidString: thread) == nil { throw LinkProblem("That Codex thread ID is invalid.") }
        let ask = LinkAsk(LinkedSession(app: .openai, id: thread ?? UUID().uuidString, title: "", folder: folder.path, updated: Date()))
        reading = ask
        let prompt = [resumeAt == nil ? nil : recap?(), briefing.news(for: thread), text]
            .compactMap { $0 }.joined(separator: "\n\n")
        let options = ["--model", model, "-c", "model_reasoning_effort=\"\(effort)\""]
        ask.whenDone { [weak self, weak ask] in
            guard let self, let ask, self.reading === ask, let result = ask.result else { return }
            self.reading = nil
            switch result {
            case .success(let reply): self.onEvents([.text(reply), .turnDone(error: nil)])
            case .failure(let error): self.onEvents([.turnDone(error: error.localizedDescription)])
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let setup = Result { try source.readSetup(in: ask.session.folder, resuming: thread) }
            DispatchQueue.main.async { [weak self, ask] in
                guard let self, self.reading === ask else { return }
                do {
                    let (servers, baseline) = try setup.get()
                    self.onEvents(self.briefing.submitted(extra: prompt.utf8.count - text.utf8.count))
                    try source.launch(ask, prompt, files: files.map(\.path), reach: .read, connections: servers,
                                      new: thread == nil, options: options) { [weak self, weak ask] result in
                        guard let self, let ask, self.reading === ask else { return }
                        var events: [EngineEvent] = []
                        if let id = result.thread {
                            self.resumeAt = nil
                            self.sessionId = id
                            events.append(.started(sessionId: id, model: self.model))
                        }
                        if let id = result.thread ?? thread {
                            events.append(.usageIdentity(thread: id, turn: result.turn ?? ask.id.uuidString))
                        }
                        if let total = result.use {
                            let previous = baseline ?? (self.execUsage?.thread == thread ? self.execUsage?.total : nil)
                            if let use = CodexUsage.execUse(total, resuming: thread, returned: result.thread, baseline: previous) {
                                events.append(.turnTokens(use))
                            }
                            if let id = result.thread ?? thread { self.execUsage = (id, total) }
                        }
                        if !events.isEmpty { self.onEvents(events) }
                    }
                } catch { ask.finish(.failure(error)) }
            }
        }
    }

    private func incompleteUsage() -> [EngineEvent] {
        guard let id = turnId, let thread = sessionId else { return [] }
        return usage.finish(id, thread: thread, partial: true)
    }

    private func rejected(_ error: [String: Any]) {
        let spent = incompleteUsage()
        shutdown()
        onEvents(spent + [.turnDone(error: error["message"] as? String ?? "Codex refused the request.")])
    }

    /// Stop the turn the way Codex does: an interrupt, so the thread stays open.
    func stop() {
        if let cancel = reading?.cancel { cancel(); return }
        if reading != nil || !ready {
            shutdown()
            onEvents([.exited])
            return
        }
        guard let thread = sessionId, let turn = turnId else { process?.interrupt(); return }
        interrupting = true
        request("turn/interrupt", ["threadId": thread, "turnId": turn])
        let p = process
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.process === p, self.interrupting else { return }
            p?.interrupt()
        }
    }

    func shutdown() {
        briefing.sessionToolsReady = false
        idleClose?.cancel()
        reading?.cancel?()
        reading = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        input = nil
        ready = false
        waiting = []
        replies = [:]
        turnId = nil
        interrupting = false
        pluginsWait = nil
        afterFirstTurn = nil
        edits = [:]
        toolAsks = []
        reply = CodexReply()
    }

    func answer(_ a: Approval, allow: Bool, note: String? = nil) {
        // A tool from a connection (MCP) asks through an elicitation, which takes an action, not a decision.
        if toolAsks.remove(a.id) != nil { respond(a.id, ["action": allow ? "accept" : "decline", "content": [String: Any]()]) }
        else { respond(a.id, ["decision": allow ? "accept" : "decline"]) }
        // A note goes in as guidance for the turn in progress, as typing into Codex mid-turn does.
        if let note, let thread = sessionId, let turn = turnId {
            request("turn/steer", ["threadId": thread, "expectedTurnId": turn,
                                   "input": [["type": "text", "text": note, "text_elements": []]]])
        }
    }

    func answer(_ q: Question, answers: [String: String]) {
        // An async question has no request to answer: the answer goes into the turn, as typing would.
        if q.id.hasPrefix("async:") {
            let text = q.items.map { item in
                let picked = answers[item.question] ?? ""
                return q.items.count == 1 ? picked : "\(item.question) \(picked)"
            }.joined(separator: "\n")
            if let thread = sessionId, let turn = turnId {
                request("turn/steer", ["threadId": thread, "expectedTurnId": turn, "input": [["type": "text", "text": text, "text_elements": []]]])
            }
            return
        }
        var out: [String: Any] = [:]
        for item in q.items {
            let picked = answers[item.question] ?? ""
            out[item.id] = ["answers": picked.isEmpty ? [] : picked.components(separatedBy: ", ")]
        }
        respond(q.id, ["answers": out])
    }

    func answer(_ plan: PlanRequest, approve: Bool, then mode: Access?, note: String?) {
        if approve, let mode { access = mode }
    }

    /// Ask for approval ↔ Codex's "untrusted"; Accept edits ↔ its default agent mode; and so on.
    private var policy: [String: Any] {
        let write: [String: Any] = ["type": "workspaceWrite", "writableRoots": [folder.path], "networkAccess": true,
                                    "excludeTmpdirEnvVar": false, "excludeSlashTmp": false]
        switch access {
        case .ask: return ["approvalPolicy": "untrusted", "approvalsReviewer": "user", "sandboxPolicy": write]
        case .acceptEdits: return ["approvalPolicy": "on-request", "approvalsReviewer": "user", "sandboxPolicy": write]
        // Auto: Codex's own reviewer looks at what needs more access and lets routine work through.
        case .auto: return ["approvalPolicy": "on-request", "approvalsReviewer": "auto_review", "sandboxPolicy": write]
        case .plan: return ["approvalPolicy": "on-request", "approvalsReviewer": "user", "sandboxPolicy": ["type": "readOnly", "networkAccess": true]]
        case .full: return ["approvalPolicy": "never", "sandboxPolicy": ["type": "dangerFullAccess"]]
        }
    }

    // MARK: Process

    private static var catalog: CodexEngine?
    private var catalogOnly = false

    static func cancelCatalogRefresh() {
        catalog?.shutdown()
        catalog = nil
    }

    static func refreshCatalog() {
        guard executable != nil, catalog == nil else { return }
        let probe = CodexEngine(sessionId: nil, model: "", effort: "", folder: FileManager.default.temporaryDirectory) { _ in }
        probe.catalogOnly = true
        catalog = probe
        do { try probe.start() } catch { catalog = nil; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak probe] in
            guard let probe, catalog === probe else { return }
            probe.shutdown()
            catalog = nil
        }
    }

    private func start() throws {
        briefing.sessionToolsReady = false
        if process != nil { shutdown() }
        guard let exe = Self.executable else { throw CodexMissing() }
        let p = Process()
        p.executableURL = exe
        p.arguments = ["app-server"] + Self.extraArgs + (chatId.map { ToolServer.codexArgs(for: $0) } ?? [])
        p.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try p.run()
        process = p
        readEvents(outPipe.fileHandleForReading, from: p)
        input = inPipe.fileHandleForWriting
        ready = false; pluginsIn = false; pluginsWait = nil

        let generation = ModelPreferences.generation(.openai)
        request("initialize", ["clientInfo": ["name": "harness", "title": "Harness", "version": "0.1"],
                               "capabilities": ["experimentalApi": true]], failed: rejected) { [weak self] _ in
            guard let self else { return }
            self.notify("initialized")
            self.readCatalog(generation: generation)
            if self.catalogOnly { return }
            self.loadHarness()
            var params: [String: Any] = ["model": self.model, "cwd": self.folder.path,
                                         "developerInstructions": self.briefing.launchNote()]
            params["approvalPolicy"] = self.policy["approvalPolicy"]
            let opened: ([String: Any]) -> Void = { [weak self] r in
                guard let self else { return }
                let thread = r["thread"] as? [String: Any]
                self.briefing.opening(new: self.sessionId == nil || self.lost)
                guard let id = thread?["id"] as? String, !id.isEmpty else { return self.rejected(["message": "Codex returned no thread."]) }
                self.sessionId = id
                self.onEvents([.started(sessionId: id, model: r["model"] as? String ?? self.model)])
                self.ready = true
                let held = self.waiting
                self.waiting = []
                held.forEach { $0() }
            }
            // Only a working replacement gives up the saved thread. If that fails too, the trouble is
            // elsewhere (settings, sign-in), and the thread is still there once it's fixed.
            let replaced: ([String: Any]) -> Void = { [weak self] r in
                guard let self else { return }
                self.lost = true
                self.onEvents([.lostThread])
                opened(r)
            }
            // A changed notification invalidates the old list. Give the latest
            // refresh a bounded chance to finish before recording a thread prefix.
            self.whenPluginsLoad { [weak self, weak p] in
            guard let self, let p, self.process === p else { return }
            if let id = self.sessionId, let at = self.resumeAt {
                // Codex's own fork: a copy of the thread up to that turn.
                self.resumeAt = nil
                params["threadId"] = id
                params["lastTurnId"] = at
                self.request("thread/fork", params, failed: { [weak self] _ in
                    guard let self else { return }
                    params.removeValue(forKey: "threadId"); params.removeValue(forKey: "lastTurnId")
                    self.request("thread/start", params, failed: { [weak self] error in
                        self?.resumeAt = at
                        self?.rejected(error)
                    }, replaced)
                }, opened)
            } else if let id = self.sessionId {
                params["threadId"] = id
                self.request("thread/resume", params, failed: { [weak self] _ in
                    // The saved thread is gone: start fresh rather than fail.
                    guard let self else { return }
                    params.removeValue(forKey: "threadId")
                    self.request("thread/start", params, failed: self.rejected, replaced)
                }, opened)
            } else {
                self.request("thread/start", params, failed: self.rejected, opened)
            }
            }
        }
    }

    private var pluginsWait: (() -> Void)?
    static let pluginsAtMost: TimeInterval = 2.5
    private func whenPluginsLoad(_ go: @escaping () -> Void) {
        guard info.plugins > 0, !pluginsIn else { return go() }
        pluginsWait = go
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pluginsAtMost) { [weak self, weak p = process] in
            guard let self, let p, self.process === p else { return }
            self.pluginsLoaded()
        }
    }
    private var pluginsIn = false
    private func pluginsLoaded() { pluginsIn = true; let go = pluginsWait; pluginsWait = nil; go?() }

    private func whenReady(_ f: @escaping () -> Void) { if ready { f() } else { waiting.append(f) } }

    private func write(_ obj: [String: Any]) {
        guard var line = try? JSONSerialization.data(withJSONObject: obj) else { return }
        line.append(0x0A)
        if Self.debug { FileHandle.standardError.write("→ ".data(using: .utf8)! + line) }
        try? input?.write(contentsOf: line)
    }

    // `done` comes last so a trailing closure is always the success handler.
    private func request(_ method: String, _ params: [String: Any], failed: (([String: Any]) -> Void)? = nil,
                         _ done: (([String: Any]) -> Void)? = nil) {
        let id = nextId
        nextId += 1
        replies[id] = { r in
            if let err = r["error"] as? [String: Any] { failed?(err) } else { done?(r["result"] as? [String: Any] ?? [:]) }
        }
        write(["id": id, "method": method, "params": params])
    }

    private func notify(_ method: String) { write(["method": method]) }

    /// Answers a request Codex sent us (approvals, questions). Ids may be numbers or strings.
    private func respond(_ id: String, _ result: [String: Any]) {
        write(["id": Int(id).map { $0 as Any } ?? id, "result": result])
    }

    private func scheduleIdleClose() {
        idleClose?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.shutdown() }
        idleClose = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 600, execute: w)
    }

    // Drain each process's last complete line before reporting its exit. A replacement gets its own buffer.
    private func readEvents(_ output: FileHandle, from process: Process) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var pending = Data()
            while true {
                let data = output.availableData
                if data.isEmpty { break }
                pending.append(data)
                while let nl = pending.firstIndex(of: 0x0A) {
                    let line = pending[pending.startIndex..<nl]
                    pending.removeSubrange(pending.startIndex...nl)
                    if Self.debug { FileHandle.standardError.write("← ".data(using: .utf8)! + line.prefix(400) + Data([0x0A])) }
                    guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                    DispatchQueue.main.async {
                        guard let self, self.process === process else { return }
                        self.handle(d)
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self, self.process === process else { return }
                let spent = self.incompleteUsage()
                self.shutdown()
                self.onEvents(spent + [.exited])
            }
        }
    }

    // MARK: Codex → events

    private func handle(_ d: [String: Any]) {
        let method = d["method"] as? String
        let params = d["params"] as? [String: Any] ?? [:]
        // A reply to one of our requests.
        if method == nil, let id = d["id"] as? Int {
            replies.removeValue(forKey: id)?(d)
            return
        }
        guard let method else { return }
        // A request from Codex: it waits for our answer.
        if let id = d["id"] {
            let rid = "\(id)"
            onEvents(serverRequest(rid, method, params))
            return
        }
        let events = notification(method, params)
        if method == "turn/completed", !events.isEmpty {
            interrupting = false; scheduleIdleClose()
            afterFirstTurn?()
            afterFirstTurn = nil
        }
        if !events.isEmpty { onEvents(events) }
    }

    private func serverRequest(_ id: String, _ method: String, _ p: [String: Any]) -> [EngineEvent] {
        switch method {
        case "item/commandExecution/requestApproval":
            let cmd = Self.plain(p["command"] as? String ?? "a command")
            var action: RuleAction?
            if let raw = p["command"] as? String, let cwd = p["cwd"] as? String,
               p["additionalPermissions"] == nil, p["networkApprovalContext"] == nil, p["proposedNetworkPolicyAmendments"] == nil {
                action = RuleAction.make("Bash", ["command": raw, "cwd": cwd], folder: folder)
            }
            return [.approval(Approval(id: id, tool: "Bash", summary: cmd, input: Data(), why: p["reason"] as? String, action: action))]
        case "item/fileChange/requestApproval":
            let step = edits[p["itemId"] as? String ?? ""]
            let summary = step?.detail.map { URL(fileURLWithPath: $0).lastPathComponent } ?? (p["reason"] as? String ?? "Files in this folder")
            return [.approval(Approval(id: id, tool: step?.added != nil && step?.removed == 0 && step?.title.hasPrefix("Created") == true ? "Write" : "Edit",
                                       summary: summary, input: Data()))]
        case "mcpServer/elicitation/request":
            // Codex asks before a connection's tool runs (a screenshot, a click, a page): an approval card, like Claude's.
            let meta = p["_meta"] as? [String: Any] ?? [:]
            guard meta["codex_approval_kind"] as? String == "mcp_tool_call", let tool = meta["tool_name"] as? String else {
                respond(id, ["action": "decline"])   // a form this app can't show yet
                return []
            }
            let server = p["serverName"] as? String ?? "tool"
            let params = meta["tool_params"] as? [String: Any] ?? [:]
            toolAsks.insert(id)
            let summary = SessionTools.letter(tool, params) ?? ClaudeEngine.actionTitle(tool, input: params, fallback: server)
            return [.approval(Approval(id: id, tool: "mcp__\(server)__\(tool)", summary: summary,
                                       input: (try? JSONSerialization.data(withJSONObject: params)) ?? Data("{}".utf8)))]
        case "item/tool/requestUserInput":
            let items = (p["questions"] as? [[String: Any]] ?? []).map { q in
                Question.Item(question: q["question"] as? String ?? "", header: q["header"] as? String ?? "", multi: false,
                              options: (q["options"] as? [[String: Any]] ?? []).map { ($0["label"] as? String ?? "", $0["description"] as? String ?? "") },
                              id: q["id"] as? String ?? "")
            }
            return [.question(Question(id: id, items: items, input: Data()))]
        default:
            // Something this app can't show yet: say no rather than leave Codex waiting forever.
            write(["id": Int(id).map { $0 as Any } ?? id, "error": ["code": -32601, "message": "Not supported by this client"]])
            return []
        }
    }

    func notification(_ method: String, _ p: [String: Any]) -> [EngineEvent] {
        if let thread = p["threadId"] as? String, thread != sessionId { return [] }
        if let turn = p["turnId"] as? String, usage.completed(turn) || (turnId != nil && turn != turnId) {
            let item = p["item"] as? [String: Any]
            if method == "item/agentMessage/delta" || item?["type"] as? String == "agentMessage" || method == "error" { return [] }
        }
        switch method {
        case "turn/started":
            guard let id = (p["turn"] as? [String: Any])?["id"] as? String,
                  !usage.completed(id), turnId == nil || turnId == id else { return [] }
            if turnId != id { reply = CodexReply() }
            turnId = id
            return [.activity("Working it out")]
        case "item/autoApprovalReview/completed":
            // Auto: what Codex's own reviewer held back, so it's never blocked without you knowing.
            let review = p["review"] as? [String: Any] ?? [:], action = p["action"] as? [String: Any] ?? [:]
            guard review["status"] as? String == "denied" else { return [] }
            let command = action["command"] as? String ?? (action["argv"] as? [String])?.joined(separator: " ")
            let what = command.map { Approval.plain(Self.plain($0)) } ?? "do something outside the project"
            let why = (review["rationale"] as? String).map { " · " + $0 } ?? ""
            return [.notice("Held back as risky: it wanted to \(what)\(why) · say “go ahead” if you want it", warn: true, key: "held-\(p["reviewId"] as? String ?? UUID().uuidString)")]
        case "item/agentMessage/delta":
            return reply.append(p["delta"] as? String ?? "", item: p["itemId"] as? String)
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            return [.thinking(p["delta"] as? String ?? "")]
        case "item/reasoning/summaryPartAdded":
            return [.thinking("\n\n")]
        case "item/started":
            guard let item = p["item"] as? [String: Any] else { return [] }
            return started(item)
        case "item/completed":
            guard let item = p["item"] as? [String: Any] else { return [] }
            return completed(item)
        case "turn/plan/updated":
            let plan = (p["plan"] as? [[String: Any]] ?? []).map { s -> String in
                let mark = switch s["status"] as? String { case "completed": "✓"; case "inProgress": "→"; default: "○" }
                return "\(mark) \(s["step"] as? String ?? "")"
            }
            var s = Step(id: "plan-\(turnId ?? "")", kind: .other, tool: "update_plan", title: "Updated the plan")
            s.output = plan.joined(separator: "\n")
            return [.step(s), .stepResult(id: s.id, output: s.output ?? "", failed: false, image: nil)]
        case "thread/tokenUsage/updated":
            guard let thread = sessionId else { return [] }
            return usage.receive(p, thread: thread, active: turnId)
        case "skills/changed":
            loadSkills(refresh: true)
            return []
        case "account/rateLimits/updated":
            return Self.limitEvents(p)
        case "error":
            let e = p["error"] as? [String: Any]
            let msg = e?["message"] as? String ?? "Something went wrong."
            if p["willRetry"] as? Bool == true {
                reply.retrying = true
                return [.notice("OpenAI’s servers are busy · retrying", warn: true, key: "retry"), .activity("Trying again")]
            }
            return [.notice(msg, warn: true, key: "error-\(msg.hashValue)")]
        case "thread/compacted":
            return [.notice("Conversation compacted · earlier messages summarised to free up space", warn: false, key: "compact")]
        case "serverRequest/resolved":
            if let id = p["requestId"] { return [.approvalCancelled("\(id)")] }
        case "turn/completed":
            let turn = p["turn"] as? [String: Any]
            let status = turn?["status"] as? String
            let err = (turn?["error"] as? [String: Any])?["message"] as? String
            guard let id = turn?["id"] as? String ?? turnId, let thread = sessionId,
                  turnId == nil || turnId == id, !usage.completed(id) else { return [] }
            let spent = usage.finish(id, thread: thread, partial: interrupting || status == "interrupted" || status == "failed")
            turnId = nil
            reply = CodexReply()
            return spent + [.mark(id), .turnDone(error: status == "failed" ? (err ?? "Something went wrong.") : nil)]
        default: break
        }
        return []
    }

    private func started(_ item: [String: Any]) -> [EngineEvent] {
        let id = item["id"] as? String ?? UUID().uuidString
        switch item["type"] as? String {
        case "agentMessage":
            // A question GPT asks and then waits on: shown as a question card, answered into the running turn.
            if item["delivery"] as? String == "async", let qs = item["questions"] as? [[String: Any]], !qs.isEmpty {
                let items = qs.map { q in
                    Question.Item(question: q["title"] as? String ?? "", header: "", multi: false,
                                  options: (q["options"] as? [String] ?? []).map { ($0, "") })
                }
                return [.question(Question(id: "async:" + id, items: items, input: Data())), .activity("Waiting for your answer")]
            }
            return reply.start(item["id"] as? String, identified: item["phase"] is String)
        case "sleep": return [.activity("Waiting for your answer")]
        case "reasoning": return [.blockStarted(thinking: true), .activity("Working it out")]
        case "commandExecution": return [.step(command(id, item)), .activity("Running a command")]
        case "fileChange":
            let s = fileChange(id, item)
            edits[id] = s
            return [.step(s), .activity("Editing")]
        case "mcpToolCall":
            let name = "mcp__\(item["server"] as? String ?? "tool")__\(item["tool"] as? String ?? "")"
            return [.step(ClaudeEngine.step(id: id, name: name, input: item["arguments"] as? [String: Any] ?? [:])), .activity("Using \(WorkSummary.app(name) ?? "a tool")")]
        case "webSearch":
            var s = Step(id: id, kind: .web, tool: "WebSearch", title: "Searched the web")
            if let q = item["query"] as? String, !q.isEmpty { s.title = "Searched the web for “\(q)”" }
            return [.step(s), .activity("Searching the web")]
        case "collabAgentToolCall":
            return [.step(Step(id: id, kind: .helper, tool: "agent", title: "Asked a helper")), .activity("Handing part of it to a helper")]
        case "imageView":
            return [.step(Step(id: id, kind: .read, tool: "view_image", title: "Looked at " + ((item["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "an image")))]
        case "contextCompaction": return [.activity("Making room in the chat")]
        default: return []
        }
    }

    private func completed(_ item: [String: Any]) -> [EngineEvent] {
        let id = item["id"] as? String ?? ""
        switch item["type"] as? String {
        case "commandExecution":
            let failed = (item["exitCode"] as? Int).map { $0 != 0 } ?? (item["status"] as? String == "failed")
            let out = Step.kept(item["aggregatedOutput"] as? String ?? "")
            return [.step(command(id, item)), .stepResult(id: id, output: out, failed: failed || item["status"] as? String == "declined", image: nil)]
        case "fileChange":
            let s = fileChange(id, item)
            edits[id] = nil
            return [.step(s), .stepResult(id: id, output: "", failed: item["status"] as? String == "failed" || item["status"] as? String == "declined", image: nil)]
        case "mcpToolCall":
            let result = item["result"] as? [String: Any]
            let parts = result?["content"] as? [[String: Any]] ?? []
            let text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
            // A screenshot comes back as an image part: shown on the card like Claude's.
            let image = parts.first { $0["type"] as? String == "image" }.flatMap { $0["data"] as? String }.flatMap { Data(base64Encoded: $0) }
            let err = (item["error"] as? [String: Any])?["message"] as? String
            return [.stepResult(id: id, output: Step.kept(err ?? text), failed: err != nil, image: image)]
        case "webSearch":
            var out: [EngineEvent] = []
            if let q = item["query"] as? String, !q.isEmpty {
                out.append(.step(Step(id: id, kind: .web, tool: "WebSearch", title: "Searched the web for “\(q)”")))
            }
            return out + [.stepResult(id: id, output: "", failed: false, image: nil)]
        case "collabAgentToolCall", "imageView":
            return [.stepResult(id: id, output: "", failed: false, image: nil)]
        case "agentMessage":
            guard item["delivery"] as? String != "async" else { return [] }
            return reply.complete(item["id"] as? String, full: item["text"] as? String)
        case "contextCompaction":
            return [.notice("Conversation compacted · earlier messages summarised to free up space", warn: false, key: "compact")]
        default: return []
        }
    }

    /// A shell command as a step: reads and searches get their own words, like in Codex.
    private func command(_ id: String, _ item: [String: Any]) -> Step {
        let cmd = Self.plain(item["command"] as? String ?? "")
        var s = Step(id: id, kind: .command, tool: "Bash", title: "Ran \(cmd)")
        s.detail = cmd
        let actions = item["commandActions"] as? [[String: Any]] ?? []
        if actions.count == 1, let a = actions.first {
            let path = (a["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
            switch a["type"] as? String {
            case "read": s.kind = .read; s.title = "Read " + (path ?? (a["name"] as? String) ?? "a file")
            case "listFiles": s.kind = .search; s.title = "Listed " + (path ?? "the folder")
            case "search": s.kind = .search; s.title = "Searched for “\(a["query"] as? String ?? "")”"
            default: break
            }
        }
        return s
    }

    private func fileChange(_ id: String, _ item: [String: Any]) -> Step {
        let changes = item["changes"] as? [[String: Any]] ?? []
        let paths = changes.compactMap { $0["path"] as? String }
        let kinds = changes.compactMap { ($0["kind"] as? [String: Any])?["type"] as? String }
        let diff = changes.compactMap { $0["diff"] as? String }.map(Self.unified).joined(separator: "\n…\n")
        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        var s = Step(id: id, kind: .edit, tool: "Edit", title: "")
        let name = paths.count == 1 ? URL(fileURLWithPath: paths[0]).lastPathComponent : "\(paths.count) files"
        s.title = (kinds.allSatisfy { $0 == "add" } && !kinds.isEmpty ? "Created " : kinds.allSatisfy { $0 == "delete" } && !kinds.isEmpty ? "Deleted " : "Edited ") + name
        s.detail = paths.first
        s.diff = diff
        s.added = lines.filter { $0.hasPrefix("+") }.count
        s.removed = lines.filter { $0.hasPrefix("-") }.count
        return s
    }

    /// Codex sends unified diffs; keep the change lines and drop the headers.
    static func unified(_ diff: String) -> String {
        let lines = diff.components(separatedBy: "\n").filter { !$0.hasPrefix("+++") && !$0.hasPrefix("---") && !$0.hasPrefix("diff ") && !$0.hasPrefix("index ") }
        // A brand-new file arrives as plain text: show it all as added.
        if !lines.contains(where: { $0.hasPrefix("@@") || $0.hasPrefix("+") || $0.hasPrefix("-") }) {
            return lines.map { "+" + $0 }.joined(separator: "\n")
        }
        let body = lines.map { $0.hasPrefix("@@") ? "…" : $0 }
        return (body.first == "…" ? Array(body.dropFirst()) : body).joined(separator: "\n")
    }

    /// "/bin/zsh -lc \"ls -la\"" → "ls -la"
    static func plain(_ command: String) -> String {
        for prefix in ["/bin/zsh -lc ", "/bin/bash -lc ", "bash -lc ", "zsh -lc ", "/bin/sh -c "] where command.hasPrefix(prefix) {
            var rest = String(command.dropFirst(prefix.count))
            if (rest.hasPrefix("\"") && rest.hasSuffix("\"")) || (rest.hasPrefix("'") && rest.hasSuffix("'")), rest.count >= 2 {
                rest = String(rest.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
            }
            return rest
        }
        return command
    }

    private func readCatalog(generation: Int, pages: Set<String> = [], cursor: String? = nil,
                             prior: [[String]] = []) {
        let finish = { [weak self] in
            if let self, self.catalogOnly, Self.catalog === self { Self.cancelCatalogRefresh() }
        }
        request("model/list", cursor.map { ["cursor": $0] } ?? [:], failed: { _ in finish() }) { [weak self] response in
            guard let self, let data = response["data"] as? [[String: Any]],
                  generation == ModelPreferences.generation(.openai) else { finish(); return }
            let list: [[String]] = data.filter { !($0["hidden"] as? Bool ?? false) }.map { m in
                let efforts = (m["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String }
                return [m["id"] as? String ?? "", m["displayName"] as? String ?? "",
                        m["description"] as? String ?? "", efforts.joined(separator: ",")]
            }
            if let next = response["nextCursor"] as? String, !next.isEmpty {
                guard !pages.contains(next), pages.count < 64 else { finish(); return }
                self.readCatalog(generation: generation, pages: pages.union([next]), cursor: next, prior: prior + list)
                return
            }
            ModelPreferences.update(prior + list, for: .openai, generation: generation)
            finish()
        }
    }
}

struct CodexMissing: LocalizedError {
    var errorDescription: String? { "Codex isn't installed. Install it, sign in once in Terminal, then try again." }
}
