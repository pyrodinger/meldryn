import Foundation
import Observation

struct ChatMessage: Codable, Identifiable, Equatable {
    enum Author: String, Codable { case you, claude, notice }
    var id = UUID()
    var author: Author
    var text: String
    var date = Date()
    var modelName: String?
    var stopped = false
    var error: String?
    var steps: [Step]? = nil          // what it did on the way: reads, commands, edits, searches
    var thoughtSeconds: Int? = nil    // how long it thought before answering
    var thinking: String? = nil       // its thinking, when the model shares it
    var files: [String]? = nil        // files you attached (paths)
    var warn: Bool? = nil             // notices: retries and limits are amber, the rest grey
    var usageNotice: UsageNotice? = nil
    var speaker: String? = nil        // collaboration: the model id that said it
    var role: String? = nil           // collaboration: its role then ("Lead")
    var replyTo: UUID? = nil          // the message this one replies to
    var quoteWho: String? = nil       // who said it ("GPT"), and what they said, for the quote line
    var quote: String? = nil
    var memories: [String]? = nil     // what it saved to shared memory in this reply
    var inherited: Bool? = nil
    var receipt: TurnReceipt? = nil
    var tokens: TokenUse? = nil       // what this reply used, as its tool reported it
    var handoff: Handoff? = nil       // what this reply's model was handed from others before it answered
    var mark: String? = nil           // the model's own place in its thread after this reply, to rewind or branch from
    var planned: Bool? = nil          // the Lead proposed the team's plan in this reply
    var pass: PlanPass? = nil         // a plan step starting: who handed it to whom
    var step: UUID? = nil             // the plan step this reply did; shown folded
    var report: TeamReport? = nil     // the team's update to you
    var part: Bool? = nil             // what it had said when you sent something mid-reply; the rest follows your message
    var heard: Bool? = nil            // sent while it worked: false until the model has read it
    var limit: String? = nil          // the plan ran out: which limit ("weekly"), or empty when not known
    var limitUntil: Date? = nil       // and when it's back
    var linked: Bool?
    var retryAccess: Access?
    var after: UUID? = nil            // a reply set aside mid-way: the message it was following
    var checkIn: UUID? = nil          // a check-in's look, sent by its schedule rather than typed

    /// Files you attached, by path, for a model that wasn't there when you sent them.
    var attachedLine: String { (files ?? []).isEmpty ? "" : "\n[attached: " + files!.joined(separator: ", ") + "]" }
    /// Whether the short version of what its tools did leaves something out.
    var cutShort: Bool {
        let steps = (steps ?? []).filter { ![.plan, .ask, .skill].contains($0.kind) }
        return steps.count > 12 || steps.contains { st in
            guard st.kind == .command else { return false }
            var count = 0
            for row in (st.output ?? "").split(separator: "\n") where !row.trimmingCharacters(in: .whitespaces).isEmpty {
                count += 1
                if count > 3 || row.count > 160 { return true }
            }
            return false
        }
    }

    /// What its tools did, short, for a model that wasn't there: each command with the start of its
    /// output, files read and edited, searches. The full output and file contents stay behind.
    var toolWork: String? { toolWork(full: false) }

