import SwiftUI

/// Above a reply: what its model was handed before answering, and what it didn't get. Folded to one line.
struct HandoffLine: View {
    @Environment(AppModel.self) private var model
    let handoff: Handoff
    let agent: String
    @StateObject private var open = Box(false)
    @StateObject private var showSent = Box(false)

    private var headline: String {
        let from = handoff.from.isEmpty ? "the chat" : ListFormatter.localizedString(byJoining: handoff.from)
        return "Got \(handoff.messages) \(handoff.messages == 1 ? "message" : "messages") from \(from)"
    }
    private var rest: String {
        var p = ["~" + DetailsPanel.k(handoff.tokens) + " tokens"]
        if !handoff.left.isEmpty { p.append(handoff.sentRest == true ? "the rest goes with your next message" : "long outputs shortened") }
        return " · " + p.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.value.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 10)).foregroundStyle(Palette.text2)
                    (Text(headline).font(Fonts.small).foregroundColor(Palette.text2) + Text(rest).font(Fonts.small).foregroundColor(Palette.text3))
                        .lineLimit(1)
                    Image(systemName: open.value ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("What \(agent) was handed before this reply")
            if open.value {
                row("Carried", handoff.from.isEmpty ? "Your messages, as text"
                    : "Every message, as text" + (handoff.work.map { ", plus what the tools did: " + $0.joined(separator: ", ") }
                        ?? ": yours and \(ListFormatter.localizedString(byJoining: handoff.from))’s"))
                row("Not carried", handoff.left.isEmpty ? "Nothing that matters. Files, pictures and pages go as paths and links; a model’s private thinking stays its own" : handoff.left.joined(separator: " · "))
                row("Tokens", "~\(DetailsPanel.k(handoff.tokens)), read once by \(agent). Later turns use \(agent)’s own thread.")
                HStack(spacing: 16) {
                    Button("See what was sent") { showSent.value = true }
                        .buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                        .popover(isPresented: $showSent.value, arrowEdge: .bottom) { SentText(text: handoff.sent) }
                    if handoff.about != nil, let s = model.selected {
                        Button(handoff.sentRest == true ? "Don’t send the rest" : "Send the rest too") { model.sendRest(of: handoff, in: s) }
                            .buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                            .help("Adds the full outputs to your next message to \(agent)")
                    }
                }
            }
        }
        .padding(.horizontal, open.value ? 12 : 0).padding(.vertical, open.value ? 10 : 0)
        .background(open.value ? Palette.surface : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(open.value ? Palette.border : .clear))
        .fixedSize(horizontal: !open.value, vertical: false)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label).font(Fonts.small).foregroundStyle(Palette.text3).frame(width: 84, alignment: .leading)
            Text(value).font(Fonts.small).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Exactly what Harness put before the message, so nothing about a hand-off is hidden.
private struct SentText: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sent with your message").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Spacer()
                CopyButton(text: { text })
            }
            ScrollView {
                Text(text).font(Fonts.mono).foregroundStyle(Palette.text2).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16).frame(width: 520, height: 420)
    }
}

/// Under a reply: what it used.
struct TokenMeta: View {
    let use: TokenUse
    var body: some View {
        Text("\(DetailsPanel.k(use.read)) read" + (use.cached > 0 ? " (\(DetailsPanel.k(use.cached)) cached)" : "") + " · \(DetailsPanel.k(use.written)) written")
            .font(Fonts.small).foregroundStyle(Palette.text3)
            .help("Tokens this reply used, as the model’s tool reported them. Cached tokens were read before and count less against most plans.")
    }
}

/// Details › Overview: tokens in this chat by model, and what hand-offs re-sent.
struct TokensBlock: View {
    let session: Session
    @StateObject private var open = Box(false)

    private struct Row: Identifiable { let id: String; let provider: Provider; var use = TokenUse(); var replies = 0 }

