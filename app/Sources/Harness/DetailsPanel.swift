import SwiftUI

struct DetailsToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.toggleDetails() } label: {
            Image(systemName: "sidebar.right").font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.text2)
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.detailsVisible ? "Hide details" : "Show details")
        .help(model.detailsVisible ? "Hide details (⌘I)" : "Show details (⌘I)")
    }
}

/// The panel beside a session, built around who is in it: the project at the top,
/// one card per model (what it's doing, how full its context is, how much it has left),
/// then everything the session can reach.
struct DetailsPanel: View {
    static let minimumWidth = 288.0
    @Environment(AppModel.self) private var model
    let session: Session
    var maximumWidth: Double = 760
    @StateObject private var dragFrom = Box<Double?>(nil)
    @StateObject private var showContext = Box(false)

    /// One scroll of sections, like Claude's; Browser, Terminal and Changes open in place with a way
    /// back. Its width is yours: drag the left edge. Nothing in it changes the width.
    var body: some View {
        VStack(spacing: 0) {
            if model.panelTab == .overview {
                HStack(spacing: 2) {
                    MemberChips(session: session, showsRoster: true)
                    DetailsToggle()
                }
                .padding(.leading, 17).padding(.trailing, 12)
                .frame(height: 38).padding(.top, 1)
                overview
            } else {
                PaneHeader(session: session)
                switch model.panelTab {
                case .changes: ScrollView { ChangesView(session: session).padding(16) }
                case .browser: BrowserPane(session: session)
                case .terminal: TerminalPane(session: session)
                case .overview: EmptyView()
                }
            }
        }
        .frame(width: min(maximumWidth, max(Self.minimumWidth, model.panelWidth)))
        .overlay(alignment: .leading) {
            Rectangle().fill(Palette.border).frame(width: 1)
                .overlay {
                    // The grab area, wider than the line.
                    Color.clear.frame(width: 8).contentShape(Rectangle())
                        .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { g in
                                let start = dragFrom.value ?? model.panelWidth
                                if dragFrom.value == nil { dragFrom.value = start }
                                model.panelWidth = min(maximumWidth, max(Self.minimumWidth, start - g.translation.width))
                            }
                            .onEnded { _ in dragFrom.value = nil })
                }
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    if session.isCollab {
                        ForEach(session.synced.filter { !$0.once }) { m in ModelCard(session: session, member: m) }
                    } else {
                        ModelCard(session: session)
                    }
                }
                line
                WhereBlock(session: session)
                let notes = PanelLists.notes(session)
                if !notes.isEmpty {
                    line
                    NotesSection(notes: notes)
                }
                let edits = PanelLists.edits(session)
                if !edits.isEmpty {
                    line
                    ChangesSection(edits: edits)
                }
                line
                ToolsSection(session: session)
                line
                ChatFilesView(session: session)
                line
                EnvironmentSection(session: session)
                if let setup = session.setup, !setup.connections.isEmpty {
                    line
                    ConnectorsSection(session: session, setup: setup)
                }
                line
                PanelRow(systemImage: "eye", title: "Context preview", action: { showContext.value = true }) {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.text3)
                }
                .sheet(isPresented: $showContext.value) { ContextPreview(session: session) }
                TokensBlock(session: session)
            }
            .padding(.leading, 17).padding(.trailing, 16).padding(.top, 5).padding(.bottom, 14)
        }
    }

    private var line: some View { Rectangle().fill(Palette.border).frame(height: 1).padding(.horizontal, -16) }

    /// Reads .git/HEAD directly: no process, no cost.
    static func branch(in folder: URL) -> String? {
        guard let head = try? String(contentsOf: folder.appendingPathComponent(".git/HEAD"), encoding: .utf8) else { return nil }
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.hasPrefix("ref: refs/heads/") ? String(line.dropFirst(16)) : String(line.prefix(7))
    }

    static func k(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%gM", (Double(n) / 100_000).rounded() / 10)
            : n >= 1000 ? String(format: "%.1fK", Double(n) / 1000).replacingOccurrences(of: ".0K", with: "K") : "\(n)"
    }
}

// MARK: Workspace: the folder, then small tags for branch, instructions and memory.