    /// `full`: every step, with as much of each output as the chat has, for when the short version isn't enough.
    /// `brief`: only what changed and what failed. `ends`: a long failure keeps its first and last lines.
    func toolWork(full: Bool, compact: Bool = false, brief: Bool = false, ends: Bool = false) -> String? {
        let steps = (steps ?? []).filter { ![.plan, .ask, .skill].contains($0.kind) }
        guard !steps.isEmpty else { return nil }
        func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }
        func bothEnds(_ s: String) -> String {
            let rows = s.split(separator: "\n", omittingEmptySubsequences: false)
            guard s.utf8.count > 1200, rows.count > 12 else { return s.count > 1200 ? s.prefix(600) + " […] " + s.suffix(600) : s }
            return (rows.prefix(5) + ["[… \(rows.count - 11) lines left out]"] + rows.suffix(6)).map { clip(String($0), 200) }.joined(separator: "\n")
        }
        var lines: [String] = []
        var outputs: [Data: Int] = [:]
        var skipped = 0
        for (index, st) in steps.enumerated() where !brief || st.failed || st.kind == .edit {
            if !full && index >= 12 && !(compact && (st.failed || st.kind == .edit)) {
                skipped += 1
                continue
            }
            switch st.kind {
            case .command:
                let command = st.detail ?? st.title
                if compact, !full, st.done, !st.failed, let raw = st.output, raw.utf8.count > 120 {
                    let key = Data(raw.utf8)
                    if let prior = outputs[key] {
                        lines.append("- Ran `\(clip(command, 120))` → same output as step \(prior)")
                        if let pic = st.image { lines.append("  picture: " + pic) }
                        continue
                    }
                    outputs[key] = index + 1
                }
                let raw = st.output ?? ""
                let out: String
                if full {
                    out = "\n" + raw
                } else if compact && st.failed && !brief {
                    out = TeamEvidence.sensitive(raw) ? "[sensitive output withheld]" : ends ? bothEnds(raw) : raw
                } else {
                    let preview = raw.split(separator: "\n").lazy.map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }.prefix(3).map { clip($0, 160) }.joined(separator: " / ")
                    out = compact && TeamEvidence.sensitive(preview) ? "[sensitive output withheld]" : preview
                }
                lines.append("- Ran `\(clip(st.detail ?? st.title, 120))`" + (st.failed ? " (failed)" : "") + (out.isEmpty ? "" : " → " + out))
            case .read: lines.append("- Read " + (st.detail ?? st.title))
            case .edit: lines.append("- " + st.title + (st.added != nil ? " (+\(st.added ?? 0) −\(st.removed ?? 0))" : ""))
            case .helper: lines.append("- " + st.title + (st.output.map { ": " + clip($0, 200) } ?? ""))
            case .web: lines.append("- " + clip(st.title, 160) + ((st.urls ?? []).isEmpty ? "" : ": " + (st.urls ?? []).prefix(full ? 12 : 4).joined(separator: " ")))
            default: lines.append("- " + clip(st.title, 160) + (full ? st.output.map { "\n" + $0 } ?? "" : ""))
            }
            // A picture is kept on this Mac, so whoever reads this can open it.
            if let pic = st.image { lines.append("  picture: " + pic) }
        }
        if skipped > 0 { lines.append("- …and \(skipped) more steps") }
        if lines.isEmpty { return nil }
        return "[What \(agent)’s tools did:\n" + lines.joined(separator: "\n") + "]"
    }

    /// The company behind it.
    var provider: Provider {
        if let usageNotice { return usageNotice.provider }
        if let id = receipt?.provider, let provider = Provider(rawValue: id) { return provider }
        if let speaker { return Provider.of(speaker) }
        let n = (modelName ?? "").lowercased()
        return n.contains("gpt") || n.contains("codex") ? .openai : n.contains("grok") ? .grok : .claude
    }
    /// Who said it, by the model's own name: "Astra", "Opus 5.5", "Grok 4.7".
    var agent: String {
        if let modelName, modelName.contains(where: \.isNumber) { return ModelChoice.short(named: modelName) }
        return speaker.map { ModelChoice.short($0) } ?? modelName.map { ModelChoice.short(named: $0) } ?? provider.agent
    }

    /// What the model reads: the quoted message first, the way a reply reads in any chat.
    var forModel: String {
        guard let quote else { return text }
        let lines = quote.prefix(1500).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { "> " + $0 }.joined(separator: "\n")
        return "Replying to \(quoteWho ?? "your") message:\n\(lines)\n\n\(text)"
    }
}

/// What Claude sees in a chat. Everything is on unless you turn it off; off means Claude isn't told
/// about it at all, so each model call reads less.
struct ToolChoice: Codable, Equatable {
    var extras = true                  // Claude Code's built-in tools beyond the everyday ones
    var offConnections: [String] = []  // server names, as Claude Code reports them
    var offPlugins: [String] = []      // "name@source"

    /// Built-in tools that are on by default but most chats don't need.
    static let extraTools = ["Artifact", "ArtifactComments", "ArtifactData", "Workflow", "DesignSync", "RemoteTrigger", "PushNotification",
                             "ListAgents", "McpTaskCheck", "EnterWorktree", "ExitWorktree", "ReportFindings", "Monitor", "SendMessage",
                             "TaskStop", "NotebookEdit"]

