import AppKit
import Foundation
import Observation

/// Owns the sessions, saves them, and runs each one's engine.
@Observable
final class AppModel {
    static let shared = AppModel()

    var sessions: [Session] = []
    var selectedId: UUID?
    var schedules: [ScheduledTask] = []
    var showSchedules = false
    /// Harness opens in the background at a task's time when it's closed (a launchd agent).
    var runWhenClosed = UserDefaults.standard.bool(forKey: "runWhenClosed") {
        didSet { UserDefaults.standard.set(runWhenClosed, forKey: "runWhenClosed"); updateWake() }
    }
    @ObservationIgnored var lastNotification: (title: String, body: String)?
    var editing: ScheduledTask?
    var claudeUsage: Usage?
    var gptUsage: Usage?
    var grokUsage: Usage?
    @ObservationIgnored private var limitsRead = Date.distantPast
    var search = ""
    var showDetails = UserDefaults.standard.object(forKey: "showDetails") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showDetails, forKey: "showDetails") }
    }

    @ObservationIgnored private let dir: URL
    @ObservationIgnored let scratch: URL
    @ObservationIgnored var reviewers: [UUID: any ModelEngine] = [:]   // running reviews, by review id

    var selected: Session? { sessions.first { $0.id == selectedId } }

    var defaultModel: String {
        get { UserDefaults.standard.string(forKey: "defaultModel") ?? "sonnet" }
        set { UserDefaults.standard.set(newValue, forKey: "defaultModel") }
    }
    var defaultEffort: String {
        get { UserDefaults.standard.string(forKey: "defaultEffort") ?? "medium" }
        set { UserDefaults.standard.set(newValue, forKey: "defaultEffort") }
    }

    /// Claude Code's / commands and skills, kept across launches so the menu works before the first message.
    var commands: [SlashCommand] = []
    var gptCommands: [SlashCommand] = []      // GPT's skills, as Codex lists them
    var signingIn: Set<String> = []           // connections waiting on a browser sign-in
    var panelTab: PanelTab = .overview        // the side panel's page
    /// The side panel's width, which you set by dragging its edge.
    var panelWidth: Double = UserDefaults.standard.object(forKey: "panelWidth") as? Double ?? 360 {
        didSet { UserDefaults.standard.set(panelWidth, forKey: "panelWidth") }
    }
    /// Opens a page of the side panel: Browser, Terminal or Changes.
    func openPanel(_ tab: PanelTab) { showDetails = true; panelTab = tab }
    var changesFile: String?                  // the file open in Changes
    var staleReload: [UUID: Date] = [:]       // when each chat last restarted Claude to pick up sign-ins
    var grokCommands: [SlashCommand] = []     // Grok's commands and skills, as Grok Build lists them
    /// A company's plan limits, when its tool reports them (Grok Build doesn't, outside its own app).
    func usage(for p: Provider) -> Usage? { p == .openai ? gptUsage : p == .claude ? claudeUsage : grokUsage }

    /// Reads each plan's limits from its own tool. At launch, when you come back to the app, and every
    /// 5 minutes while it's open; never more than once a minute.
    func refreshLimits(force: Bool = false) {
        guard force || Date().timeIntervalSince(limitsRead) > 60 else { return }
        limitsRead = Date()
        func keep(_ u: Usage, _ key: String) { if let d = try? JSONEncoder().encode(u) { UserDefaults.standard.set(d, forKey: key) } }
        Limits.claude { [weak self] u in guard u.fiveHour != nil || u.weekly != nil else { return }; self?.claudeUsage = u; keep(u, "claudeUsage") }
        Limits.gpt { [weak self] u in guard u.fiveHour != nil || u.weekly != nil else { return }; self?.gptUsage = u; keep(u, "gptUsage") }
        Limits.grok { [weak self] u in guard u.weekly != nil else { return }; self?.grokUsage = u; keep(u, "grokUsage") }
    }
    func commands(for p: Provider) -> [SlashCommand] { p == .openai ? gptCommands : p == .grok ? grokCommands : commands }

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Harness")
        dir = support.appendingPathComponent("Sessions")
        scratch = support.appendingPathComponent("Scratch")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = UserDefaults.standard.data(forKey: "claudeCommands"), let pairs = try? JSONDecoder().decode([[String]].self, from: data) {
            commands = pairs.compactMap { $0.count == 2 ? SlashCommand(name: $0[0], detail: $0[1]) : nil }
        }
        if let data = UserDefaults.standard.data(forKey: "claudeUsage") {
            claudeUsage = try? JSONDecoder().decode(Usage.self, from: data)
        }
        if let data = UserDefaults.standard.data(forKey: "gptUsage") {
            gptUsage = try? JSONDecoder().decode(Usage.self, from: data)
        }
        if let data = UserDefaults.standard.data(forKey: "grokUsage") {
            grokUsage = try? JSONDecoder().decode(Usage.self, from: data)
        }
        load()
        loadSchedules()
        if ProcessInfo.processInfo.environment["HARNESS_NO_LIMITS"] == nil {
            refreshLimits(force: true)
            Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { if NSApp.isActive { self?.refreshLimits() } }
            }
        }
        // Back from the browser: a connection signed in elsewhere reaches Claude when it next starts.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadStaleConnections(); self?.refreshLimits() }
        }
    }

    // MARK: Sessions

    private func load() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        sessions = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(SessionRecord.self, from: Data(contentsOf: $0)) }
            .map(Session.init(record:))
            .sorted { $0.updated > $1.updated }
        selectedId = sessions.first?.id
    }

    /// Writes the chat off the main thread, in order, so a long chat never stalls the window.
    func save(_ s: Session) {
        let url = dir.appendingPathComponent("\(s.id.uuidString).json")
        let record = s.record
        Self.saveQueue.async {
            if let data = try? JSONEncoder().encode(record) { try? data.write(to: url, options: .atomic) }
        }
    }
    static let saveQueue = DispatchQueue(label: "harness.save", qos: .utility)

    @discardableResult
    func newSession() -> Session {
        if let empty = sessions.first(where: { $0.messages.isEmpty && !$0.isWorking }) {
            select(empty)
            return empty
        }
        let s = Session(record: SessionRecord(id: UUID(), title: "New session", updated: Date(), messages: [],
                                              claudeSessionId: nil, model: defaultModel, effort: defaultEffort,
                                              folder: scratch.path, unread: false))
        s.access = Access(rawValue: UserDefaults.standard.string(forKey: "defaultAccess") ?? "") ?? .ask
        sessions.insert(s, at: 0)
        select(s)
        return s
    }

    func select(_ s: Session) {
        // A new chat you left without writing anything goes away, as in ChatGPT and Claude.
        for other in sessions where other.id != s.id && other.messages.isEmpty && !other.isWorking && other.queued.isEmpty {
            delete(other)
        }
        selectedId = s.id
        showSchedules = false
        // Opening a chat starts its tool, so the first message doesn't wait for it.
        let id = s.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.selectedId == id else { return }
            self.prewarm(s)
        }
        if s.unread { s.unread = false; save(s) }
    }

    func delete(_ s: Session) {
        s.engine?.shutdown()
        s.engines.values.forEach { $0.shutdown() }
        let url = dir.appendingPathComponent("\(s.id.uuidString).json")
        Self.saveQueue.async { try? FileManager.default.removeItem(at: url) }   // after any save still queued
        sessions.removeAll { $0.id == s.id }
        if selectedId == s.id { selectedId = sessions.first?.id }
    }

    /// "/pstack:bro make it short" → the bro skill, when it's one Claude Code has.
    static func command(in text: String, known: [SlashCommand]) -> SlashCommand? {
        guard text.hasPrefix("/"), let word = text.dropFirst().split(separator: " ", maxSplits: 1).first else { return nil }
        return known.first { $0.name == String(word) }
    }

    /// The chat so far, for a model that's joining mid-way (switched from another company's).
    /// What a model gets when it hadn't seen part of the chat, and what of that part it doesn't get:
    /// it reads the words, not the tool work behind them.
    static func handoff(_ msgs: some Collection<ChatMessage>, sent: String, own: ((ChatMessage) -> Bool)? = nil) -> Handoff? {
        let carried = msgs.filter { $0.author != .notice && own?($0) != true }
        let others = carried.filter { $0.author == .claude }
        guard !carried.isEmpty else { return nil }
        var from: [String] = []
        for m in others where !from.contains(m.agent) { from.append(m.agent) }
        let whose = from.count == 1 ? from[0] : "the others"
        let steps = others.flatMap { $0.steps ?? [] }
        func count(_ n: Int, _ one: String, _ many: String) -> String? { n == 0 ? nil : "\(n) \(n == 1 ? one : many)" }
        let commands = steps.filter { $0.kind == .command }.count, reads = steps.filter { $0.kind == .read }.count
        let edits = steps.filter { $0.kind == .edit }.count, webs = steps.filter { $0.kind == .web }.count
        // The summary under each message (see ChatMessage.toolWork) carries these, in short.
        let work: [String] = [
            count(commands, "command with the start of its output", "commands with the start of their output"),
            count(reads, "file read", "files read"), count(edits, "file edit", "file edits"),
            count(webs, "web search", "web searches"),
        ].compactMap { $0 }
        var left: [String?] = [
            commands > 0 ? "full command output" : nil,
            reads > 0 ? "file contents \(whose) read" : nil,
            webs > 0 ? "web page contents" : nil,
            count(steps.filter { $0.image != nil }.count, "screenshot", "screenshots"),
        ]
        for agent in from {
            let secs = others.filter { $0.agent == agent }.compactMap(\.thoughtSeconds).reduce(0, +)
            if secs > 0 { left.append("\(agent)’s thinking (\(secs < 60 ? "\(secs)s" : "\(secs / 60) min"))") }
        }
        left.append(count(carried.filter { $0.author == .you }.flatMap { $0.files ?? [] }.count, "file you attached", "files you attached"))
        return Handoff(from: from, messages: carried.count, tokens: sent.utf8.count / 4, left: left.compactMap { $0 }, work: work.isEmpty ? nil : work, sent: sent)
    }

    static func transcript(_ s: Session, lost: Bool = false) -> String {
        let lines = s.messages.dropLast().compactMap { m -> String? in
            switch m.author {
            case .you: return "User: \(m.forModel)"
            case .claude: return "\(m.modelName ?? "Assistant"): \(m.text)" + (m.toolWork.map { "\n" + $0 } ?? "")
            case .notice: return nil
            }
        }
        let why = lost ? "Your earlier thread for this chat couldn't be reopened, so this is a new one" : "This chat started with another model"
        return "<conversation_so_far>\n\(why); here is everything said so far. Carry on from it.\n\n"
            + lines.joined(separator: "\n\n") + "\n</conversation_so_far>"
    }

    // MARK: Session menu

    func togglePin(_ s: Session) { s.pinned.toggle(); if s.pinned { s.archived = false }; save(s) }
    func toggleArchive(_ s: Session) { s.archived.toggle(); if s.archived { s.pinned = false }; save(s) }
    func markUnread(_ s: Session) { s.unread = true; save(s) }

    func rename(_ s: Session, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        s.title = t; s.titled = true; save(s)
    }

    /// The whole chat as Markdown: who said what, with the model's name on its replies.
    func copyMarkdown(_ s: Session) {
        var out = "# \(s.title)\n"
        for m in s.messages {
            switch m.author {
            case .you: out += "\n**You**\n\n\(m.text)\n"
            case .claude: out += "\n**\(m.modelName ?? s.provider.agent)**\n\n\(m.text)\n"
            case .notice: out += "\n_\(m.text)_\n"
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(out, forType: .string)
    }

    func setModel(_ s: Session, model: String? = nil, effort: String? = nil) {
        if let model, Provider.of(model) != s.provider {
            // Another company's model runs in its own tool. It starts fresh, and the next message
            // brings the chat so far, so it carries on where the other left off.
            s.engine?.shutdown(); s.engine = nil; s.claudeSessionId = nil
            s.model = model
            if !ModelChoice.efforts(for: model).contains(where: { $0.0 == s.effort }) { s.effort = "medium" }
            if s.messages.contains(where: { $0.author != .notice }) {
                s.carryOver = true
                s.messages.append(ChatMessage(author: .notice, text: "Switched to \(ModelChoice.displayName(nil, fallback: model)) · it has the chat so far"))
            }
        } else if let model { s.model = model; s.engine?.model = model }
        if let effort { s.effort = effort; s.engine?.effort = effort }
        save(s)
    }

    func chooseFolder(for s: Session) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use this folder"
        panel.message = "Claude works inside this folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        s.folder = url
        if s.messages.isEmpty, let t = ToolChoice.forFolder(url.path) { s.tools = t; (s.engine as? ClaudeEngine)?.tools = t }
        s.engine?.shutdown()
        s.engine?.folder = url
        save(s)
    }

    /// Quitting mid-reply keeps what came in so far, marked Stopped, instead of losing it.
    func shutdownAll() {
        // Messages still waiting are saved with the chat and wait for you next time.
        for s in sessions where s.isWorking { finish(s, error: nil, stopped: true) }
        sessions.forEach { $0.engine?.shutdown(); $0.engines.values.forEach { $0.shutdown() } }
    }

    // MARK: Turns

    /// Sends now, or queues it if the model is busy.
    /// What Claude sees in this chat, from the next message. Kept as the start for new chats.
    func setTools(_ s: Session, _ t: ToolChoice) {
        s.tools = t
        ToolChoice.last = t
        (s.engine as? ClaudeEngine)?.tools = t
        s.engines.values.forEach { ($0 as? ClaudeEngine)?.tools = t }
        save(s)
    }

    func setAccess(_ s: Session, _ a: Access) {
        s.access = a
        s.engine?.access = a
        save(s)
    }

    /// Your answer to a waiting tool request.
    func answer(_ a: Approval, in s: Session, allow: Bool, forSession: Bool = false, note: String? = nil) {
        if allow && forSession {
            s.allowedThisSession.insert(s.allowKey(a.tool))
            save(s)
            // Anything else already waiting that this covers goes through too.
            for other in s.approvals where other.id != a.id && s.allowKey(other.tool) == s.allowKey(a.tool) {
                s.approvals.removeAll { $0.id == other.id }
                s.engine?.answer(other, allow: true)
            }
        }
        s.approvals.removeAll { $0.id == a.id }
        s.engine?.answer(a, allow: allow, note: note)
        if case let .working(since, _) = s.state { s.state = .working(since: since, activity: allow ? "On it" : "Working it out") }
    }

    // MARK: Edit and branch, as in Claude and ChatGPT. The model's own thread goes back too,
    // through each tool's rewind, so it never remembers the words you took back.

    /// The reply before a message, which the model rewinds to. nil: the message starts the chat.
    private func before(_ i: Int, in s: Session) -> ChatMessage? { s.messages[..<i].last { $0.author == .claude } }

    func canEdit(_ m: ChatMessage, in s: Session) -> Bool {
        guard m.author == .you, !s.isWorking, !s.isCollab, let i = s.messages.firstIndex(where: { $0.id == m.id }) else { return false }
        guard let prev = before(i, in: s) else { return true }
        return s.provider == .grok || prev.mark != nil
    }

    /// Takes the chat back to before your message and gives you its words and files to change.
    func edit(_ m: ChatMessage, in s: Session) -> (String, [URL])? {
        guard canEdit(m, in: s), let i = s.messages.firstIndex(where: { $0.id == m.id }) else { return nil }
        let prev = before(i, in: s)
        s.engine?.shutdown(); s.engine = nil
        s.resumeAt = prev.map { $0.mark ?? "recap" }
        if prev == nil { s.claudeSessionId = nil }
        s.messages.removeSubrange(i...)
        s.pendingMark = nil
        let files = (m.files ?? []).map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        s.attachments = files
        save(s)
        return (m.text, files)
    }

    func canBranch(_ m: ChatMessage, in s: Session) -> Bool {
        m.author == .claude && !s.isCollab && (m.mark != nil || s.provider == .grok) && s.claudeSessionId != nil
    }

    /// A new chat with everything up to this reply. The model's thread is copied up to the same place.
    func branch(_ m: ChatMessage, in s: Session) {
        guard canBranch(m, in: s), let i = s.messages.firstIndex(where: { $0.id == m.id }) else { return }
        var r = s.record
        r.id = UUID(); r.title = s.title; r.updated = Date()
        r.messages = Array(s.messages[...i]); r.queued = nil; r.attachments = nil; r.reviews = nil
        r.pinned = false; r.archived = false; r.unread = false
        r.resumeAt = m.mark ?? "recap"
        let b = Session(record: r)
        b.titled = true
        sessions.insert(b, at: 0)
        save(b)
        select(b)
    }

    /// Runs your last message again, in place of the last reply.
    /// The model goes back to before your message too, so it answers fresh rather than a second time.
    func retry(_ s: Session) {
        guard !s.isWorking, let last = s.messages.lastIndex(where: { $0.author == .you }) else { return }
        if canEdit(s.messages[last], in: s), let (text, files) = edit(s.messages[last], in: s) {
            s.attachments = []
            send(text, in: s, files: files)
            return
        }
        let text = s.messages[last].text
        s.messages.removeSubrange(last...)
        send(text, in: s)
    }

    func send(_ text: String, in s: Session, files waited: [URL]? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = waited ?? s.attachments
        guard !text.isEmpty || !files.isEmpty else { return }
        if s.isWorking {
            // It waits with its own files, so they go with it and not with whatever you type next.
            s.queued.append(QueuedMessage(text: text, files: files.isEmpty ? nil : files.map(\.path)))
            if waited == nil { s.attachments = [] }
            save(s)
            return
        }
        if s.messages.isEmpty && !s.titled { s.title = Self.title(from: text) }   // a scheduled task keeps its own name
        var mine = ChatMessage(author: .you, text: text, files: files.isEmpty ? nil : files.map(\.path))
        // A reply carries what it quotes; in a collaboration it goes to whoever said it.
        var replyTarget: UUID?
        if let id = s.replying, let quoted = s.messages.first(where: { $0.id == id }) {
            mine.replyTo = id
            mine.quote = quoted.text
            mine.quoteWho = quoted.author == .you ? "your own" : quoted.speaker.map { Provider.of($0).agent } ?? s.provider.agent
            if s.isCollab, let sp = quoted.speaker { replyTarget = s.members.first { $0.model == sp && !$0.once }?.id }
        }
        s.replying = nil
        s.messages.append(mine)
        if waited == nil { s.attachments = [] }
        s.updated = Date()
        moveToTop(s)
        s.state = .working(since: Date(), activity: "Working it out")
        s.live = ""; s.pendingText = ""; s.pendingTokens = 0
        s.liveSteps = []
        s.liveThinking = ""
        s.thoughtSeconds = 0
        s.thinkingSince = nil
        s.liveTokens = 0
        s.liveModelName = ModelChoice.displayName(nil, fallback: s.model)
        if let skill = Self.command(in: text, known: commands(for: s.provider)) {
            var step = Step(id: "skill-\(UUID().uuidString)", kind: .skill, tool: "Skill", title: "Used the \(skill.name.components(separatedBy: ":").last ?? skill.name) skill")
            step.detail = skill.detail.isEmpty ? nil : skill.detail
            step.uses = skill.name
            step.done = true
            s.liveSteps = [step]
        }
        // A collaboration: whoever is up answers, one at a time, each with what it hasn't seen.
        askOnceIfNamed(text, in: s)
        if !s.members.isEmpty {
            let guests = s.members.filter(\.once).map(\.id)
            let named = order(for: text, in: s)
            s.turns = !guests.isEmpty ? guests : replyTarget == nil || !Self.openingTags(text).isEmpty || text.lowercased().contains("@everyone") ? named : [replyTarget!]
            s.hops = 0
            s.carryOver = false
            nextTurn(s, files: files)
            save(s)
            return
        }
        var outgoing = mine.forModel
        if s.carryOver {
            let recap = Self.transcript(s)
            outgoing = recap + "\n\n" + mine.forModel
            s.pendingHandoff = Self.handoff(s.messages.dropLast(), sent: recap)
            s.carryOver = false
            s.leadSeen = nil
        } else if let seen = s.leadSeen, let missed = catchUp(s, before: mine) {
            outgoing = missed + "\n\n" + mine.forModel
            s.pendingHandoff = Self.handoff(s.messages[min(seen, s.messages.count - 1)..<(s.messages.count - 1)], sent: missed)
        }
        // Your files are saved first, so an agent's edits can always be undone.
        checkpointThen(s, who: "Before \(s.provider.agent)", what: text) { [weak self] in
            guard let self, s.isWorking else { return }
            do {
                try self.engine(for: s).send(outgoing, attachments: files)
            } catch {
                self.finish(s, error: error.localizedDescription)
            }
        }
        save(s)
    }

    /// Stops the current reply; the chosen waiting message goes first once it has stopped.
    func sendNow(_ i: Int, in s: Session) {
        guard s.queued.indices.contains(i) else { return }
        // Held after a restart: sending one lets the rest follow in order.
        for j in s.queued.indices { s.queued[j].held = nil }
        let q = s.queued.remove(at: i)
        if !s.isWorking { send(q.text, in: s, files: q.urls); return }
        s.queued.insert(q, at: 0)
        s.stopping = true
        s.engine?.stop()
    }

    func removeQueued(_ i: Int, in s: Session) {
        guard s.queued.indices.contains(i) else { return }
        s.queued.remove(at: i)
        save(s)
    }

    /// Your answers to Claude's question. Folds into the step list as one line.
    func answer(_ q: Question, in s: Session, answers: [String: String]) {
        s.questions.removeAll { $0.id == q.id }
        s.engine?.answer(q, answers: answers)
        if let i = s.liveSteps.lastIndex(where: { $0.tool == "AskUserQuestion" }) {
            s.liveSteps[i].title = q.items.map { "\($0.header.isEmpty ? $0.question : $0.header): \(answers[$0.question] ?? "no preference")" }.joined(separator: " · ")
            s.liveSteps[i].done = true
        }
        if case let .working(since, _) = s.state { s.state = .working(since: since, activity: "Working it out") }
    }

    /// Approve the plan (and choose how much Claude may then do alone), or send it back.
    func answer(_ p: PlanRequest, in s: Session, approve: Bool, then mode: Access = .ask, note: String? = nil) {
        s.plans.removeAll { $0.id == p.id }
        s.engine?.answer(p, approve: approve, then: approve ? mode : nil, note: note)
        if approve { s.access = mode; save(s) }
        if let i = s.liveSteps.lastIndex(where: { $0.tool == "ExitPlanMode" }) {
            s.liveSteps[i].title = approve ? "Plan approved" : "Sent the plan back" + (note.map { ": \($0)" } ?? "")
            s.liveSteps[i].done = true
        }
        if case let .working(since, _) = s.state { s.state = .working(since: since, activity: approve ? "On it" : "Making a plan") }
    }

    func stop(_ s: Session) {
        guard s.isWorking else { return }
        s.stopping = true
        s.queued.removeAll()
        s.turns.removeAll()
        s.engine?.stop()
    }

    func engine(for s: Session) -> any ModelEngine {
        if let e = s.engine { return e }
        let e = makeEngine(model: s.model, effort: s.effort, sessionId: s.claudeSessionId, in: s)
        e.access = s.access
        if let at = s.resumeAt { e.rewind(to: at) }
        s.engine = e
        return e
    }

    /// An engine for this chat. Only the one speaking reports to the chat; one warming up for a guest
    /// only notes its thread, so a guest starting early can't touch the chat you see.
    func makeEngine(model: String, effort: String, sessionId: String?, in s: Session) -> any ModelEngine {
        var me: (any ModelEngine)?
        let report: ([EngineEvent]) -> Void = { [weak self, weak s] events in
            guard let self, let s else { return }
            if let me, s.engine !== me, s.engines.values.contains(where: { $0 === me }) == false {
                for case let .started(id, _) in events { me.sessionId = id }
                return
            }
            self.handle(events, in: s)
        }
        let e: any ModelEngine = switch Provider.of(model) {
        case .openai: CodexEngine(sessionId: sessionId, model: model, effort: effort, folder: s.folder, onEvents: report)
        case .grok: GrokEngine(sessionId: sessionId, model: model, effort: effort, folder: s.folder, onEvents: report)
        case .claude: ClaudeEngine(sessionId: sessionId, model: model, effort: effort, folder: s.folder, onEvents: report)
        }
        me = e
        e.recap = { [weak s] in s.map { Self.transcript($0, lost: true) } ?? "" }
        e.chatId = s.id
        (e as? ClaudeEngine)?.tools = s.tools
        return e
    }

    /// Words that come after a model's tool work start a new paragraph, the way each app shows them.
    static func afterSteps(_ t: String, in s: Session) -> String {
        guard s.stepSinceText, !t.isEmpty else { return t }
        s.stepSinceText = false
        let so = s.live + s.pendingText
        if so.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || so.hasSuffix("\n\n") || t.hasPrefix("\n\n") { return t }
        return (so.hasSuffix("\n") || t.hasPrefix("\n") ? "\n" : "\n\n") + t
    }

    /// Puts waiting streamed words on screen.
    func flushLive(_ s: Session) {
        s.flushQueued = false
        if !s.pendingText.isEmpty { s.live += s.pendingText; s.pendingText = "" }
        if s.pendingTokens > 0 { s.liveTokens += s.pendingTokens; s.pendingTokens = 0 }
    }

    /// Test kits only: when each stage of a reply arrived, counted from the start of the turn.
    static let timeline = ProcessInfo.processInfo.environment["HARNESS_TIMELINE"] != nil
    @ObservationIgnored private var marked: Set<String> = []

    private func handle(_ events: [EngineEvent], in s: Session) {
        if Self.timeline, case let .working(since, _) = s.state {
            for e in events {
                let k: String? = switch e {
                case .started: "tools ready"; case .blockStarted(true): "thinking"; case .blockStarted(false): "first block"
                case .text: "first words"; case .turnDone: "done"; default: nil
                }
                if let k, !marked.contains(s.id.uuidString + k + "\(since)") {
                    marked.insert(s.id.uuidString + k + "\(since)")
                    print(String(format: "TL %@ %@ %.1fs", s.model, k, Date().timeIntervalSince(since)))
                }
            }
        }
        // Words and token counts are batched; anything else shows the words before it first.
        if events.allSatisfy({ if case .text = $0 { true } else if case .tokens = $0 { true } else { false } }), s.isWorking {
            for event in events {
                if case let .text(t) = event { s.pendingText += Self.afterSteps(t, in: s) }
                if case let .tokens(n) = event { s.pendingTokens += n }
            }
            if !s.flushQueued {
                s.flushQueued = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.033) { [weak self, weak s] in
                    guard let self, let s, s.flushQueued else { return }
                    self.flushLive(s)
                }
            }
            return
        }
        flushLive(s)
        for event in events {
            // The model started a turn on its own: another session replied, a background task finished.
            // Show it like any reply instead of dropping it until you ask.
            if !s.isWorking, Self.startsWork(event) {
                let from = s.messages.last.flatMap { $0.author == .notice && $0.text.hasPrefix("Reply from ") ? String($0.text.dropFirst(11)) : nil }
                s.state = .working(since: Date(), activity: from.map { "Picking up a reply from \($0)" } ?? "Picking up where it left off")
                s.live = ""; s.liveSteps = []; s.liveThinking = ""; s.thoughtSeconds = 0; s.thinkingSince = nil; s.liveTokens = 0
                s.liveModelName = ModelChoice.displayName(nil, fallback: s.model)
                s.selfStarted = true
                if selectedId != s.id { s.unread = true }
            }
            switch event {
            case let .mark(m):
                s.pendingMark = m
            case let .started(id, model):
                if case let .working(since, a) = s.state, a.hasPrefix("Starting"), let line = s.catchUpLine { s.state = .working(since: since, activity: line) }
                s.resumeAt = nil
                s.claudeSessionId = id
                s.engine?.sessionId = id
                s.liveModelName = ModelChoice.displayName(model, fallback: s.model)
            case let .activity(label):
                if case let .working(since, _) = s.state { s.state = .working(since: since, activity: label) }
            case .textBlock:
                if !s.live.isEmpty && !s.live.hasSuffix("\n\n") { s.live += "\n\n" }
            case let .text(t):
                s.live += Self.afterSteps(t, in: s)
            case let .tokens(n):
                s.liveTokens += n
            case let .usage(u):
                let key = s.provider == .openai ? "gptUsage" : s.provider == .grok ? "grokUsage" : "claudeUsage"
                if s.provider == .openai { gptUsage = u } else if s.provider == .grok { grokUsage = u } else { claudeUsage = u }
                if let data = try? JSONEncoder().encode(u) { UserDefaults.standard.set(data, forKey: key) }
            case let .approval(a):
                if s.allowedThisSession.contains(s.allowKey(a.tool)) { s.engine?.answer(a, allow: true) }
                else {
                    s.approvals.append(a)
                    waiting(s, "\(s.provider.agent) wants to " + (a.tool == "Bash" ? "run: " : ["Edit", "Write", "MultiEdit"].contains(a.tool) ? "edit " : "use \(a.tool): ") + a.summary)
                    if case let .working(since, _) = s.state { s.state = .working(since: since, activity: "Waiting for you") }
                    if selectedId != s.id { s.unread = true }
                }
            case let .approvalCancelled(id):
                s.approvals.removeAll { $0.id == id }
                s.questions.removeAll { $0.id == id }
                s.plans.removeAll { $0.id == id }
            case let .notice(text, warn, key):
                // One line per kind: a newer retry replaces the last one instead of piling up.
                if let i = s.notices[key], let m = s.messages.firstIndex(where: { $0.id == i }) {
                    s.messages[m].text = text
                } else {
                    let n = ChatMessage(author: .notice, text: text, warn: warn)
                    s.notices[key] = n.id
                    s.messages.append(n)
                }
            case let .turnTokens(t):
                s.turnTokens = (s.turnTokens ?? TokenUse()) + t
            case .lostThread:
                // Said plainly, not hidden: the new thread has the chat so far, but not the tool work behind it.
                s.claudeSessionId = nil
                s.messages.append(ChatMessage(author: .notice, text: "\(s.provider.agent) couldn’t pick up its earlier thread · it started a new one with the chat so far", warn: true))
            case let .commands(list) where s.provider == .openai:
                gptCommands = list
            case let .commands(list) where s.provider == .grok:
                grokCommands = list
            case let .commands(list):
                // Names arrive first; descriptions with the fuller list. Keep the richest version of each.
                var byName = Dictionary(commands.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
                for c in list where byName[c.name]?.detail.isEmpty ?? true { byName[c.name] = c }
                commands = byName.values.sorted { $0.name < $1.name }
                if let data = try? JSONEncoder().encode(commands.map { [$0.name, $0.detail] }) { UserDefaults.standard.set(data, forKey: "claudeCommands") }
            case let .question(q):
                s.questions.append(q)
                reportForQuestion(q, in: s)
                waiting(s, "\(s.provider.agent) has a question for you")
                if case let .working(since, _) = s.state { s.state = .working(since: since, activity: "Waiting for your answer") }
                if selectedId != s.id { s.unread = true }
            case let .plan(p):
                s.plans.append(p)
                waiting(s, "\(s.provider.agent) has a plan for you to check")
                if case let .working(since, _) = s.state { s.state = .working(since: since, activity: "Plan ready") }
                if selectedId != s.id { s.unread = true }
            case let .setup(info):
                s.setup = info
            case let .context(used, window):
                if let used { s.contextUsed = used }
                if let window { s.contextWindow = window }
            case let .blockStarted(thinking):
                if thinking { if s.thinkingSince == nil { s.thinkingSince = Date() } }
                else { endThinking(s) }
            case let .thinking(t):
                s.liveThinking += t
            case let .step(step):
                endThinking(s)
                if let i = s.liveSteps.firstIndex(where: { $0.id == step.id }) {
                    let old = s.liveSteps[i]
                    s.liveSteps[i] = step
                    s.liveSteps[i].output = old.output; s.liveSteps[i].done = old.done
                    s.liveSteps[i].failed = old.failed; s.liveSteps[i].image = old.image
                } else {
                    var st = step
                    st.at = s.live.count
                    s.liveSteps.append(st)
                    s.stepSinceText = true
                }
            case let .stepResult(id, output, failed, image):
                guard let i = s.liveSteps.firstIndex(where: { $0.id == id }) else { break }
                s.liveSteps[i].done = true
                s.liveSteps[i].failed = failed
                s.liveSteps[i].output = output.isEmpty ? nil : output
                if s.liveSteps[i].kind == .web, s.liveSteps[i].tool == "WebSearch" {
                    s.liveSteps[i].urls = Self.urls(in: output)
                }
                if let image { s.liveSteps[i].image = saveShot(image, id: id) }
                else if s.liveSteps[i].tool.contains("harness-browser"), let shot = Browser.lastShot[s.id],
                        let data = FileManager.default.contents(atPath: shot) { s.liveSteps[i].image = saveShot(data, id: id) }
                if s.liveSteps[i].kind == .page,
                   let r = output.range(of: #"https://claude\.ai/artifact/[A-Za-z0-9]+"#, options: .regularExpression) {
                    s.liveSteps[i].urls = [String(output[r])]
                }
            case let .turnDone(error):
                finish(s, error: s.stopping ? nil : error, stopped: s.stopping)
            case .exited:
                // The process ended mid-turn: a stop, or a crash.
                if s.isWorking { finish(s, error: nil, stopped: true) }
            }
        }
    }

    static func startsWork(_ e: EngineEvent) -> Bool {
        switch e {
        case .text, .thinking, .step, .textBlock, .approval, .question, .plan: return true
        case let .blockStarted(thinking): return thinking
        default: return false
        }
    }

    func finish(_ s: Session, error: String?, stopped: Bool = false) {
        flushLive(s)
        guard s.isWorking else { return }
        if s.selfStarted {
            s.selfStarted = false
            if selectedId != s.id || !NSApp.isActive { notify(title: s.title, body: String(s.live.prefix(120))) }
        }
        if s.scheduled {
            s.scheduled = false
            notify(title: s.title, body: error == nil ? "Done. Open Meldryn to see it." : "Didn’t finish: \(error!)")
        }
        // <memory> tags become saved facts and a card under the reply.
        let (text, saved, forgot) = SharedMemory.take(s.live.trimmingCharacters(in: .whitespacesAndNewlines))
        // Where each step happened, in the saved text: the same trimming and memory tags taken out.
        for i in s.liveSteps.indices {
            guard let at = s.liveSteps[i].at else { continue }
            let before = String(s.live.prefix(at))
            let trimmed = String(before.drop { $0.isWhitespace || $0.isNewline })
            s.liveSteps[i].at = min(text.count, SharedMemory.take(trimmed).0.count)
        }
        s.stepSinceText = false
        for f in forgot { SharedMemory.shared.forget(f) }
        let project = s.folder.standardizedFileURL == scratch.standardizedFileURL ? "" : " · " + s.folder.lastPathComponent
        for f in saved { SharedMemory.shared.add(f, by: Provider.of(s.model).agent + project) }
        endThinking(s)
        if !text.isEmpty || error != nil || stopped || !s.liveSteps.isEmpty {
            let thinking = s.liveThinking.trimmingCharacters(in: .whitespacesAndNewlines)
            s.messages.append(ChatMessage(author: .claude, text: text, modelName: s.liveModelName ?? ModelChoice.displayName(nil, fallback: s.model),
                                          stopped: stopped, error: error,
                                          steps: s.liveSteps.isEmpty ? nil : s.liveSteps,
                                          thoughtSeconds: s.thoughtSeconds > 0 ? s.thoughtSeconds : nil,
                                          thinking: thinking.isEmpty ? nil : thinking,
                                          speaker: s.members.isEmpty ? nil : s.model,
                                          role: s.current.map { $0.once ? "Asked once" : $0.role.name }))
            if !saved.isEmpty { s.messages[s.messages.count - 1].memories = saved }
            s.messages[s.messages.count - 1].tokens = s.turnTokens
            s.messages[s.messages.count - 1].handoff = s.pendingHandoff
            s.messages[s.messages.count - 1].mark = s.pendingMark
        }
        s.turnTokens = nil
        s.pendingHandoff = nil
        s.live = ""
        s.liveSteps = []
        s.liveThinking = ""
        s.thoughtSeconds = 0
        s.state = .idle
        s.stopping = false
        s.approvals = []
        s.questions = []
        s.plans = []
        s.updated = Date()
        if !s.titled, error == nil, !text.isEmpty, let ask = s.messages.last(where: { $0.author == .you })?.text {
            s.titled = true
            Titler.make(question: ask, answer: text, folder: scratch) { [weak self, weak s] title in
                guard let self, let s, let title else { return }
                s.title = title
                self.save(s)
            }
        }
        if selectedId != s.id || !NSApp.isActive { s.unread = selectedId != s.id }
        checkInEnded(s, error: error, stopped: stopped)
        if !s.members.isEmpty { turnEnded(s, stopped: stopped, failed: error != nil) }
        if !s.isWorking { summarize(s) }
        save(s)
        if s.isWorking { return }   // the next member has started
        if let next = s.queued.first, next.held != true {
            s.queued.removeFirst()
            send(next.text, in: s, files: next.urls)
        }
    }

    private func endThinking(_ s: Session) {
        guard let since = s.thinkingSince else { return }
        s.thoughtSeconds += max(1, Int(Date().timeIntervalSince(since).rounded()))
        s.thinkingSince = nil
    }

    /// Screenshots a tool sent back, kept on disk so the chat can show them later.
    private func saveShot(_ data: Data, id: String) -> String? {
        let dir = scratch.deletingLastPathComponent().appendingPathComponent("Shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(id + ".png")
        return (try? data.write(to: url)) != nil ? url.path : nil
    }

    /// The pages a web search found, in order, without repeats.
    static func urls(in text: String) -> [String] {
        let found = (try? NSRegularExpression(pattern: #"https?://[^\s"'<>)\]]+"#))?
            .matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } } ?? []
        var seen = Set<String>()
        return found.filter { seen.insert($0).inserted }.prefix(12).map { $0 }
    }

    private func moveToTop(_ s: Session) {
        guard let i = sessions.firstIndex(where: { $0.id == s.id }), i != 0 else { return }
        sessions.move(fromOffsets: [i], toOffset: 0)
    }

    static func title(from text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 48 ? String(line.prefix(47)) + "…" : line
    }
}

// MARK: Signing in to connections

extension AppModel {
    /// Chats that still list a connection as needing sign-in restart Claude before their next message,
    /// so a sign-in finished anywhere (browser, Terminal, Claude's own app) shows up.
    func reloadStaleConnections() {
        for s in sessions where s.setup?.connections.contains(where: { $0.status == "needs-auth" }) == true
            && Date().timeIntervalSince(staleReload[s.id] ?? .distantPast) > 300 {
            staleReload[s.id] = Date()
            for e in ([s.engine].compactMap { $0 } + Array(s.engines.values)) {
                (e as? ClaudeEngine)?.restartBeforeNextMessage = true
            }
        }
    }

    /// Runs Claude Code's own `claude mcp login`, which opens the sign-in page in the browser and
    /// waits for it. Once done, Claude's processes in this session restart idle so the next reply has it.
    func signIn(_ server: String, in s: Session) {
        guard let exe = ClaudeEngine.executable, !signingIn.contains(server) else { return }
        signingIn.insert(server)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let p = Process()
            p.executableURL = exe
            p.arguments = ["mcp", "login", server]
            p.currentDirectoryURL = s.folder
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            let ok = (try? p.run()) != nil && { p.waitUntilExit(); return p.terminationStatus == 0 }()
            DispatchQueue.main.async {
                guard let self else { return }
                self.signingIn.remove(server)
                guard ok, var setup = s.setup else { return }
                if let i = setup.connections.firstIndex(where: { $0.id == server }) { setup.connections[i].status = "connected" }
                s.setup = setup
                // Claude Code reads connections when it starts: restart it before its next message.
                for e in ([s.engine].compactMap { $0 } + Array(s.engines.values)) {
                    (e as? ClaudeEngine)?.restartBeforeNextMessage = true
                }
            }
        }
    }
}