private struct WorkspaceBlock: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "folder").font(.system(size: 14)).foregroundStyle(Palette.text2).frame(width: 16, height: 20)
                VStack(alignment: .leading, spacing: 0) {
                    if noFolder {
                        Text("No project folder").font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                        Text("On this Mac").font(Fonts.small).foregroundStyle(Palette.text2)
                    } else {
                        Text(session.folder.lastPathComponent).font(Fonts.bodyStrong).foregroundStyle(Palette.text).lineLimit(1)
                        Text("\((session.folder.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath) · on this Mac")
                            .font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1).truncationMode(.head)
                    }
                }
                Spacer(minLength: 8)
                if noFolder {
                    Button("Choose") { model.chooseFolder(for: session) }
                        .buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent).frame(height: 20)
                }
            }
            let tags = self.tags
            if !tags.isEmpty {
                Flow(spacing: 8) {
                    ForEach(tags, id: \.1) { icon, label in
                        HStack(spacing: 8) {
                            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(Palette.text2)
                            Text(label).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(1)
                        }
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private var noFolder: Bool { session.folder == model.scratch }

    private var tags: [(String, String)] {
        var t: [(String, String)] = []
        if !noFolder {
            if let b = DetailsPanel.branch(in: session.folder) { t.append(("arrow.triangle.branch", b)) }
            for name in ["CLAUDE.md", "AGENTS.md"] where FileManager.default.fileExists(atPath: session.folder.appendingPathComponent(name).path) {
                t.append(("doc.text", name))
            }
        }
        if let folder = session.setup?.memoryFolder {
            let n = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.filter { $0.hasSuffix(".md") && $0 != "MEMORY.md" }.count ?? 0
            if n > 0 { t.append(("pin", "\(n) \(n == 1 ? "memory" : "memories")")) }
        }
        return t
    }
}

// MARK: One card per model.

private struct ModelCard: View {
    @Environment(AppModel.self) private var model
    let session: Session
    var member: Member? = nil

    /// The member speaking now reads the session's live values; the others, what they kept.
    private var speaking: Bool { member == nil || member?.id == session.speaker }
    private var modelId: String { member?.model ?? session.model }
    private var effort: String { member?.effort ?? session.effort }
    private var provider: Provider { Provider.of(modelId) }
    private var working: Bool { speaking && session.isWorking }

    @StateObject private var open = Box(false)
    private var full: Double? {
        let used = speaking ? session.contextUsed : member?.contextUsed, window = speaking ? session.contextWindow : member?.contextWindow
        guard let used, let window, window > 0 else { return nil }
        return min(1, Double(used) / Double(window))
    }

    /// One row: who, its role, how full it is. Opens to its thinking level, what it's doing, and Compact.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.value.toggle() } } label: {
                HStack(spacing: 8) {
                    Avatar(provider: provider, size: 16)
                    ModelName(name: ModelChoice.short(modelId), provider: provider)
                    if let member { Text(member.role.name).font(Fonts.small).foregroundStyle(Palette.text3) }
                    Spacer(minLength: 8)
                    if let full {
                        Circle().stroke(Palette.surface2, lineWidth: 2)
                            .overlay(Circle().trim(from: 0, to: full).stroke(full > 0.8 ? Palette.red : provider.tint, style: .init(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90)))
                            .frame(width: 11, height: 11)
                        Text("\(Int((full * 100).rounded()))%").font(Fonts.small).foregroundStyle(full > 0.8 ? Palette.red : Palette.text2).monospacedDigit()
                    }
                }
                .frame(height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("How much of its context is used. Click for more.")
            if open.value {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        Text("Thinking: \(ModelChoice.efforts(for: modelId).first { $0.0 == effort }?.1 ?? effort.capitalized)")
                        if working, case let .working(_, activity) = session.state { Text("· \(activity)").lineLimit(1) }
                        else if let member, session.isWorking, session.turns.contains(member.id) { Text("· Up next") }
                    }
                    .font(Fonts.small).foregroundStyle(Palette.text2)
                    ContextMeter(session: session, used: speaking ? session.contextUsed : member?.contextUsed,
                                 window: speaking ? session.contextWindow : member?.contextWindow, canCompact: speaking)
                }
                .padding(.leading, 24).padding(.bottom, 4)
            }
        }
    }
}