    /// A server's tools are named mcp__<server>__<tool>, with anything but letters, digits, - and _ made _.
    static func prefix(_ server: String) -> String {
        var name = server.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        // Claude Code also closes up the gaps in its own connectors' names.
        if server.hasPrefix("claude.ai ") {
            name = name.replacingOccurrences(of: "_+", with: "_", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        }
        return "mcp__" + name
    }
    var disallowed: [String] { (extras ? [] : Self.extraTools) + offConnections.map(Self.prefix) }
    var settings: String {
        var s: [String: Any] = ["showThinkingSummaries": true]
        // Not started at all: hiding only its tools would still connect it and read its instructions.
        if !offConnections.isEmpty { s["deniedMcpServers"] = offConnections.map { ["serverName": $0] } }
        if !offPlugins.isEmpty { s["enabledPlugins"] = Dictionary(uniqueKeysWithValues: offPlugins.map { ($0, false) }) }
        return (try? JSONSerialization.data(withJSONObject: s)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
    var isLean: Bool { !extras || !offConnections.isEmpty || !offPlugins.isEmpty }

    /// A folder's choice, from "Turn off here".
    static func forFolder(_ path: String) -> ToolChoice? {
        (UserDefaults.standard.dictionary(forKey: "toolChoiceByFolder")?[path] as? Data).flatMap { try? JSONDecoder().decode(ToolChoice.self, from: $0) }
    }
    static func setForFolder(_ path: String, _ t: ToolChoice) {
        var all = UserDefaults.standard.dictionary(forKey: "toolChoiceByFolder") ?? [:]
        all[path] = try? JSONEncoder().encode(t)
        UserDefaults.standard.set(all, forKey: "toolChoiceByFolder")
    }

    /// New chats start with your last choice.
    static var last: ToolChoice {
        get { UserDefaults.standard.data(forKey: "toolChoice").flatMap { try? JSONDecoder().decode(ToolChoice.self, from: $0) } ?? ToolChoice() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "toolChoice") }
    }
}

/// Tokens one reply used, from the tool's own report. Read includes cached: input the tool had read
/// before, which most plans count for less.
struct TokenUse: Codable, Equatable {
    var partial: Bool? = nil
    var read = 0            // everything read, cached or not
    var cached = 0          // of that, read from the cache
    private var cacheReported: Bool?
    var written = 0
    var made: Int?          // of what was read, put into the cache for next time (Claude says)
    var thought: Int?       // of what was written, thinking (GPT and Grok say)
    var total: Int { read + written }
    var reportedCache: Int? {
        guard cacheReported ?? (cached > 0), cached >= 0, cached <= read else { return nil }
        return cached
    }

    init(read: Int = 0, cached: Int? = nil, written: Int = 0, made: Int? = nil, thought: Int? = nil, partial: Bool? = nil) {
        self.partial = partial
        self.read = read
        self.cached = cached ?? 0
        cacheReported = cached != nil
        self.written = written
        self.made = made
        self.thought = thought
    }

    static func + (a: TokenUse, b: TokenUse) -> TokenUse {
        func sum(_ x: Int?, _ y: Int?) -> Int? { x == nil && y == nil ? nil : (x ?? 0) + (y ?? 0) }
        let complete = (a.read == 0 || a.reportedCache != nil) && (b.read == 0 || b.reportedCache != nil)
        let cache = complete ? sum(a.reportedCache, b.reportedCache) : nil
        return TokenUse(read: a.read + b.read, cached: cache, written: a.written + b.written, made: sum(a.made, b.made), thought: sum(a.thought, b.thought), partial: a.partial == true || b.partial == true ? true : nil)
    }
}
extension TokenUse {
    /// From Claude's own usage report.
    init(claude u: [String: Any]) {
        let cached = u["cache_read_input_tokens"] as? Int
        let made = u["cache_creation_input_tokens"] as? Int
        let read = (u["input_tokens"] as? Int ?? 0) + (cached ?? 0) + (made ?? 0)
        self.init(read: read, cached: cached, written: u["output_tokens"] as? Int ?? 0, made: made)
    }
}

/// What a model got from the chat when it hadn't seen it: on a switch, a hand-off, or after a guest answered.
struct Handoff: Codable, Equatable {
    var from: [String]       // whose words it got, besides yours ("Claude")
    var messages: Int        // messages it got, as text
    var tokens: Int          // about how many tokens that was (4 characters a token)
    var left: [String]       // what didn't come along, in words
    var work: [String]? = nil   // the tool work it got as a summary ("3 commands with the start of their output")
    var sent: String         // exactly what was put before the message
    var about: [UUID]? = nil // the messages whose tool results were cut short, to send in full if you want
    var recipient: String? = nil
    var sentRest: Bool? = nil
}

/// One model in a collaboration: its own model, thinking, access and native session, and how much
/// of the chat it has seen, so its next turn brings only what's new.
struct Member: Codable, Identifiable, Equatable {
    enum Role: String, Codable, CaseIterable {
        case lead, builder, reviewer
        var name: String { rawValue.capitalized }
        var job: String {
            switch self {
            case .lead: "Answers first and steers the work."
            case .builder: "Does the work the Lead hands out."
            case .reviewer: "Reads and checks the others' work. Changes no files."
            }
        }
    }
    var id = UUID()
    var model: String
    var effort: String
    var role: Role
    var access: Access = .ask
    var nativeId: String?
    var seen = 0
    var delivery: TeamCursor?
    var once = false          // asked once: answers one message, then leaves
    var contextUsed: Int?     // its own context, kept while another member speaks
    var contextWindow: Int?

    var provider: Provider { Provider.of(model) }
    var name: String { ModelChoice.short(model) }
}

/// One thing the model did while working: a tool call and how it went.
struct Step: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case read, search, command, edit, web, browser, computer, helper, ask, plan, page, skill, other }
    var id: String
    var kind: Kind
    var tool: String
    var title: String          // "Read pricing.html", "Ran npm test"
    var detail: String?        // the command, query or file path
    var output: String?        // what came back, trimmed
    var failed = false
    var done = false
    var added: Int?            // lines, for edits
    var removed: Int?
    var urls: [String]?        // pages a search or fetch touched
    var image: String?         // a screenshot the tool returned, saved to disk
    var diff: String?          // for edits: lines starting "+", "-" or " "
    var uses: String?          // the skill or helper it used ("figma:figma-use"), for which plugins a folder needs
    var at: Int?               // where in the reply's text it happened, so text and steps show in order

