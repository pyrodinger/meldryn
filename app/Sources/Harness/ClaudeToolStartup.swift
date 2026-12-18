import Foundation

/// Startup hint only. This never grants or denies permission to use a tool.
enum ClaudeConnectors {
    case standard, discoverInBackground, deferDiscovery

    init(request: String, folder: URL) {
        self = NoToolsInstruction.found(in: request, connections: ClaudeEngine.usuallyUp(folder) ?? []) ? .deferDiscovery : .standard
    }

    // Use the task's actual user message. The assembled delta may contain only
    // teammate output, and a quoted or forged "User:" line must have no effect.
    static func forTurn(_ user: ChatMessage?, in chat: Session) -> Self {
        guard let user, user.author == .you, user.quote == nil, user.heard == nil,
              user.checkIn == nil, user.linked != true, user.inherited != true,
              user.files?.isEmpty != false, chat.linkedAsk == nil, chat.linkedAccess == nil,
              chat.plan?.phase != .running, chat.takeoverAccess == nil, chat.covering == nil
        else { return .standard }
        let scope = Self(request: user.text, folder: chat.folder)
        // A fresh, direct source task can start with the CLI's built-in tools.
        // Never infer this from teammate text, a continuation or a resumed thread.
        guard scope == .standard, chat.provider == .claude, !chat.isCollab,
              chat.claudeSessionId == nil, chat.chatState.handoff == nil,
              chat.messages.count == 1, chat.messages.first?.id == user.id,
              user.text.firstMatch(of: #/^\s*(?i:(?:please\s+)?(?:investigate|debug|fix|inspect|review|read|refactor|implement|update|edit|test))\s+/#) != nil,
              user.text.firstMatch(of: #/(?:^|[\s`])(?:[\w-]+\/)*[\w-]+\.(?i:swift|py|[cm]?[jt]sx?|go|rs|rb|java|kt|cs|cpp|c|h|php|html|css|vue|sh|sql)(?=[\s`,.:;)]|$)/#) != nil
        else { return scope }
        return .discoverInBackground
    }
}

extension ModelEngine {
    func send(_ prompt: String, attachments: [URL], connectors: ClaudeConnectors) throws {
        if let claude = self as? ClaudeEngine {
            try claude.sendRequest(prompt, attachments: attachments, connectors: connectors)
        } else {
            try send(prompt, attachments: attachments)
        }
    }
}

/// Claude can answer mcp_status before it has discovered all the servers.
/// A changing first-turn tool list can invalidate the cached prompt.
struct ClaudeToolStartup {
    private struct Server: Equatable {
        let status: String
        let tools: Set<String>
    }

    private let expected: Set<String>
    private let disabled: Set<String>
    private var snapshot: [String: Server]?
    private var changedAt: TimeInterval = 0
    private var firstStatus: TimeInterval?
    var localStart = false
    private var latestPoll = 0
    private var complete: Bool {
        guard let snapshot else { return false }
        return expected.isSubset(of: snapshot.keys) && !snapshot.values.contains { $0.status == "pending" }
    }
    /// Usually up, but no longer listed although everything that is listed has settled.
    var gone: Set<String> {
        guard !localStart, let snapshot, !snapshot.isEmpty, !snapshot.values.contains(where: { $0.status == "pending" }) else { return [] }
        return expected.subtracting(snapshot.keys)
    }
    private(set) var poll = 0
    let start = ProcessInfo.processInfo.systemUptime

    init(expected: Set<String>, disabled: [String]) {
        self.disabled = Set(disabled)
        self.expected = expected.subtracting(disabled)
    }

    mutating func nextPoll() -> String {
        poll += 1
        return "settle-\(poll)"
    }

    /// A nil result keeps the prompt on hold. Only a complete, stable
    /// snapshot can replace a folder's known connections.
    mutating func observe(_ servers: [[String: Any]], poll number: Int, elapsed: TimeInterval) -> Set<String>? {
        guard number > latestPoll else { return nil }
        latestPoll = number
        var current: [String: Server] = [:]
        for row in servers {
            guard let name = row["name"] as? String, !name.isEmpty,
                  let status = row["status"] as? String, !status.isEmpty else {
                snapshot = nil
                return nil
            }
            if disabled.contains(name) { continue }
            guard current[name] == nil, let rows = (row["tools"] ?? []) as? [[String: Any]] else {
                snapshot = nil
                return nil
            }
            var names = Set<String>()
            for tool in rows {
                guard let id = tool["name"] as? String, !id.isEmpty, names.insert(id).inserted else {
                    snapshot = nil
                    return nil
                }
            }
            current[name] = Server(status: status, tools: names)
        }
        if firstStatus == nil { firstStatus = elapsed }
        if current != snapshot {
            snapshot = current
            changedAt = elapsed
            return nil
        }
        guard complete, elapsed >= 1.5, elapsed - changedAt >= 0.25 else { return nil }
        return Set(current.compactMap { $0.value.status == "connected" ? $0.key : nil })
    }

    func deadline(resuming: Bool) -> TimeInterval {
        // Give local tools one more poll after the CLI is responsive. Claude
        // Code can discover slower servers via ToolSearch during the turn.
        // A partial snapshot must never replace the folder's connection history.
        if localStart && !resuming { return min(3, (firstStatus ?? 3) + 0.35) }
        // A new CLI that never answers status polls still gets the old 3s
        // fallback. Give a visible connection in progress the full 6s.
        // A catalog that just became complete needs time for one more
        // independent poll. A stalled connector gets no extra wait.
        if complete { return min(6.6, max(6, changedAt + 0.55)) }
        return resuming || snapshot != nil ? 6 : 3
    }
}

/// A chat that opened without connected tools looked for one anyway. Its own words settle whether it may use it.
struct MissedTool {
    static let hint = "<system-reminder>Connected tools aren't loaded for this message because it asks for no tools. If the user's own words still call for one, look for it with ToolSearch and the app will connect it.</system-reminder>"
    static let resume = "<system-reminder>The app, not the user, paused this reply to connect the tools you looked for. They're ready now: continue the user's last message. It asked for no tools, so use one only where the user's own words call for it.</system-reminder>"
    private var searches: Set<String> = []
    private var running: [String: String] = [:]    // the reply's own unfinished tool calls: id → tool
    private var background: Set<String> = []       // helpers and commands that go on after their call returned
    private var missed = false

    /// A tool was missing and nothing is under way that reconnecting would cut off: no command, card or helper.
    var ready: Bool { missed && running.isEmpty && background.isEmpty }

    /// Notes a search that found nothing, or a connected tool that doesn't exist, and what is still under way.
    mutating func observe(_ row: [String: Any]) {
        if row["type"] as? String == "result" { missed = false; running = [:]; searches = []; return }
        if row["subtype"] as? String == "task_notification" {
            if let id = row["tool_use_id"] as? String { background.remove(id) } else { background = [] }
            return
        }
        guard let blocks = (row["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return }
        let own = !(row["parent_tool_use_id"] is String)
        for b in blocks {
            if b["type"] as? String == "tool_use", let id = b["id"] as? String, let name = b["name"] as? String {
                if own { running[id] = name }
                if name == "ToolSearch" || name.hasPrefix("mcp__") { searches.insert(id) }
            }
            guard b["type"] as? String == "tool_result", let id = b["tool_use_id"] as? String else { continue }
            let said = b["content"] as? String ?? (b["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
            if let name = running.removeValue(forKey: id),
               name == "Monitor" || name == "Bash" && said.hasPrefix("Command running in background") ||
               ["Agent", "Task"].contains(name) && said.hasPrefix("Async agent launched") { background.insert(id) }
            if searches.remove(id) != nil,
               said.contains("No matching deferred tools found") || said.contains("No such tool available: mcp__") { missed = true }
        }
    }
}