private struct Allowance: View {
    let label: String
    let left: Double
    let resets: Date?
    var tint: Color = Palette.claude

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label).font(Fonts.small).foregroundStyle(Palette.text2)
                Spacer(minLength: 4)
                Text("\(Int((max(0, left) * 100).rounded()))% left").font(Fonts.smallStrong).foregroundStyle(Palette.text)
            }
            Bar(fraction: left, color: tint)
            if let resets {
                let today = Calendar.current.isDateInToday(resets)
                Text("Resets \(resets.formatted(today ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated)))")
                    .font(Fonts.small).foregroundStyle(Palette.text3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: What the session can reach: connections as chips with a status dot.

/// Connections that need signing in, each with Connect: Claude Code's own `claude mcp login`,
/// which opens the sign-in page in the browser. The next reply picks the connection up.
private struct SignInBlock: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let setup: SetupInfo

    var body: some View {
        let waiting = setup.connections.filter { $0.status == "needs-auth" && !$0.id.isEmpty }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Needs sign-in").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                CountBadge(count: waiting.count)
            }
            VStack(spacing: 0) {
                ForEach(waiting, id: \.id) { c in
                    HStack(spacing: 8) {
                        ConnectionLogo(name: c.name)
                        Text(c.name).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(1)
                        Spacer(minLength: 8)
                        if model.signingIn.contains(c.id) {
                            Text("Finish in your browser…").font(Fonts.small).foregroundStyle(Palette.text2)
                        } else {
                            Button { model.signIn(c.id, in: session) } label: {
                                Text("Connect").font(Fonts.smallStrong).foregroundStyle(Palette.onColor)
                                    .padding(.horizontal, 12).frame(height: 28)
                                    .background(Palette.accentFill, in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain).help("Open \(c.name)'s sign-in page in your browser")
                        }
                    }
                    .padding(.leading, 8).padding(.trailing, 4).frame(height: 40)
                }
            }
            .padding(4)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
            Text("Opens the sign-in page in your browser. New replies use it right away.").font(Fonts.small).foregroundStyle(Palette.text3)
        }
    }
}

private struct ReachBlock: View {
    let setup: SetupInfo
    @StateObject private var all = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Can reach").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                Spacer()
                Text("\(setup.skills) skills · \(setup.plugins) plugins").font(Fonts.small).foregroundStyle(Palette.text3)
            }
            let sorted = setup.connections.sorted { Self.rank($0.status) < Self.rank($1.status) }
            let shown = all.value ? sorted : Array(sorted.prefix(7))
            Flow(spacing: 8) {
                ForEach(shown, id: \.name) { c in
                    HStack(spacing: 8) {
                        ConnectionLogo(name: c.name)
                            .overlay(alignment: .bottomTrailing) {
                                Circle().fill(Self.color(c.status)).frame(width: 6, height: 6)
                                    .overlay(Circle().strokeBorder(Palette.surface, lineWidth: 1.5).frame(width: 8, height: 8))
                                    .offset(x: 3, y: 3)
                            }
                        Text(c.name).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(1)
                    }
                    .padding(.leading, 8).padding(.trailing, 12).frame(height: 24)
                    .background(Palette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.border))
                    .help("\(c.name): \(Self.label(c.status))")
                }
            }
            if sorted.count > 7 {
                Button(all.value ? "Show fewer" : "+\(sorted.count - 7) more") { all.value.toggle() }
                    .buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
            }
        }
    }

    private static func rank(_ s: String) -> Int { ["connected": 0, "needs-auth": 1, "failed": 2, "pending": 3][s] ?? 3 }
    private static func color(_ s: String) -> Color {
        switch s { case "connected": Palette.green; case "failed": Palette.red; case "needs-auth": Palette.amber; default: Palette.text3 }
    }
    private static func label(_ s: String) -> String {
        ["connected": "Connected", "needs-auth": "Needs sign-in", "failed": "Failed", "pending": "Connecting"][s] ?? s.capitalized
    }
}

// MARK: Parts

/// Lays children left to right and wraps to the next line.
struct Flow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty && rows[rows.count - 1].width + spacing + s.width > width { rows.append(Row()) }
            var r = rows[rows.count - 1]
            r.width += (r.items.isEmpty ? 0 : spacing) + s.width
            r.height = max(r.height, s.height)
            r.items.append(i)
            rows[rows.count - 1] = r
        }
        return rows
    }
}

struct Ring: View {
    let fraction: Double
    let color: Color
    var size: CGFloat = 16
    var width: CGFloat = 2.5
    var body: some View {
        ZStack {
            Circle().stroke(Palette.surface2, lineWidth: width)
            Circle().trim(from: 0, to: min(1, max(0, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(width / 2)
        .frame(width: size, height: size)
    }
}

struct Bar: View {
    let fraction: Double
    let color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.surface2)
                Capsule().fill(color).frame(width: g.size.width * CGFloat(min(1, max(0, fraction))))
            }
        }
        .frame(height: 4)
    }
}