    /// What the chat keeps of an output: all of it when short, else its start and more of its end, where a check
    /// says what failed. Teammates, the reviewer and evidence read this, never the original.
    static func kept(_ output: String) -> String {
        guard let end = output.index(output.startIndex, offsetBy: 6000, limitedBy: output.endIndex), end < output.endIndex else { return output }
        // Search results open with their links, which the chat lists.
        if output.hasPrefix("Web search results for query") { return String(output[..<end]) }
        let head = output.prefix(2000), tail = output.suffix(4000)
        return head + "\n[Meldryn: \(output.utf8.count - head.utf8.count - tail.utf8.count) bytes left out]\n" + tail
    }
}

/// Where a session is right now. Only one thing at a time.
enum TurnState: Equatable {
    case idle
    case working(since: Date, activity: String)
}

/// What gets saved to disk for a session.
struct SessionRecord: Codable {
    var id: UUID
    var title: String
    var updated: Date
    var messages: [ChatMessage]
    var claudeSessionId: String?
    var model: String
    var effort: String
    var folder: String
    var unread: Bool
    var contextUsed: Int?
    var contextWindow: Int?
    var access: Access?
    var titled: Bool?
    var pinned: Bool?
    var archived: Bool?
    var members: [Member]?
    var speaker: UUID?
    var summary: Summary?
    var hiddenUsage: [ChatMessage]? = nil
    var background: TokenUse? = nil   // what the app's own titles and summaries used
    var leadSeen: Int? = nil       // the model you talk to missed messages from index on (a guest asked once)
    var reviews: [Review]? = nil
    var checkpoints: [Checkpoint]? = nil
    var worktree: Worktree? = nil
    var queued: [QueuedMessage]? = nil   // sent while the model was busy, not yet read
    var attachments: [String]? = nil     // files in the message bar, not sent yet
    var tools: ToolChoice? = nil
    var allowed: [String]? = nil      // "model|tool" you allowed for this chat
    var guests: [Member]? = nil       // models asked once, kept so the next ask picks up their own thread
    var resumeAt: String? = nil       // the model picks up its thread from this reply, not the end (after an edit or a branch)
    var plan: TeamPlan? = nil         // the team's plan in a collaboration
    var owed: [Owed]? = nil
    var waiting: [UUID]? = nil
    var interruptedAccess: Access?
    var chatState: ChatState? = nil
    var inTrash: Bool? = nil
}

/// A hand-off with a string attached: whoever passed the work on gets the turn back when it's done.
struct Owed: Codable, Hashable {
    var from: UUID       // who handed it on, and so still owns it
    var to: String       // the model it went to
}

/// A message you sent while the model was busy, with its files.
/// Held: Harness closed before it went, so it waits for you instead of sending on its own.
struct QueuedMessage: Codable, Hashable {
    var text: String
    var files: [String]? = nil
    var held: Bool? = nil
    var replying: UUID? = nil
    var target: UUID? = nil
    var recipient: Mention? = nil
    var additional: [Mention]? = nil
    var explicitTarget: Bool? = nil
    var fromComposer: Bool? = nil   // distinguish actual invitations from @mentions in automated prompts

