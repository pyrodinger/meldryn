import Foundation

/// What an engine reports while it works. Every provider adapter speaks this.
enum EngineEvent {
    case started(sessionId: String, model: String)
    case activity(String)
    case textBlock          // a new block of reply text begins
    case text(String)
    case dropText(String)   // words already sent that the model is writing again (its connection dropped)
    case tokens(Int)        // rough count of output as it streams
    case usage(Usage)
    case usageNotice(UsageNotice)
    case setup(SetupInfo)                 // what the session loaded: tools, connections, memory
    case context(used: Int?, window: Int?) // how full the context window is
    case turnDone(error: String?)
    case exited
    case lostThread             // the saved thread couldn't be resumed; a new one started with a recap
    case submitted
    case connectorStartup(deferred: Bool, stable: Bool?)
    case contextBytes(instructions: Int, memory: Int, extra: Int)
    case usageIdentity(thread: String, turn: String)
    case lateUsage(thread: String, turn: String, use: TokenUse)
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
    var why: String? = nil    // the model's own words for what it's for
    var action: RuleAction? = nil
    /// What it wants, in plain words: "publish your code", "install packages".
    var plain: String {
        switch tool {
        case "Bash": return Self.plain(summary)
        case "Write": return "create \(summary)"
        case "Edit", "MultiEdit", "NotebookEdit": return "edit \(summary)"
        case "WebFetch", "WebSearch": return "look something up on the web"
        case "Artifact": return "publish a page"
        case "grokbot_send": return "send a message to Grok Bot"
        case _ where tool.hasSuffix("ask_session"): return "send a message to another session"
        default:
            let parts = tool.components(separatedBy: "__")
            return parts.count > 2 ? "use \(parts[1].replacingOccurrences(of: "_", with: " "))" : "use \(tool)"
        }
    }
    static func plain(_ command: String) -> String {
        let kinds: [(String, String)] = [
            (#"\brm\b|\brmdir\b|\bgit\s+clean\b|\btrash\b"#, "delete files"),
            (#"\bgit\s+push\b"#, "publish your code"),
            (#"\bgit\s+reset\s+--hard\b"#, "undo changes in your project"),
            (#"\bgh\s+(?:pr|release|repo|issue)\b|\b(?:npm|pnpm|yarn)\s+publish\b|\bvercel\b|\bnetlify\b"#, "publish something online"),
            (#"\bsudo\b"#, "run a command as administrator"),
            (#"\b(?:npm|pnpm|yarn|bun)\s+(?:i|install|add|ci)\b|\bpip3?\s+install\b|\bbrew\s+install\b"#, "install packages"),
            (#"\bplaywright\b|\bpuppeteer\b|\bchromium\b|Google Chrome"#, "open a test browser"),
            (#"\b(?:kill|pkill|killall)\b"#, "stop a running program"),
            (#"\b(?:npm|pnpm|yarn|bun)\s+(?:run\s+)?(?:dev|start|preview)\b"#, "start the project"),
            (#"\b(?:npm|pnpm|yarn|bun)\s+(?:run\s+)?(?:test|build|lint)\b"#, "check the project"),
            (#"\b(?:curl|wget)\b"#, "reach a website"),
        ]
        return kinds.first { command.range(of: $0.0, options: .regularExpression) != nil }?.1 ?? "run a command"
    }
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
        case .full: "Skips tool approvals. Only for folders you trust"
        }
    }
}

/// How much of the subscription is used, as the tool reports it (0...1).
struct Usage: Codable, Equatable {
    var fiveHour: Double?
    var weekly: Double?
    var fiveHourResets: Date?
    var weeklyResets: Date?
    var at: Date?              // when it was read

    /// What still holds: a window that has reset since it was read is unknown, not whatever it was before.
    func holding(_ now: Date = Date()) -> Usage {
        var u = self
        if let r = fiveHourResets, r <= now { u.fiveHour = nil; u.fiveHourResets = nil }
        if let r = weeklyResets, r <= now { u.weekly = nil; u.weeklyResets = nil }
        return u
    }
    static let staleAfter: TimeInterval = 1800
    func stale(_ now: Date = Date()) -> Bool { at.map { now.timeIntervalSince($0) > Self.staleAfter } ?? true }
}

/// What a session loaded at start, as Claude Code reports it.
struct SetupInfo: Equatable {
    struct Connection: Equatable { var name: String; var status: String; var id = "" }   // id: the server's full name, for signing in
    var connections: [Connection] = []
    var toolCount: Int?
    var skills = 0, plugins = 0, agents = 0
    var pluginIds: [String] = []   // "name@source", for turning one off in a chat
    var memoryFolder: URL?
    var version: String?
}

/// Drives Claude Code (`claude -p`) over its streaming JSON protocol.
/// One process per open session; it stays up between turns and is closed after a quiet spell.
final class ClaudeEngine {
    var sessionId: String? {
        didSet {
            briefing.named(sessionId, was: oldValue)
            if connectorsDeferred && oldValue == nil { deferredThread = sessionId }
            if sessionId != oldValue { resumeAt = nil }   // the rewound copy has its own id from here
        }
    }
    let briefing = Briefing()
    // Model and access switch live, the way Claude Code does. What needs a fresh start waits for the
    // next message, so a reply in progress is never cut off.
    var model: String { didSet { if model != oldValue { control(["subtype": "set_model", "model": model]) } } }
    // Thinking changes live too. Until Claude Code confirms it, the next message would restart it instead.
    var effort: String { didSet {
        guard effort != oldValue, process != nil else { return }
        efforts += 1
        effortWaiting = true
        control(["subtype": "apply_flag_settings", "settings": ["effortLevel": effort]], id: "effort-\(efforts)")
    } }
    private var efforts = 0, effortWaiting = false
    var access: Access = .ask { didSet {
        guard !readOnly, access != oldValue else { return }
        control(["subtype": "set_permission_mode", "mode": access.rawValue])
        // Claude Code refuses Full access in a process that began without it.
        if access == .full, process != nil, !openedFull { restartBeforeNextMessage = true }
    } }
    private var openedFull = false
    var restartBeforeNextMessage = false
    var folder: URL
    var recap: (() -> String)?
    private var resumeAt: String?
    var readOnly = false
    var chatId: UUID?
    /// What Claude sees in this chat; a change takes effect from the next message, in the same conversation.
    /// One you turn off goes at once, so a message still waiting, or a tool arriving late, can't use it.
    var tools = ToolChoice() { didSet {
        guard tools != oldValue, process != nil else { return }
        restartBeforeNextMessage = true
        // mcp_toggle would also save the choice for every other Claude session. This stays in the process.
        if !Set(tools.offConnections).subtracting(oldValue.offConnections).isEmpty {
            control(["subtype": "apply_flag_settings", "settings": ["permissions": ["deny": tools.offConnections.map(ToolChoice.prefix)]]])
        }
    } }
    static var extraArgs: [String] = []          // test kits only: extra tools to connect
    var program = ClaudeEngine.executable        // test kits only: a stand-in for Claude Code
    private var request: [[String: Any]] = []    // what this turn was asked, for a reply that has to start over
    private var lastMessage: [String: Any]?   // sent again in a new thread if the saved one is gone

    private let onEvents: ([EngineEvent]) -> Void
    private var process: Process?
    // Keep the scope across an idle process exit, but never inherit it on another thread.
    private var connectorsDeferred = false
    private var hinted = false
    private var deferredThread: String? {
        didSet {
            guard deferredThread != oldValue else { return }
            Self.deferredThreads = (Self.deferredThreads.filter { $0 != oldValue } + [deferredThread].compactMap { $0 }).suffix(100)
        }
    }
    /// Kept between launches: reopening the app shouldn't load every tool into a chat that never had them.
    private static var deferredThreads: [String] {
        get { UserDefaults.standard.stringArray(forKey: "deferredThreads") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "deferredThreads") }
    }
    private var recovering = false   // a tool it looked for isn't loaded: connecting them, then carrying on
    private var input: FileHandle?
    private var extraBytes = 0
    private var idleClose: DispatchWorkItem?

    init(sessionId: String?, model: String, effort: String, folder: URL, onEvents: @escaping ([EngineEvent]) -> Void) {
        self.sessionId = sessionId
        self.model = model
        self.effort = effort
        self.folder = folder
        self.onEvents = onEvents
        if let sessionId, Self.deferredThreads.contains(sessionId) { deferredThread = sessionId }
    }

    nonisolated(unsafe) static var executable: URL? = {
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
        prewarm(connectors: deferredThread != nil && deferredThread == sessionId ? .deferDiscovery : .standard)
    }

    func prewarm(connectors: ClaudeConnectors) {
        if restartBeforeNextMessage { shutdown(); restartBeforeNextMessage = false }
        guard process?.isRunning != true else {
            if idleClose?.isCancelled == false { scheduleIdleClose() }   // you're back: don't close while you type
            return
        }
        try? start(deferConnectors: canDefer(connectors, attachments: []))
        scheduleIdleClose()
    }

    // MARK: Messages while it works

    /// Sent mid-reply and not read yet, by the id Claude Code repeats back when it reads one.
    private var steers: [(id: String, content: [[String: Any]], heard: (Bool) -> Void)] = []
    /// Never read, because you stopped the reply: they go in front of your next message.
    private var unread: [[String: Any]] = []
    private var turnOpen = false
    private var waitForRead: DispatchWorkItem?

    var canSteer: Bool { turnOpen && !interrupting && !recovering && !restartBeforeNextMessage && process?.isRunning == true }

    private func canDefer(_ scope: ClaudeConnectors, attachments: [URL]) -> Bool {
        scope == .deferDiscovery && !readOnly && attachments.isEmpty && unread.isEmpty &&
            resumeAt == nil && (sessionId == nil || sessionId == deferredThread)
    }

    func requiresConnectorResume(_ text: String, attachments: [URL]) -> Bool {
        connectorsDeferred && !canDefer(ClaudeConnectors(request: text, folder: folder), attachments: attachments)
    }

    /// Claude Code takes a message typed mid-turn and reads it between steps, as in its own app.
    func steer(_ text: String, attachments: [URL], heard: @escaping (Bool) -> Void) {
        guard canSteer, !requiresConnectorResume(text, attachments: attachments) else { return heard(false) }
        let id = UUID().uuidString.lowercased(), content = Self.content(text, attachments)
        steers.append((id, content, heard))
        do { try write(["type": "user", "uuid": id, "message": ["role": "user", "content": content]]) }
        catch { steers.removeAll { $0.id == id }; heard(false) }
    }

    /// The reply ended. A message it hadn't read gets answered straight after, by Claude Code itself: that's
    /// the same turn to you, so the end is held back. Returns whether to hold it.
    private func holdEnd(_ end: EngineEvent) -> Bool {
        waitForRead?.cancel()
        guard !steers.isEmpty else { return false }
        if interrupting {
            // Stop means stop: it mustn't start on the unread message by itself.
            unread += steers.flatMap(\.content)
            steers = []
            shutdown()
            return false
        }
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.steers.isEmpty else { return }
            let left = self.steers; self.steers = []
            self.turnOpen = false
            left.forEach { $0.heard(true) }
            self.scheduleIdleClose()
            self.onEvents([end])
        }
        waitForRead = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: w)
        return true
    }

    private static func content(_ text: String, _ attachments: [URL]) -> [[String: Any]] {
        var content: [[String: Any]] = [], files: [String] = []
        for url in attachments {
            let type = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"][url.pathExtension.lowercased()]
            if let type, let data = try? Data(contentsOf: url), data.count < 5_000_000 {
                content.append(["type": "image", "source": ["type": "base64", "media_type": type, "data": data.base64EncodedString()]])
            } else { files.append(url.path) }
        }
        let body = files.isEmpty ? text : text + "\n\nAttached: " + files.map { "@\($0)" }.joined(separator: " ")
        content.append(["type": "text", "text": body])
        return content
    }

    /// Assembled text can quote anyone, so it never decides which tools to load.
    func send(_ text: String, attachments: [URL] = []) throws {
        try sendRequest(text, attachments: attachments, connectors: .standard)
    }

    func sendRequest(_ text: String, attachments: [URL], connectors: ClaudeConnectors) throws {
        idleClose?.cancel()
        var recapBytes = 0
        let startWithLocalTools = connectors == .discoverInBackground && sessionId == nil &&
            !readOnly && attachments.isEmpty && unread.isEmpty && resumeAt == nil
        let postpone = canDefer(connectors, attachments: attachments)
        if restartBeforeNextMessage || effortWaiting || connectorsDeferred != postpone {
            shutdown()
            restartBeforeNextMessage = false
        }
        if process?.isRunning != true { try start(deferConnectors: postpone) }
        var content = unread + Self.content(text, attachments)
        returning = unread
        unread = []
        if lostEarly {
            lostEarly = false
            if let recap = recap?(), !recap.isEmpty {
                content.insert(["type": "text", "text": recap], at: 0)
                recapBytes = recap.utf8.count
            }
        }
        let reminder = Self.reminder(for: text, workspace: attachments.isEmpty && !readOnly ? folder : nil,
                                     sourceTask: startWithLocalTools)
        extraBytes = recapBytes + (reminder?.utf8.count ?? 0)
        if let reminder { content.append(["type": "text", "text": reminder]) }
        if postpone, !hinted {
            hinted = true
            content.append(["type": "text", "text": MissedTool.hint])
            extraBytes += MissedTool.hint.utf8.count
        }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        lastMessage = sessionId == nil ? nil : message
        request = content
        if settling {
            startup?.localStart = startWithLocalTools
            hold(message)
            onEvents([.activity("Connecting your tools")])
            return
        }
        try submit(message)
    }

    private func submit(_ message: [String: Any]) throws {
        // Connections may still be opening when the user stops the turn.
        // Only mark memory as delivered when we're ready to send it.
        var message = message
        var extra = extraBytes
        if let news = briefing.news(for: sessionId),
           var body = message["message"] as? [String: Any], var content = body["content"] as? [[String: Any]] {
            content.append(["type": "text", "text": news])
            body["content"] = content
            message["message"] = body
            extra += news.utf8.count
        }
        let startupEvent = EngineEvent.connectorStartup(deferred: connectorsDeferred, stable: catalogStable)
        onEvents([startupEvent] + briefing.submitted(extra: extra))
        asked = true
        returning = []
        try write(message)
        turnOpen = true
    }

    private func hold(_ message: [String: Any]) { asked = true; held = message }
    private var asked = false                    // whether this process was given anything to answer yet
    private var lostEarly = false                // the saved thread turned out to be gone before anything was sent
    private var returning: [[String: Any]] = []  // messages of yours inside the held one: a Stop puts them back

    // MARK: First send after launch

    private var startup: ClaudeToolStartup?
    private var catalogStable: Bool?
    private var settling: Bool { startup != nil }
    private var held: [String: Any]?
    /// By folder, since a project can have its own.
    static func usuallyUp(_ folder: URL) -> Set<String>? {
        (UserDefaults.standard.dictionary(forKey: "connectionsUp")?[folder.path] as? [String]).map { Set($0) }
    }
    private var usuallyUp: Set<String>? {
        get { Self.usuallyUp(folder) }
        set {
            var all = UserDefaults.standard.dictionary(forKey: "connectionsUp") ?? [:]
            all[folder.path] = newValue?.sorted()
            UserDefaults.standard.set(all, forKey: "connectionsUp")
        }
    }

    private var missingBefore: Set<String> {
        get { Set((UserDefaults.standard.dictionary(forKey: "connectionsMissing")?[folder.path] as? [String]) ?? []) }
        set {
            var all = UserDefaults.standard.dictionary(forKey: "connectionsMissing") ?? [:]
            all[folder.path] = newValue.isEmpty ? nil : newValue.sorted()
            UserDefaults.standard.set(all, forKey: "connectionsMissing")
        }
    }

    private func settle(_ p: Process) {
        guard process === p, let began = startup?.start,
              let limit = startup?.deadline(resuming: sessionId != nil) else { return }
        let remaining = limit - (ProcessInfo.processInfo.systemUptime - began)
        guard remaining > 0 else {
            // One you removed would hold every later start for the full wait.
            // Missing once can be a slow or offline start, so it goes only when the next one misses it too.
            let gone = startup?.gone ?? []
            let twice = gone.intersection(missingBefore)
            if !twice.isEmpty { usuallyUp = usuallyUp?.subtracting(twice) }
            missingBefore = gone.subtracting(twice)
            return settled(stable: false)
        }
        guard let id = startup?.nextPoll() else { return }
        try? write(["type": "control_request", "request_id": id, "request": ["subtype": "mcp_status"]])
        DispatchQueue.main.asyncAfter(deadline: .now() + min(0.3, remaining)) { [weak self] in self?.settle(p) }
    }

    private func connections(_ list: [[String: Any]], poll: Int) {
        guard let began = startup?.start,
              let connected = startup?.observe(list, poll: poll, elapsed: ProcessInfo.processInfo.systemUptime - began)
        else { return }
        if !connected.isEmpty {
            let disabled = usuallyUp?.intersection(tools.offConnections) ?? []
            usuallyUp = connected.union(disabled)
        }
        if !missingBefore.isEmpty { missingBefore = [] }
        settled(stable: true)
    }

    private func settled(stable: Bool) {
        catalogStable = stable
        startup = nil
        guard let m = held else { return }
        held = nil
        do { try submit(m) } catch { onEvents([.turnDone(error: error.localizedDescription)]) }
    }

    /// Answers a tool request. Allowing passes the input back unchanged.
    func answer(_ a: Approval, allow: Bool, note: String? = nil) {
        let response: [String: Any] = allow
            ? ["behavior": "allow", "updatedInput": (try? JSONSerialization.jsonObject(with: a.input)) ?? [:]]
            : ["behavior": "deny", "message": note.map { "The user said no. Instead: \($0)" } ?? "The user said no."]
        try? write(["type": "control_response", "response": ["subtype": "success", "request_id": a.id, "response": response]])
    }

    /// Harness's browser, terminal and sessions tools, asked over this pipe: the answer goes back as a control response.
    private func toolMessage(_ requestId: String, _ r: [String: Any]) {
        let server = r["server_name"] as? String ?? ""
        let message = r["message"] as? [String: Any] ?? [:]
        let respond: ([String: Any]) -> Void = { [weak self] mcp in
            DispatchQueue.main.async {
                try? self?.write(["type": "control_response", "response": ["subtype": "success", "request_id": requestId, "response": ["mcp_response": mcp]]])
            }
        }
        guard message["id"] != nil else { return respond(["jsonrpc": "2.0", "result": [:] as [String: Any]]) }
        ToolServer.handle(message, session: chatId, kind: server.replacingOccurrences(of: "harness-", with: ""), reply: respond)
    }

    static func wireLine(_ obj: [String: Any]) throws -> Data {
        // Claude receives MCP tool schemas via control responses. Use stable key
        // order across launches, including each nested JSON Schema object.
        let options: JSONSerialization.WritingOptions = obj["type"] as? String == "control_response" ? [.sortedKeys] : []
        var line = try JSONSerialization.data(withJSONObject: obj, options: options)
        line.append(0x0A)
        return line
    }

    private func write(_ obj: [String: Any]) throws {
        try input?.write(contentsOf: Self.wireLine(obj))
    }

    /// Stops the current turn the way Claude Code does: an interrupt request, so what was written stays
    /// and the session stays open. If Claude doesn't answer it, fall back to stopping the process.
    func stop() {
        recovering = false
        guard let p = process else { return }
        // Not sent yet, so there's nothing to interrupt.
        if held != nil { held = nil; unread = returning; returning = []; return onEvents([.turnDone(error: nil)]) }
        interrupt(p)
        interrupting = true
    }

    private func interrupt(_ p: Process) {
        control(["subtype": "interrupt"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.process === p, self.interrupting || self.recovering else { return }
            p.interrupt()
        }
    }

    /// The reply needs a tool this chat opened without. End it quietly and carry on with everything connected.
    private func connectMissedTool(_ p: Process) {
        guard connectorsDeferred, turnOpen, !interrupting, !recovering, sessionId != nil else { return }
        recovering = true
        onEvents([.activity("Connecting your tools")])
        interrupt(p)
    }

    private func recover() {
        recovering = false
        let left = steers; steers = []
        shutdown()
        returning = unread + left.flatMap(\.content)
        do {
            try start(deferConnectors: false)
            let content: [[String: Any]] = [["type": "text", "text": MissedTool.resume]] + returning
            unread = []
            left.forEach { $0.heard(true) }
            extraBytes = MissedTool.resume.utf8.count
            let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
            // A new thread wouldn't know what it was carrying on with.
            lastMessage = ["type": "user", "message": ["role": "user", "content": request + returning]]
            if settling { hold(message) } else { try submit(message) }
        } catch { unread = returning; returning = []; onEvents([.turnDone(error: error.localizedDescription)]) }
    }
    private(set) var interrupting = false

    /// A control request to the running process. Nothing to do when none is running: the next start uses the new values.
    private func control(_ request: [String: Any], id: String = UUID().uuidString) {
        guard process?.isRunning == true else { return }
        try? write(["type": "control_request", "request_id": id, "request": request])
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
        deferredThread = nil
        briefing.rewound(sessionId)
        if mark == nil { sessionId = nil }
        resumeAt = mark
    }

    func shutdown() {
        briefing.sessionToolsReady = false
        idleClose?.cancel()
        if process?.isRunning == true { process?.terminate() }
        process = nil
        recovering = false
        hinted = false
        connectorsDeferred = false
        input = nil
        turnOpen = false
        startup = nil; held = nil
        waitForRead?.cancel()
    }

    static func launchEnvironment(_ inherited: [String: String], executable: URL, folder: URL) -> [String: String] {
        var env = inherited
        // Changing Process.currentDirectoryURL alone leaves Meldryn's PWD in
        // the environment. Relative paths should always start in this chat.
        env["PWD"] = folder.resolvingSymlinksInPath().path
        env["PATH"] = "\(executable.deletingLastPathComponent().path):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        return env
    }

    private func start(deferConnectors: Bool = false) throws {
        briefing.sessionToolsReady = false
        guard let exe = program else { throw EngineError.notInstalled }
        if !readOnly { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--include-partial-messages", "--replay-user-messages", "--model", model, "--effort", effort,
                    "--permission-mode", readOnly ? "dontAsk" : access.rawValue, "--permission-prompt-tool", "stdio",
                    "--append-system-prompt", briefing.launchNote(), "--thinking-display", "summarized"]
        if readOnly {
            try ClaudeSessions().checkReadPolicy()
            args += ClaudeSessions.readOptions + ["--settings", #"{"disableAllHooks":true,"autoMemoryEnabled":false}"#]
        } else {
            args += ["--disallowedTools", (["CronCreate", "CronDelete", "CronList", "ScheduleWakeup"] + tools.disallowed).joined(separator: ","),
                     "--settings", tools.settings]
        }
        if let sessionId {
            args += ["--resume", sessionId]
            // Claude Code's own rewind: a copy of the conversation up to that reply.
            if let at = resumeAt { args += ["--resume-session-at", at, "--fork-session"] }
        }
        args += Self.extraArgs
        if deferConnectors {
            args.append("--strict-mcp-config")
        } else if !readOnly, let chatId {
            args += ToolServer.claudeArgs(for: chatId)
        }
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.currentDirectoryURL = folder
        var env = Self.launchEnvironment(ProcessInfo.processInfo.environment, executable: exe, folder: folder)
        if deferConnectors { env["ENABLE_CLAUDEAI_MCP_SERVERS"] = "false" }
        p.environment = env
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        let usage = ClaudeStreamUsage()
        var missed = MissedTool()
        ProviderOutput().follow(stdout, process: p) { [weak self, weak p] rows, ended in
            guard let self, let p else { return }
            if deferConnectors {
                rows.forEach { missed.observe($0) }
                if missed.ready { DispatchQueue.main.async { if self.process === p { self.connectMissedTool(p) } } }
            }
            self.consume(rows, from: p, usage: usage, ended: ended)
        }
        briefing.opening(new: sessionId == nil)
        try p.run()
        process = p
        asked = false
        openedFull = access == .full
        effortWaiting = false
        connectorsDeferred = deferConnectors
        deferredThread = deferConnectors ? sessionId : nil
        input = stdin.fileHandleForWriting
        // Safe mode uses strict MCP isolation and must never change
        // the connection history of a regular chat in the same folder.
        catalogStable = nil
        startup = nil
        if !readOnly && !deferConnectors && (sessionId != nil || program == Self.executable) {
            startup = ClaudeToolStartup(expected: usuallyUp ?? [], disabled: tools.offConnections)
            settle(p)
        }
    }

    private func consume(_ rows: [[String: Any]], from p: Process, usage: ClaudeStreamUsage, ended: Bool) {
        var events: [EngineEvent] = [], read: [String] = []
        for obj in rows {
            if obj["type"] as? String == "control_request", let r = obj["request"] as? [String: Any], r["subtype"] as? String == "mcp_message" {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.process === p else { return }
                    self.toolMessage(obj["request_id"] as? String ?? "", r)
                }
                continue
            }
            if obj["type"] as? String == "control_response", let r = obj["response"] as? [String: Any],
               let id = r["request_id"] as? String, id.hasPrefix("effort-") {
                guard r["subtype"] as? String == "success" else { continue }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.process === p, id == "effort-\(self.efforts)" else { return }
                    self.effortWaiting = false
                }
                continue
            }
            if obj["type"] as? String == "control_response", let r = obj["response"] as? [String: Any],
               let id = r["request_id"] as? String, id.hasPrefix("settle-"), let number = Int(id.dropFirst(7)) {
                guard r["subtype"] as? String == "success",
                      let list = (r["response"] as? [String: Any])?["mcpServers"] as? [[String: Any]] else { continue }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.process === p else { return }
                    self.connections(list, poll: number)
                }
                continue
            }
            if obj["type"] as? String == "user", obj["isReplay"] as? Bool == true {
                if let id = obj["uuid"] as? String { read.append(id.lowercased()) }
                continue
            }
            usage.observe(obj)
            events += Self.parse(obj, folder: folder, stream: usage)
        }
        if ended, let partial = usage.finish() { events.append(.turnTokens(partial)) }
        guard ended || !events.isEmpty || !read.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.process === p else { return }
            var events = events
            for id in read {
                guard let i = self.steers.firstIndex(where: { $0.id == id }) else { continue }
                let s = self.steers.remove(at: i)
                if self.steers.isEmpty { self.waitForRead?.cancel() }
                s.heard(true)
            }
            // Opened ahead of your message and closed again: there is no reply to end, and the message still to come
            // starts it afresh, in a new thread if the saved one is gone.
            let lost = events.contains { if case .lostThread = $0 { true } else { false } }
            if !self.asked, ended || lost {
                self.shutdown()
                if lost {
                    self.sessionId = nil
                    self.lostEarly = true
                    self.onEvents([.lostThread])
                }
                return
            }
            let recover = self.recovering && (ended || events.contains { if case .turnDone = $0 { true } else { false } })
            if recover {
                events.removeAll { switch $0 { case .turnDone, .exited: true; case let .turnTokens(t): t.total == 0; default: false } }
                if !events.isEmpty { self.onEvents(events) }
                return self.recover()
            }
            if ended {
                self.process = nil
                self.startup = nil
                if self.held != nil { self.held = nil; self.unread = self.returning; self.returning = [] }
                self.input = nil
                self.waitForRead?.cancel()
                self.turnOpen = false
                self.unread += self.steers.flatMap(\.content)
                self.steers = []
            }
            if self.interrupting {
                events.removeAll { if case let .turnTokens(t) = $0 { t.total == 0 } else { false } }
            }
            if ended && !events.contains(where: { if case .turnDone = $0 { true } else { false } }) { events.append(.exited) }
            if let i = events.firstIndex(where: { if case .turnDone = $0 { return true }; return false }) {
                if self.holdEnd(events[i]) { events.remove(at: i) } else { self.turnOpen = false }
            }
            guard !events.isEmpty else { return }
            // Work that answers later (a message to another session, a helper or command in the background)
            // keeps the process up, so its reply can still arrive.
            for case let .step(s) in events where ["SendMessage", "Agent", "Task", "Monitor"].contains(s.tool) || s.detail?.contains("run_in_background") == true {
                self.expectingReplies = true
            }
            // The saved thread is gone: start a new one that has the chat so far, and send the message again.
            if events.contains(where: { if case .lostThread = $0 { return true }; return false }), var message = self.lastMessage {
                let deferred = self.connectorsDeferred
                self.lastMessage = nil
                self.sessionId = nil
                self.shutdown()
                if var m = message["message"] as? [String: Any], var content = m["content"] as? [[String: Any]] {
                    if let recap = self.recap?(), !recap.isEmpty {
                        content.insert(["type": "text", "text": recap], at: 0)
                        self.extraBytes += recap.utf8.count
                    }
                    m["content"] = content; message["message"] = m
                }
                do {
                    try self.start(deferConnectors: deferred && !self.readOnly)
                    if self.settling { self.hold(message) } else { try self.submit(message) }
                    self.onEvents([.lostThread])
                }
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

    static func parse(_ d: [String: Any], folder: URL? = nil, stream: ClaudeStreamUsage? = nil) -> [EngineEvent] {
        switch d["type"] as? String {
        case "system":
            if d["subtype"] as? String == "init", let id = d["session_id"] as? String {
                var info = SetupInfo()
                info.connections = (d["mcp_servers"] as? [[String: Any]] ?? []).compactMap {
                    guard let n = $0["name"] as? String else { return nil }
                    return .init(name: (n.components(separatedBy: ":").last ?? n).replacingOccurrences(of: "claude.ai ", with: ""), status: $0["status"] as? String ?? "", id: n)
                }
                info.toolCount = (d["tools"] as? [Any])?.count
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
            // Claude Code's own answer to a command (/context, /cost): it comes whole, not streamed. Failures come this
            // way too, and are shown from the end of the turn instead.
            if (d["message"] as? [String: Any])?["model"] as? String == "<synthetic>", d["error"] == nil || d["error"] is NSNull, d["isApiErrorMessage"] as? Bool != true {
                let said = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n\n")
                if !said.isEmpty, said != "No response requested." { out += [.textBlock, .text(said)] }
            }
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
                return .stepResult(id: id, output: Step.kept(text), failed: r["is_error"] as? Bool ?? false, image: image)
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
            let summary = SessionTools.letter(tool, input) ?? (tool == "Artifact" ? ((input["title"] ?? input["description"]) as? String ?? "A page, private to you")
                : (input["command"] as? String) ?? (input["file_path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
                ?? (input["url"] as? String) ?? (r["description"] as? String) ?? tool)
            return [.approval(Approval(id: id, tool: tool, summary: summary, input: (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8),
                                       why: tool == "Bash" ? input["description"] as? String : nil,
                                       action: folder.flatMap { RuleAction.make(tool, input, folder: $0) }))]
        case "control_cancel_request":
            if let id = d["request_id"] as? String { return [.approvalCancelled(id)] }
        case "rate_limit_event":
            guard let info = d["rate_limit_info"] as? [String: Any],
                  let windows = info["unifiedWindows"] as? [String: Any] else { return [] }
            let five = windows["five_hour"] as? [String: Any], week = windows["seven_day"] as? [String: Any]
            var warn: [EngineEvent] = []
            if info["status"] as? String == "allowed_warning" {
                for (name, w) in [("5-hour", five), ("weekly", week)] {
                    guard let at = w?["resetsAt"] as? Double,
                          let notice = UsageNotice(.claude, window: name, used: w?["utilization"] as? Double,
                                                   resetsAt: Date(timeIntervalSince1970: at)) else { continue }
                    warn.append(.usageNotice(notice))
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
            if let use = (stream ?? ClaudeStreamUsage()).finish(d) { spent = [.turnTokens(use)] }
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
                // "Figma · get screenshot"
                if s.kind == .other, s.title.hasSuffix(" · " + server), let app = WorkSummary.app(name) {
                    s.title = app + " · " + (action.components(separatedBy: ".").last ?? action).replacingOccurrences(of: "_", with: " ")
                }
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
        case "list_sessions": return "Looked through your sessions"
        case "read_session": return "Read " + SessionTools.target(input)
        case "ask_session": return "Sent a message to " + SessionTools.target(input)
        case "check_reply": return "Waited for the answer"
        default:
            let words = a.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst() + (server.isEmpty ? "" : " · " + server.replacingOccurrences(of: "claude.ai ", with: ""))
        }
    }

    /// What this app can show, so replies use it. Markdown renders fully; charts come from a small JSON block.
    /// Everything Harness adds to a model's instructions: how this app shows things, how to schedule,
    /// and the user's own instructions from Settings.
    static var systemNote: String { systemNote(app: Told.app) }

    static func systemNote(app: String) -> String {
        var note = app
        let mine = UserProfile.instructions()
        if !mine.isEmpty { note += "\n\nThe user's own instructions, for every chat:\n" + mine }
        return note + "\n\n" + SharedMemory.shared.note
    }

    static let scheduleNote = """
    Offer reminders and timed tasks in a sentence and user-confirmed schedule block. No tools, scripts, cron or calendar.
    ```schedule
    {"title":"Call","at":"2026-12-14T15:30","repeat":"once"}
    ```
    Local at. Repeat once/hourly/daily/weekdays/weekly. Omit prompt for reminders. Add self-contained prompt for fresh-chat tasks. Monitor here from now without at, every 15 minutes/every 30 minutes/hourly. Report changes only.
    ```schedule
    {"title":"Build","prompt":"Check build","repeat":"every 15 minutes","here":true}
    ```
    """

    static let displayNote = """
    User scope always comes first, including format, read-only and no tools. For file work, use named paths directly relative to the working directory. Reuse reads unless stale or a tool requires a fresh read. Batch safe independent reads, expand as needed, wait over polling. Keep detail, verification, approvals and safeguards.
    Markdown tables, labeled fences, verified absolute links, expected results and how to try. Match the result: link live localhost (keep running), pages or video files. Images only: ![alt](/absolute/path.png). Retina images: verify ≥2x pixels, never upscale. Figma download_assets defaultScale 2, web scale 2, split long pages.
    Chart useful comparisons. Use this inline format for all charts, including missing ones. No chart tools, files, ASCII or publishing. Label examples, include key numbers. Artifact for interactive pages. Bar/line/area, ≤4 series.
    ```chart
    {"type":"bar","title":"Sales","unit":"USD","x":["A"],"series":[{"name":"Total","values":[3]}]}
    ```
    """

    /// Historic context can mention charts, images, and dates. Only the current
    /// request should trigger a reminder. The original payload still goes in full.
    static func currentRequest(_ text: String) -> String {
        var request = text[...]
        for tag in ["full_outputs", "earlier_chat", "conversation_so_far", "missed"] {
            if request.hasPrefix("<\(tag)>"), let end = request.range(of: "</\(tag)>", options: .backwards) {
                request = request[end.upperBound...].drop(while: \.isWhitespace)
            }
        }
        if request.hasPrefix("<collaboration>"), let user = request.range(of: "\nUser: ", options: .backwards),
           let end = request.range(of: "\n</collaboration>", options: .backwards), user.upperBound <= end.lowerBound {
            request = request[user.upperBound..<end.lowerBound]
        }
        // ChatMessage.forModel wraps a quoted reply before the new question.
        if request.hasPrefix("Replying to "), let line = request.firstIndex(of: "\n"),
           request[..<line].hasSuffix(" message:"), request[line...].hasPrefix("\n> "),
           let end = request[line...].range(of: "\n\n"), end.upperBound < request.endIndex {
            request = request[end.upperBound...]
        }
        return String(request)
    }

    // Claude's Read tool takes an absolute path. Resolve a direct request
    // lexically, without probing the file, attaching its contents or granting access.
    private static func readHint(_ request: String, in workspace: URL) -> String? {
        let fileRequest = #/
            ^\s* (?i: (?:please\s+)? (?:read|inspect|review) \s+ (?:only\s+)? (?:the\s+file\s+)? )
            \x60? (?:\./)? ( (?:[\w-]+/)* [\w-]+ (?:\.[\w-]+)+ ) \x60? (?=[.,:;]?(?:\s|$))
            /#
        guard let match = request.firstMatch(of: fileRequest),
              workspace.path.range(of: #"^[\p{L}\p{N} _./-]+\z"#, options: .regularExpression) != nil else { return nil }
        let path = workspace.appendingPathComponent(String(match.1)).path
        guard path.utf8.count <= 384 else { return nil }
        return "If authorized, try Read directly on \"\(path)\" before searching. Location unverified."
    }

    static func reminder(for text: String, includeChart: Bool = true, workspace: URL? = nil,
                         sourceTask: Bool = false) -> String? {
        let request = currentRequest(text)
        var notes: [String] = []
        if let workspace,
           request.range(of: #"(?i)\b(no tools?|without tools?|do not use tools?|don['’]t use tools?)\b"#, options: .regularExpression) == nil {
            if let hint = readHint(request, in: workspace) {
                notes.append(hint)
            } else if sourceTask {
                notes.append("If permitted, prefer parallel Read calls for named source files so Edit can reuse fresh reads. Follow the user's tool choices.")
            }
        }
        if let picture = imageGuidance(request) { notes.append(picture) }
        if wantsTime(request) { notes.append(localTime) }
        if includeChart && wantsChart(request) { notes.append(chartInstruction) }
        return notes.isEmpty ? nil : "<system-reminder>\(notes.joined(separator: "\n"))</system-reminder>"
    }

    /// The standing note loses to a long chat that made charts another way, so a message about a chart
    /// carries a short reminder too, the way Claude Code adds its own system reminders.
    static func wantsChart(_ text: String) -> Bool {
        text.range(of: #"chart|\bgraph(s|ing|ed)?\b|plot|visuali[sz]|can.?t see|don.?t see|not showing|doesn.?t show"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    private static let chartInstruction = "Use inline ```chart JSON (type,title,unit,x,series[{name,values}]). No chart tools or files. Link other work."

    /// Asked for pictures: said again with the message, because a long chat tends to repeat how it did it before.
    static func wantsPicture(_ text: String) -> Bool {
        text.range(of: #"screen ?shots?|\bpictures?\b|\bimages?\b|preview|mock-?ups?|\bre-?send\b|blurry|low quality|show me|let me see|what (it|they|that) looks? like"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    // "Show me", "preview" and "resend" alone don't specify a medium.
    static func imageGuidance(_ request: String) -> String? {
        guard wantsPicture(request),
              request.range(of: #"(?i)\b(?:screen ?shots?|pictures?|images?|mock-?ups?|blurry)\b"#, options: .regularExpression) != nil,
              request.range(of: #"(?i)\b(?:no|without|skip|instead of|not|don['’]t (?:send|use|show)) (?:an? |any )?(?:screen ?shots?|pictures?|images?)\b"#, options: .regularExpression) == nil else { return nil }
        return pictureInstruction
    }
    private static let pictureInstruction = """
    For requested images only, embed ![alt](/absolute/path.png). Re-export on resend. Verify 2x pixels. Figma download_assets defaultFormat "png" defaultScale 2. No previews or expiring links. Web scale 2.
    """

    /// The time, with a message that's about time. In the standing instructions it would go stale while the app is
    /// open, and change them at every launch, which makes the model read the whole chat again at full price.
    static func wantsTime(_ text: String) -> Bool {
        text.range(of: #"\bremind|\bschedul|\btimer|\balarm|\btoday\b|\btonight\b|\btomorrow\b|\blater\b|what time|\bin (a|an|\d+) ?(min|hour|day|week)|\bevery (\d+ )?(min|hour|day|morning|evening|week|mon|tue|wed|thu|fri|sat|sun)|\bat \d{1,2}(:\d\d|\s?[ap]m)|\b(on|next|this) (mon|tue|wed|thu|fri|sat|sun|week|month)|\bcheck (back|again|in on)|\bwatch\b|keep an eye"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    private static var localTime: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEEE yyyy-MM-dd'T'HH:mm"
        return "User time \(f.string(from: Date()))."
    }
    static var timeNote: String { "<system-reminder>\(localTime)</system-reminder>" }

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
        default: return name.isEmpty ? "On it" : "Using \(WorkSummary.app(name) ?? name)"
        }
    }
}

enum EngineError: LocalizedError {
    case notInstalled
    var errorDescription: String? { "Claude Code isn't installed. Install it, sign in once in Terminal, then try again." }
}

enum Titler {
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

/// Claude sends cumulative snapshots per model message, then a result for the
/// whole turn. Retain the snapshots only until a usable result supersedes them.
final class ClaudeStreamUsage {
    private var calls: [String: TokenUse] = [:]
    private var active: [String: String] = [:]
    private var seenText = false
    private var compacted = false
    private var lifetime: TokenUse?

    func observe(_ row: [String: Any]) {
        guard row["isReplay"] as? Bool != true else { return }
        if row["subtype"] as? String == "compact_boundary" { compacted = true }
        let parent = row["parent_tool_use_id"] as? String ?? ""
        let stream = row["event"] as? [String: Any]
        let event = stream?["type"] as? String
        if event == "content_block_delta" { seenText = true }
        if event == "message_delta", let usage = stream?["usage"] as? [String: Any],
           let id = active[parent], var use = calls[id] {
            // output_tokens is cumulative. A delta may omit the original input.
            if let output = usage["output_tokens"] as? Int { use.written = max(use.written, output) }
            calls[id] = use
            return
        }
        guard event == "message_start" || row["type"] as? String == "assistant",
              let message = (stream ?? row)["message"] as? [String: Any], message["model"] as? String != "<synthetic>",
              let u = message["usage"] as? [String: Any] else { return }
        let id = message["id"] as? String ?? (event == "message_start" ? UUID().uuidString : active[parent] ?? UUID().uuidString)
        active[parent] = id
        var use = TokenUse(claude: u)
        if let earlier = calls[id] {
            let output = max(use.written, earlier.written)
            if use.read < earlier.read { use = earlier }
            use.written = output
        }
        if use.total > 0 { calls[id] = use }
    }

    /// A result leaves out the compaction's own call. The thread's running total has it, but
    /// a resumed thread starts with its history, so only a difference can be charged.
    func finish(_ row: [String: Any]? = nil) -> TokenUse? {
        let now = (row?["modelUsage"] as? [String: [String: Any]])?.values.map {
            TokenUse(claude: ["input_tokens": $0["inputTokens"] as Any, "output_tokens": $0["outputTokens"] as Any,
                              "cache_read_input_tokens": $0["cacheReadInputTokens"] as Any,
                              "cache_creation_input_tokens": $0["cacheCreationInputTokens"] as Any])
        }.reduce(TokenUse(), +)
        defer { lifetime = now ?? lifetime; compacted = false }
        var use = measured(row)
        guard compacted else { return use }
        if let now, let lifetime, var spent = CodexUsage.delta(now, lifetime),
           spent.read >= use?.read ?? 0, spent.written >= use?.written ?? 0, spent.total > 0 {
            spent.partial = use?.partial
            return spent
        }
        guard use?.total ?? 0 > 0 else { return nil }
        use?.partial = true
        return use
    }

    private func measured(_ row: [String: Any]?) -> TokenUse? {
        defer { calls.removeAll(); active.removeAll(); seenText = false }
        let streamed = calls.values.reduce(TokenUse(), +)
        if let raw = row?["usage"] as? [String: Any], raw["input_tokens"] is Int, raw["output_tokens"] is Int {
            let final = TokenUse(claude: raw)
            if final.total > 0 && final.read >= streamed.read && final.written >= streamed.written { return final }
            if final.total == 0 && streamed.total == 0 && !seenText && row?["is_error"] as? Bool == false { return final }
            if final.total > 0 {
                var best = final.read >= streamed.read ? final : streamed
                best.written = max(final.written, streamed.written)
                best.partial = true
                return best
            }
        }
        var fallback = streamed
        guard fallback.total > 0 else { return nil }
        fallback.partial = true
        return fallback
    }
}