// MARK: Starting early

extension AppModel {
    /// Starts the tool for whoever answers next, so sending doesn't wait for it to load.
    func prewarm(_ s: Session) {
        guard !s.isWorking else { return }
        if s.isCollab {
            // The Lead answers next unless a message is aimed elsewhere.
            let next = s.target ?? s.members.first { $0.role == .lead }?.id
            guard next == s.speaker else { return }
        }
        engine(for: s).prewarm()
    }
}

// MARK: Where we are

extension AppModel {
    /// Rewrites the chat's summary once a reply (or a round of replies) is done.
    func summarize(_ s: Session) {
        let count = s.messages.count
        guard !s.summarizing, s.messages.contains(where: { $0.author == .claude }), count > (s.summary?.messages ?? 0) else { return }
        s.summarizing = true
        let lines = s.messages.suffix(30).compactMap { m -> String? in
            switch m.author {
            case .you: return "User: \(m.text.prefix(600))"
            case .claude:
                let who = m.speaker.map { Provider.of($0).agent } ?? s.provider.agent
                let did = (m.steps ?? []).filter { [.edit, .command, .web, .search].contains($0.kind) }.prefix(8).map(\.title)
                return "\(who)\(m.role.map { " (\($0))" } ?? ""): \(m.text.prefix(900))" + (did.isEmpty ? "" : "\n  [did: \(did.joined(separator: "; "))]")
            case .notice: return nil
            }
        }
        Titler.summary(of: String(lines.joined(separator: "\n").suffix(9000)), folder: scratch) { [weak self, weak s] out in
            guard let self, let s else { return }
            s.summarizing = false
            guard let out else { return }
            s.summary = Summary(text: out.0, done: out.1, at: Date(), messages: count)
            self.save(s)
        }
    }
}