    mutating func retarget(_ member: UUID?) {
        target = member
        explicitTarget = true
        replying = nil
        recipient = nil
        additional = nil
    }

    var urls: [URL] { (files ?? []).map { URL(fileURLWithPath: $0) } }
}

/// "Where we are": a line on the latest reply and the steps done so far.
struct Summary: Codable, Equatable {
    var text: String
    var done: [String]
    var at: Date
    var messages: Int            // how many messages it covers, so it's only rewritten when there's more
}

@Observable
final class Session: Identifiable {
    let id: UUID
    var title: String
    var updated: Date
    var messages: [ChatMessage]
    var model: String
    var effort: String
    var folder: URL
    var unread: Bool
    var claudeSessionId: String?
    var pinned = false
    var archived = false
    var selfStarted = false        // this reply began without a message from you
    var scheduled = false          // started by a scheduled task: notify when it finishes
    var carryOver = false          // switched company mid-chat: the next message brings the chat so far
    var members: [Member] = []     // two or more = a collaboration; the speaker's settings are the session's own
    var speaker: UUID?             // the member whose model, engine and session id are loaded
    var target: UUID?              // who your next message goes to; nil = everyone
    var chatState = ChatState()
    var draftText: String {
        get { chatState.draft ?? "" }
        set { chatState.draft = newValue.isEmpty ? nil : newValue }
    }
    var bookmarks: Set<UUID> {
        get { chatState.bookmarks ?? [] }
        set { chatState.bookmarks = newValue.isEmpty ? nil : newValue }
    }
    var hasDraft: Bool { !draftText.isEmpty || !attachments.isEmpty || chatState.mention != nil }
    var jumpTarget: UUID?
    var requestTarget: String?
    var showBookmarks = false
    var replying: UUID?            // the message your next one replies to
    var turns: [UUID] = []         // who speaks next, in order
    var hops = 0                   // turns taken since your last message, so hand-offs can't loop
    @ObservationIgnored var aside: [(from: any ModelEngine, events: [EngineEvent])] = []   // what a model said by itself while another spoke
    @ObservationIgnored var engines: [UUID: any ModelEngine] = [:]   // members not speaking keep theirs here
    var isCollab: Bool { members.count > 1 }
    var current: Member? { members.first { $0.id == speaker } }

    // Live, not saved.
    var state: TurnState = .idle
    var live: String = ""          // reply text streaming in
    var liveModelName: String?
    var liveTokens = 0
    // Streamed words wait here and reach the screen ~30 times a second, not once per word.
    @ObservationIgnored var pendingText = ""
    @ObservationIgnored var pendingTokens = 0
    @ObservationIgnored var flushQueued = false
    @ObservationIgnored var stepSinceText = false   // the next words start a new paragraph
    var setup: SetupInfo?
    var access: Access = .ask
    var titled = false            // has a generated title
    var approvals: [Approval] = []
    var questions: [Question] = []
    var plans: [PlanRequest] = []
    var stopping = false          // Stop was pressed; the reply ends as Stopped
    var notices: [String: UUID] = [:]   // notice key → its line in the chat, so repeats update in place
    var allowedThisSession: Set<String> = []   // "model|tool" you allowed for the rest of this chat