struct CountBadge: View {
    let count: Int
    var body: some View {
        Text("\(count)").font(Fonts.smallStrong).foregroundStyle(Palette.text).monospacedDigit()
            .padding(.horizontal, 8).frame(minWidth: 20, minHeight: 20)
            .background(Palette.surface2, in: Capsule())
    }
}

/// How full this chat's context is, in the card where you can see it: used, of how much, and Compact.
/// Turns red past 80%; when it fills, the model summarises older messages.
private struct ContextMeter: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let used: Int?
    let window: Int?
    var canCompact = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let (used, window, pct) = numbers {
                HStack(spacing: 6) {
                    Text("Context").font(Fonts.small).foregroundStyle(Palette.text2)
                    Text("\(Int((pct * 100).rounded()))%").font(Fonts.smallStrong).foregroundStyle(pct > 0.8 ? Palette.red : Palette.text)
                    Text("· \(DetailsPanel.k(used)) of \(DetailsPanel.k(window))").font(Fonts.small).foregroundStyle(Palette.text3).monospacedDigit()
                    Spacer(minLength: 4)
                    if canCompact {
                        Button("Compact") { model.send("/compact", in: session) }
                            .buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                            .disabled(session.isWorking)
                            .help("Summarise older messages to free up space")
                    }
                }
                Bar(fraction: pct, color: pct > 0.8 ? Palette.red : Palette.accent)
            } else {
                Bar(fraction: 0, color: Palette.accent)
                Text("Shows after the first reply.").font(Fonts.small).foregroundStyle(Palette.text3)
            }
        }
    }

    private var numbers: (Int, Int, Double)? {
        guard let used, let window, window > 0 else { return nil }
        return (used, window, min(1, Double(used) / Double(window)))
    }
}

/// A connection's own logo, in the text colour (Simple Icons, CC0). Unknown ones get a plug.
struct ConnectionLogo: View {
    let name: String

    var body: some View {
        Group {
            if let image = Self.image(for: name) {
                Image(nsImage: image).resizable().renderingMode(.template).interpolation(.high)
            } else {
                Image(systemName: "powerplug").resizable().scaledToFit()
            }
        }
        .foregroundStyle(Palette.text)
        .frame(width: 12, height: 12)
    }

    /// Connection names vary ("figma-desktop", "Google Drive", "claude.ai Claude Docs"): match on squashed words.
    private static let slugs: [(String, String)] = [
        ("claude", "anthropic"), ("anthropic", "anthropic"), ("figma", "figma"), ("github", "github"), ("vercel", "vercel"),
        ("supabase", "supabase"), ("gmail", "gmail"), ("googledrive", "googledrive"), ("googlecalendar", "googlecalendar"),
        ("atlassian", "atlassian"), ("jira", "jira"), ("snowflake", "snowflake"), ("databricks", "databricks"),
        ("elevenlabs", "elevenlabs"), ("notion", "notion"), ("slack", "slack"), ("linear", "linear"),
    ]
    private static var cache: [String: NSImage?] = [:]

    static func image(for name: String) -> NSImage? {
        let key = name.lowercased().filter { $0.isLetter || $0.isNumber }
        if let hit = cache[key] { return hit }
        let slug = slugs.first { key.contains($0.0) }?.1
        let image = slug.flatMap { Bundle.main.resourceURL?.appendingPathComponent("Connections/\($0).svg") }.flatMap(NSImage.init(contentsOf:))
        image?.isTemplate = true
        cache[key] = image
        return image
    }
}


// MARK: - Sections

/// A section title, as in Claude's panel.
private struct SectionTitle: View {
    let text: String
    var body: some View { Text(text).font(Fonts.smallStrong).foregroundStyle(Palette.text3) }
}

/// One row: icon, name, a quiet detail, and something on the right.
struct PanelRow<Trailing: View>: View {
    let icon: AnyView
    let title: String
    var detail: String? = nil
    var action: (() -> Void)? = nil
    @ViewBuilder var trailing: Trailing
    @StateObject private var hover = Box(false)