    private var rows: [Row] {
        var out: [Row] = []
        for m in session.messages where m.author == .claude {
            guard let t = m.tokens else { continue }
            let agent = m.agent
            if let i = out.firstIndex(where: { $0.id == agent }) { out[i].use = out[i].use + t; out[i].replies += 1 }
            else { out.append(Row(id: agent, provider: m.provider, use: t, replies: 1)) }
        }
        return out.sorted { $0.use.total > $1.use.total }
    }

    var body: some View {
        let rows = rows
        let total = rows.reduce(0) { $0 + $1.use.total }
        let handoffs = session.messages.compactMap(\.handoff)
        if total > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Button { open.value.toggle() } label: {
                    HStack(spacing: 6) {
                        Text("Tokens in this chat").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text3)
                            .rotationEffect(.degrees(open.value ? 90 : 0))
                        Spacer(minLength: 4)
                        Text(DetailsPanel.k(total)).font(Fonts.smallStrong).foregroundStyle(Palette.text).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                GeometryReader { g in
                    HStack(spacing: 2) {
                        ForEach(rows) { r in
                            RoundedRectangle(cornerRadius: 3).fill(color(r.provider))
                                .frame(width: max(4, (g.size.width - CGFloat(rows.count - 1) * 2) * CGFloat(r.use.total) / CGFloat(total)))
                        }
                    }
                }
                .frame(height: 4)
                if open.value {
                ForEach(rows) { r in
                    HStack(alignment: .top, spacing: 12) {
                        Avatar(provider: r.provider, size: 20)
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 8) {
                                Text(r.id).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                                Text(DetailsPanel.k(r.use.total)).font(Fonts.small).foregroundStyle(Palette.text)
                            }
                            Text("\(DetailsPanel.k(r.use.read)) read (\(DetailsPanel.k(r.use.cached)) cached) · \(DetailsPanel.k(r.use.written)) written · \(r.replies) \(r.replies == 1 ? "reply" : "replies")")
                                .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                }
                if open.value {
                    Text("Added up over every step. A model reads its instructions, tools and the whole chat again each step; the cached part counts for much less.")
                        .font(Fonts.small).foregroundStyle(Palette.text3).fixedSize(horizontal: false, vertical: true)
                }
                if open.value, let b = session.background, b.total > 0 {
                    Text("Titles and summaries, written by Haiku in the background, used ~\(DetailsPanel.k(b.total)) more.")
                        .font(Fonts.small).foregroundStyle(Palette.text3).fixedSize(horizontal: false, vertical: true)
                }
                if open.value && !handoffs.isEmpty {
                    Rectangle().fill(Palette.border).frame(height: 1)
                    Text("\(handoffs.count) \(handoffs.count == 1 ? "hand-off" : "hand-offs") re-sent ~\(DetailsPanel.k(handoffs.reduce(0) { $0 + $1.tokens })) tokens of chat to a model that hadn’t seen it.")
                        .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func color(_ p: Provider) -> Color {
        switch p { case .claude: Palette.claude; case .openai: Palette.text; case .grok: Palette.text3 }
    }
}

/// + › Tools for this chat: what Claude is told about. Off = not in this chat at all, so each call reads less.
struct ToolsMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        let t = session.tools
        // One that's off isn't started, so Claude Code no longer lists it; it stays here to turn back on.
        let listed = session.setup?.connections.map(\.id) ?? []
        let connections = listed + t.offConnections.filter { !listed.contains($0) }
        let plugins = Array(Set((session.setup?.pluginIds ?? []) + t.offPlugins)).sorted()
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                head("Claude Code extras")
                row("Extra built-in tools", "Artifacts, workflows, worktrees, notebooks, messaging other sessions", on: t.extras) { v in
                    var n = t; n.extras = v; model.setTools(session, n)
                }
                if !connections.isEmpty {
                    divider; head("Connections")
                    ForEach(connections, id: \.self) { c in
                        row(Self.name(c), nil, on: !t.offConnections.contains(c)) { v in
                            var n = t; n.offConnections.removeAll { $0 == c }; if !v { n.offConnections.append(c) }; model.setTools(session, n)
                        }
                    }
                }
                if !plugins.isEmpty {
                    divider; head("Plugins and their skills")
                    ForEach(plugins, id: \.self) { p in
                        row(p.components(separatedBy: "@").first ?? p, nil, on: !t.offPlugins.contains(p)) { v in
                            var n = t; n.offPlugins.removeAll { $0 == p }; if !v { n.offPlugins.append(p) }; model.setTools(session, n)
                        }
                    }
                }
                if connections.isEmpty && plugins.isEmpty {
                    Text("Connections and plugins show here after Claude’s first reply in this chat.")
                        .font(Fonts.small).foregroundStyle(Palette.text3).padding(.horizontal, 12).padding(.top, 8)
                }
                Text("Off: Claude doesn’t see it in this chat, so each turn reads less. Applies from your next message. New chats start with your last choice.")
                    .font(Fonts.small).foregroundStyle(Palette.text3).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
            }
            .padding(.vertical, 8)
        }
        .frame(width: 320).frame(maxHeight: 520)
    }