    /// Who is asking: the model speaking now. An "Allow for this session" belongs to that model alone,
    /// and stays with it when it's asked again or Harness restarts.
    var asker: String { model }
    /// Harness's own browser and terminal count as one tool each: allowing a click allows typing on the page too.
    func allowKey(_ tool: String) -> String {
        for server in ["harness-browser", "harness-terminal", "harness-sessions"] where tool.contains(server) && !tool.contains("ask_session") { return asker + "|" + server }   // allowing reads never allows sending
        return asker + "|" + tool
    }
    var attachments: [URL] = []
    var contextUsed: Int?
    var contextWindow: Int?
    var queued: [QueuedMessage] = []
    var tools = ToolChoice.last
    var summary: Summary?
    var hiddenUsage: [ChatMessage] = []
    @ObservationIgnored var retrying = false
    @ObservationIgnored var lastProviderEnd: Date?
    var background: TokenUse?      // see SessionRecord.background
    var leadSeen: Int?             // see SessionRecord.leadSeen
    var reviews: [Review] = []     // read-only reviews of this chat's changes
    var checkpoints: [Checkpoint] = []   // files before each agent turn that could change them
    var worktree: Worktree?        // this chat works in its own git worktree
    @ObservationIgnored var gitRoot: String?   // "" = not a git folder; nil = not checked yet
    @ObservationIgnored var draftSize = 0
    var owed: [Owed] = []          // work handed on that its owner gets back when it's done
    var waiting: [UUID] = []       // turns cut short by a failure, to pick up after it
    @ObservationIgnored var returned: [Owed] = []      // what this turn is getting back
    @ObservationIgnored var interruptedAccess: Access?
    @ObservationIgnored var takeoverAccess: Access?
    @ObservationIgnored var waitingFiles: [URL] = []
    @ObservationIgnored var told: Int?
    @ObservationIgnored var afterBackground: [URL]?
    @ObservationIgnored var linkedAsk: LinkAsk?
    @ObservationIgnored var linkedAccess: Access?
    var preparingWorktree = false
    var pendingReviewChecks = 0
    @ObservationIgnored var deleted = false
    @ObservationIgnored var botApprovals: [String: (Bool) -> Void] = [:]
    var restricted: Bool {
        turnAccess == .plan && (linkedAsk != nil || takeoverAccess != nil || current?.role == .reviewer)
    }
    @ObservationIgnored var covering: String?          // this turn stands in for a model that couldn't answer
    @ObservationIgnored var covered: Set<Provider> = []   // who couldn't answer since your last message
    @ObservationIgnored var meter: Meter?             // times the reply in progress
    @ObservationIgnored var turnTokens: TokenUse?    // this turn's use so far, put on the reply when it ends
    @ObservationIgnored var pendingHandoff: Handoff?  // put on the reply when it ends
    var liveSteps: [Step] = []
    var liveThinking = ""
    var thinkingSince: Date?
    var thoughtSeconds = 0

    @ObservationIgnored var engine: (any ModelEngine)?
    var resumeAt: String?                              // see SessionRecord.resumeAt
    var guests: [Member] = []                          // see SessionRecord.guests
    var plan: TeamPlan?                                // see SessionRecord.plan
    var sideRuns: [SideRun] = []                       // plan steps running beside the chat; not saved
    @ObservationIgnored var checkInWasUnread = false   // so a quiet check-in leaves the chat as it was
    @ObservationIgnored var guestEngines: [String: any ModelEngine] = [:]   // by model id, warm between asks
    @ObservationIgnored var pendingMark: String?       // put on the reply when it ends
    @ObservationIgnored var catchUpLine: String?       // what a guest's status says once it's started
    /// Which company's model this chat is with, from its model id.
    var provider: Provider { Provider.of(model) }

    init(record r: SessionRecord) {
        id = r.id; title = Titler.clean(r.title); updated = r.updated; messages = r.messages
        model = r.model; effort = r.effort; folder = URL(fileURLWithPath: r.folder)
        unread = r.unread; claudeSessionId = r.claudeSessionId
        contextUsed = r.contextUsed; contextWindow = r.contextWindow
        access = r.access ?? .ask; titled = r.titled ?? false
        pinned = r.pinned ?? false; archived = r.archived ?? false
        members = r.members ?? []; speaker = r.speaker; summary = r.summary; hiddenUsage = r.hiddenUsage ?? []; background = r.background; leadSeen = r.leadSeen
        for i in members.indices where members[i].role == .reviewer { members[i].access = .plan }
        if current?.role == .reviewer { access = .plan }
        // A review that was running when Harness closed can be retried.
        checkpoints = r.checkpoints ?? []; worktree = r.worktree
        // A new chat starts with its folder's choice, else your last one.
        tools = r.tools ?? (r.messages.isEmpty ? (ToolChoice.forFolder(r.folder) ?? ToolChoice.last) : ToolChoice())
        queued = (r.queued ?? []).map { var q = $0; q.held = true; return q }
        owed = r.owed ?? []; waiting = r.waiting ?? []
        interruptedAccess = r.interruptedAccess
        chatState = r.chatState ?? ChatState()
        replying = chatState.replying
        target = chatState.target
        untangle()
        resumeAt = r.resumeAt; guests = r.guests ?? []; allowedThisSession = Set(r.allowed ?? [])
        // A plan that was running when Meldryn closed waits for you to resume it.
        plan = r.plan.map { p in
            var p = p
            if p.phase == .running { p.phase = .paused }
            for i in p.steps.indices where p.steps[i].state == .working { p.steps[i].state = .todo; p.steps[i].started = nil }
            return p
        }
        attachments = (r.attachments ?? []).map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        reviews = (r.reviews ?? []).map { var v = $0; if v.state == .running { v.state = .failed; v.activity = nil; v.error = "Meldryn closed before it finished." }; return v }
    }