    init(systemImage: String, title: String, detail: String? = nil, action: (() -> Void)? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        icon = AnyView(Image(systemName: systemImage).font(.system(size: 12)).foregroundStyle(Palette.text2).frame(width: 16))
        self.title = title; self.detail = detail; self.action = action; self.trailing = trailing()
    }
    init(icon: AnyView, title: String, detail: String? = nil, action: (() -> Void)? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.icon = icon; self.title = title; self.detail = detail; self.action = action; self.trailing = trailing()
    }

    var body: some View {
        if let action {
            Button(action: action) { row }.buttonStyle(.plain).onHover { hover.value = $0 }
        } else {
            row
        }
    }

    private var row: some View {
        HStack(spacing: 10) {
            icon
            Text(title).font(Fonts.panel).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if let detail { Text(detail).font(Fonts.small).foregroundStyle(Palette.text3).lineLimit(1).truncationMode(.head) }
            trailing
        }
        .frame(height: 28)
        .padding(.horizontal, 6)
        .background(hover.value && action != nil ? Palette.surface2.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, -6)
        .contentShape(Rectangle())
    }
}

private struct ShowMore: View {
    let count: Int
    @Binding var all: Bool
    var body: some View {
        Button(all ? "Show less" : "Show \(count) more") { all.toggle() }
            .buttonStyle(.plain).font(Fonts.panel).foregroundStyle(Palette.text3).frame(height: 24)
    }
}

private struct EnvironmentSection: View {
    @Environment(AppModel.self) private var model
    let session: Session
    private var noFolder: Bool { session.folder == model.scratch }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(text: "Project")
            PanelRow(systemImage: "folder", title: noFolder ? "No project folder" : session.folder.lastPathComponent,
                     action: { model.chooseFolder(for: session) }) {
                Text(noFolder ? "Choose" : "Change").font(Fonts.small).foregroundStyle(Palette.text3)
            }
            if !noFolder, let b = DetailsPanel.branch(in: session.folder) {
                PanelRow(systemImage: "arrow.triangle.branch", title: b)
            }
            let docs = ["CLAUDE.md", "AGENTS.md"].filter { FileManager.default.fileExists(atPath: session.folder.appendingPathComponent($0).path) }
            if !docs.isEmpty { PanelRow(systemImage: "doc.text", title: "Instructions", detail: docs.isEmpty ? nil : docs.joined(separator: ", "),
                     action: docs.first.map { d in { NSWorkspace.shared.open(session.folder.appendingPathComponent(d)) } }) }
            let memories = session.setup?.memoryFolder.map { f in (try? FileManager.default.contentsOfDirectory(atPath: f.path))?.filter { $0.hasSuffix(".md") && $0 != "MEMORY.md" }.count ?? 0 } ?? 0
            let shared = SharedMemory.shared.facts.count
            PanelRow(systemImage: "brain", title: "Memory", detail: [memories > 0 ? "\(memories) here" : nil, shared > 0 ? "\(shared) shared" : nil].compactMap { $0 }.joined(separator: " · "))
        }
    }
}

private struct ToolsSection: View {
    @Environment(AppModel.self) private var model
    let session: Session
    var body: some View {
        let tab = Browser.tabs[session.id]
        let terms = Terminals.sets[session.id]?.tabs.count ?? 0
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(text: "Tools")
            PanelRow(systemImage: "globe", title: "Browser",
                     detail: tab.flatMap { URL(string: $0.url)?.host()?.replacingOccurrences(of: "www.", with: "") } ?? nil,
                     action: { model.openPanel(.browser) })
            PanelRow(systemImage: "terminal", title: "Terminal", detail: terms == 0 ? nil : "\(terms) \(terms == 1 ? "tab" : "tabs")",
                     action: { model.openPanel(.terminal) })
        }
    }
}

private struct ConnectorsSection: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let setup: SetupInfo
    @StateObject private var all = Box(false)

    var body: some View {
        let sorted = setup.connections.sorted { rank($0.status) < rank($1.status) }
        let shown = all.value ? sorted : Array(sorted.prefix(5))
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(text: "Connectors")
            ForEach(shown, id: \.name) { c in
                PanelRow(icon: AnyView(ConnectionLogo(name: c.name).frame(width: 16)), title: c.name) {
                    switch c.status {
                    case "needs-auth" where !c.id.isEmpty:
                        if model.signingIn.contains(c.id) { Text("In your browser…").font(Fonts.body).foregroundStyle(Palette.text3) }
                        else { Button("Connect") { model.signIn(c.id, in: session) }.buttonStyle(.plain).font(Fonts.body).foregroundStyle(Palette.amber) }
                    case "failed": Text("Failed").font(Fonts.body).foregroundStyle(Palette.red)
                    case "pending": Text("Connecting").font(Fonts.body).foregroundStyle(Palette.text3)
                    default: EmptyView()
                    }
                }
            }
            if sorted.count > 5 { ShowMore(count: sorted.count - 5, all: $all.value) }
        }
    }
    private func rank(_ s: String) -> Int { ["connected": 0, "needs-auth": 1, "failed": 2, "pending": 3][s] ?? 3 }
}