    static func name(_ id: String) -> String { (id.components(separatedBy: ":").last ?? id).replacingOccurrences(of: "claude.ai ", with: "") }

    private func head(_ s: String) -> some View {
        Text(s).font(Fonts.smallStrong).foregroundStyle(Palette.text3).padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
    }
    private var divider: some View { Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 4) }
    private func row(_ title: String, _ sub: String?, on: Bool, set: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Fonts.body).foregroundStyle(on ? Palette.text : Palette.text2)
                if let sub { Text(sub).font(Fonts.small).foregroundStyle(Palette.text3).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            Switch(on: Binding(get: { on }, set: set))
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}

// MARK: Tools a folder doesn't use

/// What Claude used across a folder's chats: connections, plugins (through their skills and helpers),
/// and the extra built-in tools. A skill or helper from before this was kept counts as "maybe any plugin".
struct FolderToolUse {
    var chats = 0
    var servers: Set<String> = []     // tool prefixes, "mcp__claude_ai_Figma"
    var plugins: Set<String> = []     // plugin names, "figma"
    var extras = false
    var anyPlugin = false
}

/// What to offer turning off in a folder, from its current tools.
struct ToolHint: Equatable {
    var connections: [String]
    var plugins: [String]
    var extras: Bool
    var chats: Int
}

extension AppModel {
    static let hintChats = 10

    func toolUse(in folder: URL) -> FolderToolUse {
        var u = FolderToolUse()
        let path = folder.standardizedFileURL.path
        for s in sessions where s.folder.standardizedFileURL.path == path {
            let claude = s.messages.filter { $0.author == .claude && $0.provider == .claude }
            guard !claude.isEmpty else { continue }
            u.chats += 1
            for st in claude.flatMap({ $0.steps ?? [] }) {
                if st.tool.hasPrefix("mcp__") { u.servers.insert(st.tool.components(separatedBy: "__").prefix(2).joined(separator: "__")) }
                if ToolChoice.extraTools.contains(st.tool) { u.extras = true }
                if st.kind == .skill || st.kind == .helper || ["Skill", "Task", "Agent"].contains(st.tool) {
                    if let name = st.uses { if name.contains(":") { u.plugins.insert(name.components(separatedBy: ":")[0]) } }
                    else { u.anyPlugin = true }
                }
            }
        }
        return u
    }

    /// Offered once a folder has enough Claude chats to tell, unless you said not now in the last two weeks.
    func toolHint(for s: Session) -> ToolHint? {
        guard s.provider == .claude, !s.isCollab, let setup = s.setup else { return nil }
        let key = s.folder.standardizedFileURL.path
        if let until = (UserDefaults.standard.dictionary(forKey: "toolHintSnoozed")?[key] as? Date), until > Date() { return nil }
        let u = toolUse(in: s.folder)
        guard u.chats >= Self.hintChats else { return nil }
        let connections = setup.connections.map(\.id).filter { !u.servers.contains(ToolChoice.prefix($0)) && !s.tools.offConnections.contains($0) }
        let plugins = u.anyPlugin ? [] : setup.pluginIds.filter { !u.plugins.contains($0.components(separatedBy: "@")[0]) && !s.tools.offPlugins.contains($0) }
        let extras = !u.extras && s.tools.extras
        guard !connections.isEmpty || !plugins.isEmpty || extras else { return nil }
        return ToolHint(connections: connections, plugins: plugins, extras: extras, chats: u.chats)
    }