    private var upNext: [UUID] {
        if isWorking, let speaker, !members.isEmpty { return [speaker] + turns.filter { $0 != speaker } }
        return turns.isEmpty ? waiting : turns
    }

    var record: SessionRecord {
        SessionRecord(id: id, title: title, updated: updated, messages: messages, claudeSessionId: claudeSessionId,
                      model: model, effort: effort, folder: folder.path, unread: unread,
                      contextUsed: contextUsed, contextWindow: contextWindow, access: access, titled: titled,
                      pinned: pinned, archived: archived, members: members.isEmpty ? nil : synced, speaker: speaker, summary: summary, hiddenUsage: hiddenUsage.isEmpty ? nil : hiddenUsage, background: background, leadSeen: leadSeen, reviews: reviews.isEmpty ? nil : reviews,
                      checkpoints: checkpoints.isEmpty ? nil : checkpoints, worktree: worktree,
                      queued: queued.isEmpty ? nil : queued, attachments: attachments.isEmpty ? nil : attachments.map(\.path),
                      tools: tools == ToolChoice() ? nil : tools, allowed: allowedThisSession.isEmpty ? nil : allowedThisSession.sorted(),
                      guests: guests.isEmpty ? nil : guests, resumeAt: resumeAt, plan: plan,
                      owed: owed.isEmpty ? nil : owed, waiting: upNext.isEmpty ? nil : upNext,
                      interruptedAccess: isWorking ? turnAccess : nil, chatState: savedChatState)
    }

    /// Version 0.2.0 could save one model's thread under another company's model, which then can't open it.
    /// Claude Code's ids are random (version 4), the others' go by time (version 7), so it's clear whose it is.
    /// The other one starts a new thread and reads the chat so far.
    private func untangle() {
        for i in members.indices {
            guard let id = members[i].nativeId, members.contains(where: { $0.provider != members[i].provider && $0.nativeId == id }),
                  (members[i].provider == .claude) != (id.dropFirst(14).first == "4") else { continue }
            members[i].nativeId = nil; members[i].seen = 0; members[i].contextUsed = nil
            if speaker == members[i].id { claudeSessionId = nil; contextUsed = nil }
        }
    }

    /// Members with the speaker's live settings written back.
    var synced: [Member] {
        members.map { m in
            guard m.id == speaker else { return m }
            var m = m; m.model = model; m.effort = effort; m.access = access; m.nativeId = claudeSessionId
            return m
        }
    }

    var isWorking: Bool { if case .working = state { return true }; return false }
}

/// Claude's models, by the aliases Claude Code accepts. The tool resolves each to its latest version.
struct ModelChoice: Identifiable {
    let id: String
    let name: String
    let hint: String
    static let claude = [
        ModelChoice(id: "fable", name: "Fable", hint: "Most capable. Uses your limit fastest."),
        ModelChoice(id: "opus", name: "Opus", hint: "Deep work and hard problems."),
        ModelChoice(id: "sonnet", name: "Sonnet", hint: "Fast and capable. A good default."),
        ModelChoice(id: "haiku", name: "Haiku", hint: "Quickest and lightest."),
    ]
    static let efforts = [("low", "Low"), ("medium", "Medium"), ("high", "High"), ("xhigh", "X-High"), ("max", "Max")]

    static func catalogKey(_ p: Provider) -> String { p == .grok ? "grokModels" : "gptModels" }

    static func catalogRows(_ p: Provider) -> [[String]]? {
        guard let data = UserDefaults.standard.data(forKey: catalogKey(p)) else { return nil }
        guard let raw = try? JSONDecoder().decode([[String]].self, from: data) else { return [] }
        return validatedCatalog(raw, provider: p)
    }

    static func validatedCatalog(_ raw: [[String]], provider p: Provider) -> [[String]] {
        var seen = Set<String>()
        return raw.compactMap { row in
            guard row.count >= 3, !row[0].isEmpty, !row[0].contains(where: { $0.isWhitespace }),
                  Provider.of(row[0]) == p, seen.insert(row[0]).inserted else { return nil }
            return [row[0], row[1].isEmpty ? row[0] : row[1], row[2], row.count > 3 ? row[3] : ""]
        }
    }