/// Files the models made or changed in this chat.
enum PanelLists {
    struct Edit { var path: String; var added: Int; var removed: Int }
    static func edits(_ s: Session) -> [Edit] {
        var out: [String: Edit] = [:], order: [String] = []
        for st in s.messages.flatMap({ $0.steps ?? [] }) + s.liveSteps where st.kind == .edit && !st.failed {
            guard let p = st.detail else { continue }
            if out[p] == nil { order.append(p); out[p] = Edit(path: p, added: 0, removed: 0) }
            out[p]!.added += st.added ?? 0; out[p]!.removed += st.removed ?? 0
        }
        return order.reversed().compactMap { out[$0] }
    }
}

extension PanelLists {
    struct Note { var path: String; var title: String; var who: String }
    /// Markdown files a model made: notes for you or the others. "EVIDENCE.md" reads as "Evidence", with who wrote it.
    static func notes(_ s: Session) -> [Note] {
        var out: [Note] = []
        for m in s.messages {
            for st in m.steps ?? [] where st.kind == .edit && !st.failed && st.title.hasPrefix("Created") {
                guard let p = st.detail, (p as NSString).pathExtension.lowercased() == "md", !out.contains(where: { $0.path == p }) else { continue }
                out.append(Note(path: p, title: title(p), who: m.agent))
            }
        }
        return out.reversed()
    }
    static func title(_ path: String) -> String {
        let words = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression)
        let plain = words == words.uppercased() ? words.lowercased() : words
        return plain.prefix(1).uppercased() + plain.dropFirst()
    }
}

private struct NotesSection: View {
    let notes: [PanelLists.Note]
    @StateObject private var all = Box(false)
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(text: "Notes from the models")
            ForEach(all.value ? notes : Array(notes.prefix(5)), id: \.path) { n in
                PanelRow(systemImage: "doc.text", title: n.title, action: { NSWorkspace.shared.open(URL(fileURLWithPath: n.path)) }) {
                    Text(n.who).font(Fonts.small).foregroundStyle(Palette.text3)
                }
                .help(n.path)
            }
            if notes.count > 5 { ShowMore(count: notes.count - 5, all: $all.value) }
        }
    }
}

private struct ChangesSection: View {
    @Environment(AppModel.self) private var model
    let edits: [PanelLists.Edit]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(text: "Changes")
            PanelRow(systemImage: "folder", title: edits.count == 1 ? (edits[0].path as NSString).lastPathComponent : "\(edits.count) files",
                     action: { model.changesFile = edits[0].path; model.openPanel(.changes) }) {
                Text("+\(edits.map(\.added).reduce(0, +)) −\(edits.map(\.removed).reduce(0, +))").font(Fonts.small).foregroundStyle(Palette.text3).monospacedDigit()
            }
        }
    }
}

private struct PaneHeader: View {
    @Environment(AppModel.self) private var model
    let session: Session
    var body: some View {
        HStack(spacing: 8) {
            Button { model.panelTab = .overview } label: {
                Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text2)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Back to the panel")
            if model.panelTab == .changes {
                Text("Changes").font(Fonts.bodyStrong).foregroundStyle(Palette.text)
            } else {
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    ForEach([PanelTab.browser, .terminal], id: \.self) { t in
                        let on = model.panelTab == t
                        Button { model.panelTab = t } label: {
                            Text(t == .browser ? "Browser" : "Terminal").font(Fonts.smallStrong).foregroundStyle(on ? Palette.text : Palette.text2)
                                .padding(.horizontal, 10).frame(height: 24)
                                .background(on ? Palette.surface : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2).background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
            }
            Spacer(minLength: 0)
            DetailsToggle()
        }
        .padding(.leading, 8).padding(.trailing, 12).frame(height: 38).padding(.top, 1)
    }
}