    /// Turn off here: this chat now, and new chats in this folder from now on.
    func applyToolHint(_ h: ToolHint, to s: Session) {
        var t = s.tools
        t.offConnections += h.connections
        t.offPlugins += h.plugins
        if h.extras { t.extras = false }
        ToolChoice.setForFolder(s.folder.standardizedFileURL.path, t)
        setTools(s, t)
    }

    func snoozeToolHint(for s: Session) {
        var all = UserDefaults.standard.dictionary(forKey: "toolHintSnoozed") ?? [:]
        all[s.folder.standardizedFileURL.path] = Date().addingTimeInterval(14 * 86400)
        UserDefaults.standard.set(all, forKey: "toolHintSnoozed")
    }
}

/// Above the message bar: tools Claude hasn't used in this folder, with one click to turn them off here.
struct ToolHintCard: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let hint: ToolHint
    let dismiss: () -> Void

    private var what: String {
        var p: [String] = []
        if !hint.connections.isEmpty { p.append(hint.connections.count == 1 ? "1 connection" : "\(hint.connections.count) connections") }
        if !hint.plugins.isEmpty { p.append(hint.plugins.count == 1 ? "1 plugin" : "\(hint.plugins.count) plugins") }
        if hint.extras { p.append("the extra tools") }
        return ListFormatter.localizedString(byJoining: p).replacingOccurrences(of: " and ", with: " or ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "powerplug").font(.system(size: 13)).foregroundStyle(Palette.text2)
            VStack(alignment: .leading, spacing: 0) {
                Text("Claude hasn’t used \(what) in \(hint.chats) chats here").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Text("Turning them off for this folder makes each turn read less. You can turn any back on in + › Tools for this chat.")
                    .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            PrimaryButton(label: "Turn off here") { model.applyToolHint(hint, to: session); dismiss() }
                .help((hint.connections.map(ToolsMenu.name) + hint.plugins.map { $0.components(separatedBy: "@")[0] } + (hint.extras ? ["Extra built-in tools"] : [])).joined(separator: ", "))
            GhostButton(label: "Not now") { model.snoozeToolHint(for: session); dismiss() }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

/// Shows the hint between replies, never while Claude is working.
struct ToolHintSlot: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var hidden = Box(false)

    var body: some View {
        if !hidden.value, !session.isWorking, let h = model.toolHint(for: session) {
            ToolHintCard(session: session, hint: h) { hidden.value = true }
                .frame(maxWidth: 720).padding(.horizontal, 24).padding(.bottom, 8)
                .frame(maxWidth: .infinity)
        }
    }
}

extension AppModel {
    /// Marks a hand-off's shortened outputs to go, in full, with the next message to the model that got it.
    func sendRest(of h: Handoff, in s: Session) {
        guard let i = s.messages.lastIndex(where: { $0.handoff == h }) else { return }
        s.messages[i].handoff?.sentRest = h.sentRest == true ? nil : true
        save(s)
    }

    /// The full outputs you asked to send, for the model answering now; once.
    func rest(for modelId: String, in s: Session) -> String? {
        var out: [String] = []
        for i in s.messages.indices where s.messages[i].handoff?.sentRest == true && (s.messages[i].speaker ?? s.model) == modelId {
            let ids = Set(s.messages[i].handoff?.about ?? [])
            out += s.messages.filter { ids.contains($0.id) }.compactMap { $0.toolWork(full: true) }
            s.messages[i].handoff?.sentRest = nil
            s.messages[i].handoff?.about = nil
            s.messages[i].handoff?.left = []
        }
        return out.isEmpty ? nil : "<full_outputs>\nThe outputs that were shortened before, in full:\n\n" + out.joined(separator: "\n\n") + "\n</full_outputs>"
    }
}