    /// GPT models as Codex lists them (refreshed from Codex whenever it starts), newest first.
    static var gpt: [ModelChoice] {
        if let list = catalogRows(.openai) {
            let current = list.filter { !$0[2].hasPrefix("Previous generation") && !$0[2].hasPrefix("Legacy") }
            let models = (current.isEmpty ? list : current).map { ModelChoice(id: $0[0], name: $0[1].replacingOccurrences(of: "-", with: " "), hint: $0[2].trimmingCharacters(in: .whitespaces)) }
            if !models.isEmpty { return models }
        }
        return [
            ModelChoice(id: "gpt-6.3-astra", name: "GPT 6.3 Astra", hint: "Our most capable and intuitive model."),
            ModelChoice(id: "gpt-6.2-sol", name: "GPT 6.2 Sol", hint: "Fast, go-to model for coding and everyday work."),
            ModelChoice(id: "gpt-6.1-terra", name: "GPT 6.1 Terra", hint: "Efficient model that excels at visual understanding and computer use."),
            ModelChoice(id: "gpt-6-luna", name: "GPT 6 Luna", hint: "Fast and affordable model for easier tasks."),
        ]
    }

    /// Grok's models as Grok Build lists them (refreshed whenever it starts).
    static var grok: [ModelChoice] {
        if let list = catalogRows(.grok), !list.isEmpty {
            return list.map { ModelChoice(id: $0[0], name: $0[1], hint: $0[2].isEmpty ? "" : $0[2].hasSuffix(".") ? $0[2] : $0[2] + ".") }
        }
        return [
            ModelChoice(id: "grok-4.7", name: "Grok 4.7", hint: "SpaceXAI's latest frontier model."),
            ModelChoice(id: "grok-4.7-build-fast", name: "Grok 4.7 Fast", hint: "Fast variant. 2x the price."),
            ModelChoice(id: "grok-4.6", name: "Grok 4.6", hint: "The previous model."),
            ModelChoice(id: "grok-4.5", name: "Grok 4.5", hint: "An older model."),
        ]
    }

    static func everyday(_ p: Provider) -> String {
        switch p {
        case .openai: (gpt.first { $0.id.contains("sol") } ?? gpt[0]).id
        case .grok: grok[0].id
        case .claude: "sonnet"
        }
    }

    static func list(for p: Provider) -> [ModelChoice] { p == .openai ? gpt : p == .grok ? grok : claude }

    /// The thinking levels a model takes: Claude's five, or what Codex lists for that GPT model.
    static func efforts(for model: String) -> [(String, String)] {
        if Provider.of(model) == .grok {
            let names = ["low": "Low", "medium": "Medium", "high": "High", "xhigh": "Extra High"]
            if let list = catalogRows(.grok),
               let m = list.first(where: { $0[0] == model }) {
                let ids = m[3].split(separator: ",").map(String.init).filter { names[$0] != nil }
                if !ids.isEmpty { return ["low", "medium", "high", "xhigh"].filter { ids.contains($0) }.map { ($0, names[$0]!) } }
            }
            return ["low", "medium", "high", "xhigh"].map { ($0, names[$0]!) }
        }
        guard Provider.of(model) == .openai else { return efforts }
        let names = ["low": "Low", "medium": "Medium", "high": "High", "xhigh": "X-High", "max": "Max", "ultra": "Ultra"]
        if let list = catalogRows(.openai),
           let m = list.first(where: { $0[0] == model }) {
            let ids = m[3].split(separator: ",").map(String.init).filter { names[$0] != nil }
            if !ids.isEmpty { return ids.map { ($0, names[$0]!) } }
        }
        return ["low", "medium", "high", "xhigh", "max", "ultra"].map { ($0, names[$0]!) }
    }

    /// "claude-opus-5-5" → "Opus 5.5"
    static func displayName(_ full: String?, fallback alias: String) -> String {
        if Provider.of(full ?? alias) == .grok { return grok.first { $0.id == (full ?? alias) }?.name ?? (full ?? alias).capitalized.replacingOccurrences(of: "-", with: " ") }
        if Provider.of(full ?? alias) == .openai { return gpt.first { $0.id == (full ?? alias) }?.name ?? (full ?? alias).uppercased().replacingOccurrences(of: "-", with: " ") }
        guard let full, full.hasPrefix("claude-") else { return claude.first { $0.id == alias }?.name ?? alias }
        let parts = full.dropFirst(7).split(separator: "-")
        guard let family = parts.first else { return full }
        let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) && $0.count <= 2 }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " \(version)")
    }
}
