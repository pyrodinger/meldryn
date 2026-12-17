import SwiftUI

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @FocusState private var searchFocused: Bool
    @StateObject private var searching = Box(false)   // the field exists only after you click it or press ⌘K
    @StateObject private var hovered = Box<UUID?>(nil)     // the row under the mouse, for right-click
    @StateObject private var renaming = Box<UUID?>(nil)
    @StateObject private var showArchived = Box(false)
    @StateObject private var monitor = Box<Any?>(nil)

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 40) // room for the window buttons
            HStack(spacing: 6) {
            // Search never takes the cursor on its own: until you click it or press ⌘K it is only a label,
            // so nothing you type elsewhere can land in it.
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Palette.text2)
                if searching.value || !model.search.isEmpty {
                    TextField("Search", text: $model.search)
                        .textFieldStyle(.plain).font(Fonts.panel).foregroundStyle(Palette.text)
                        .focused($searchFocused)
                        .onExitCommand { model.search = ""; searching.value = false }
                        .onChange(of: searchFocused) { if !searchFocused && model.search.isEmpty { searching.value = false } }
                } else {
                    Text("Search").font(Fonts.panel).foregroundStyle(Palette.text3)
                    Spacer(minLength: 0)
                }
                Text("⌘K").font(Fonts.small).foregroundStyle(Palette.text3)
            }
            .padding(.horizontal, 8).frame(height: 30)
            .contentShape(Rectangle())
            .onTapGesture { startSearch() }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(searchFocused ? Palette.accent : Palette.border))
            Button { model.newSession() } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 13)).foregroundStyle(Palette.text)
                    .frame(width: 30, height: 30)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.border))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("New chat (⌘N)").accessibilityLabel("New chat")
            }
            .padding(.horizontal, 8)
            .background(Button("") { startSearch() }.keyboardShortcut("k").opacity(0))

            ScheduledEntry().padding(.horizontal, 8).padding(.top, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(groups, id: \.0) { name, items in
                        if name == "Archived" {
                            Button { showArchived.value.toggle() } label: {
                                HStack(spacing: 8) {
                                    Text("Archived").font(Fonts.small).foregroundStyle(Palette.text2)
                                    CountBadge(count: items.count)
                                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text2)
                                        .rotationEffect(.degrees(showArchived.value ? 90 : 0))
                                }
                                .padding(.horizontal, 8).padding(.top, 16).padding(.bottom, 4).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(name).font(Fonts.smallStrong).foregroundStyle(Palette.text3)
                                .padding(.horizontal, 8).padding(.top, 16).padding(.bottom, 4)
                        }
                        if name != "Archived" || showArchived.value {
                            ForEach(items) { s in
                                SessionRow(session: s, selected: s.id == model.selectedId && !model.showSchedules, hovered: hovered.value == s.id,
                                           renaming: renaming.value == s.id,
                                           more: { openMenu(for: s, at: $0) },
                                           rename: { renaming.value = nil; if let t = $0 { model.rename(s, to: t) } })
                                    .onTapGesture { model.select(s) }
                                    .onHover { inside in
                                        if inside { hovered.value = s.id } else if hovered.value == s.id { hovered.value = nil }
                                    }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: .infinity)

            UpdateNotice()
            AccountButton()
        }
        .animation(Motion.settle, value: Updates.shared.phase == .none || Updates.shared.hidden)
        .background(Palette.sidebar)
        .onAppear {
            // Right-click on a chat opens our menu where the mouse is.
            monitor.value = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
                guard let id = hovered.value, let s = model.sessions.first(where: { $0.id == id }),
                      let point = FloatingMenu.mouseInWindow else { return event }
                openMenu(for: s, at: point)
                return nil
            }
        }
        .onDisappear { if let m = monitor.value { NSEvent.removeMonitor(m) } }
    }

    private func openMenu(for s: Session, at point: CGPoint) {
        FloatingMenu.shared.show(at: point) {
            SessionMenu(session: s) { renaming.value = s.id }
        }
    }

    private var groups: [(String, [Session])] {
        let q = model.search.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? model.sessions : model.sessions.filter { $0.title.lowercased().contains(q) }
        // A new chat stays out of the list until you send something.
        let live = list.filter { !$0.archived && (!$0.messages.isEmpty || $0.isWorking) }
        // Whatever is stuck until you answer comes first, wherever it would sit otherwise.
        let waiting = live.filter(\.needsYou)
        let pinned = live.filter { $0.pinned && !$0.needsYou }
        // Rows carry no times; these groups say when instead.
        let cal = Calendar.current
        let weekAgo = cal.date(byAdding: .day, value: -7, to: cal.startOfDay(for: Date()))!
        let rest = live.filter { !$0.pinned && !$0.needsYou }
        let today = rest.filter { cal.isDateInToday($0.updated) }
        let yesterday = rest.filter { cal.isDateInYesterday($0.updated) }
        let week = rest.filter { !cal.isDateInToday($0.updated) && !cal.isDateInYesterday($0.updated) && $0.updated >= weekAgo }
        let older = rest.filter { $0.updated < weekAgo }
        return [("Needs you", waiting), ("Pinned", pinned), ("Today", today), ("Yesterday", yesterday), ("Previous 7 days", week), ("Older", older),
                ("Archived", list.filter(\.archived))].filter { !$0.1.isEmpty }
    }
}

/// Opens the Scheduled page: reminders and tasks Harness runs later.
private struct ScheduledEntry: View {
    @Environment(AppModel.self) private var model
    @StateObject private var hover = Box(false)

    var body: some View {
        let count = model.schedules.filter(\.on).count
        Button { model.showSchedules = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock").font(.system(size: 12)).foregroundStyle(Palette.text2).frame(width: 14)
                Text("Scheduled").font(Fonts.panel).foregroundStyle(model.showSchedules ? Palette.text : Palette.text2)
                Spacer()
                if count > 0 { CountBadge(count: count) }
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(model.showSchedules ? Palette.surface2 : hover.value ? Palette.surface2.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
    }
}

/// One line: what it's doing, the title, and who's in it. Times live in the group names, not on rows.
struct SessionRow: View {
    let session: Session
    let selected: Bool
    var hovered = false
    var renaming = false
    var more: (CGPoint) -> Void = { _ in }
    var rename: (String?) -> Void = { _ in }       // nil = cancelled
    @StateObject private var draft = Box("")
    @FocusState private var editing: Bool

    private var companies: [Provider] {
        guard session.isCollab else { return [session.provider] }
        return session.members.filter { !$0.once }.map(\.provider).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    var body: some View {
        let strong = selected || session.unread
        HStack(spacing: 8) {
            // What it's doing, first: working, stuck on you, something new, or done.
            Group {
                if session.needsYou { Circle().fill(Palette.amber).frame(width: 8, height: 8) }
                else if session.isWorking { Spinner(tint: session.provider.tint) }
                else if session.unread { Circle().fill(Palette.accent).frame(width: 8, height: 8) }
                else if session.didntAnswer { Image(systemName: "exclamationmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.amber).help("The last reply didn’t finish") }
                else { Image(systemName: "checkmark").font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.text3) }
            }
            .frame(width: 14)
            if renaming {
                TextField("", text: $draft.value)
                    .textFieldStyle(.plain).font(Fonts.panel).foregroundStyle(Palette.text)
                    .focused($editing)
                    .onAppear { draft.value = session.title; editing = true }
                    .onSubmit { rename(draft.value) }
                    .onExitCommand { draft.value = session.title; rename(nil) }
                    .onChange(of: editing) { if !editing { rename(draft.value) } }
            } else {
                Text(session.title).font(strong ? Font.custom("Geist", size: 13).weight(.medium) : Fonts.panel)
                    .foregroundStyle(strong ? Palette.text : Palette.text2).lineLimit(1)
            }
            Spacer(minLength: 4)
            if hovered && !renaming {
                // The same menu as right-click, for people who don't right-click.
                GeometryReader { g in
                    Button { more(CGPoint(x: g.frame(in: .global).minX, y: g.frame(in: .global).maxY + 4)) } label: {
                        Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text2)
                            .frame(width: 20, height: 16).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("More")
                }
                .frame(width: 20, height: 16)
            } else if !renaming {
                // Who's in it, at the end of the row.
                HStack(spacing: 4) {
                    ForEach(companies.prefix(3), id: \.self) { Avatar(provider: $0, size: 16) }
                }
                .help(session.isCollab ? "Collaboration · " + session.members.filter { !$0.once }.map(\.name).joined(separator: ", ") : session.who)
            }
        }
        .padding(.horizontal, 8).frame(height: 28)
        .background(selected ? Palette.surface2 : hovered ? Palette.surface2.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(renaming ? Palette.accent : .clear))
        .contentShape(Rectangle())
    }
}

extension Sidebar {
    func startSearch() {
        searching.value = true
        DispatchQueue.main.async { searchFocused = true }
    }
}

struct UsagePanel: View {
    let usage: Usage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 12)).foregroundStyle(Palette.text2)
                Text("Usage left").font(Fonts.smallStrong).foregroundStyle(Palette.text)
            }
            if let (left, window) = Self.tightest(usage) {
                HStack {
                    Text("Claude").font(Fonts.small).foregroundStyle(Palette.text)
                    Spacer()
                    Text("\(left)% · \(window)").font(Fonts.small).foregroundStyle(Palette.text2)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.surface2)
                        Capsule().fill(Palette.claude).frame(width: g.size.width * CGFloat(left) / 100)
                    }
                }
                .frame(height: 4)
            } else {
                Text("Claude: shows after your first message").font(Fonts.small).foregroundStyle(Palette.text2)
            }
        }
        .padding(12)
        .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
    }

    /// The window closest to running out.
    static func tightest(_ u: Usage?) -> (Int, String)? {
        guard let u else { return nil }
        let options = [(u.fiveHour, "5-hour"), (u.weekly, "weekly")].compactMap { v, n in v.map { (Int(((1 - $0) * 100).rounded()), n) } }
        return options.min { $0.0 < $1.0 }
    }
}

/// Bottom of the sidebar: who you are, and the app menu people expect there
/// (accounts, Settings, Help, Quit), as in Claude and ChatGPT.
struct AccountButton: View {
    @Environment(Accounts.self) private var accounts
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var settingsTab = "accounts"

    var body: some View {
        GeometryReader { g in
            Button {
                let f = g.frame(in: .global)
                FloatingMenu.shared.show(at: CGPoint(x: f.minX + 8, y: f.minY - 4), upward: true) { AccountMenu() }
            } label: { label }
            .buttonStyle(.plain)
        }
        .frame(height: 40).padding(.bottom, 12)
    }

    private var label: some View {
        HStack(spacing: 8) {
            Text(String(NSFullUserName().prefix(1)).uppercased())
                .font(Fonts.smallStrong).foregroundStyle(Palette.onColor)
                .frame(width: 24, height: 24).background(Palette.accentFill, in: RoundedRectangle(cornerRadius: 6))
            Text(NSFullUserName().components(separatedBy: " ").first ?? "You")
                .font(Fonts.panel.weight(.medium)).foregroundStyle(Palette.text)
            Spacer(minLength: 8)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text2)
        }
        .padding(.horizontal, 16).frame(height: 40)
        .contentShape(Rectangle())
        .help(planLeft.isEmpty ? subtitle : planLeft.map { "\($0.0.name) \($0.1)% left" }.joined(separator: " · "))
    }

    /// Your plans at a glance: each one's tightest limit, as % left. Click for the bars.
    private var planLeft: [(Provider, Int)] {
        [Provider.claude, .openai, .grok].compactMap { p in UsagePanel.tightest(AppModel.shared.usage(for: p)).map { (p, $0.0) } }
    }

    private var subtitle: String {
        let n = accounts.connectedCount
        return accounts.byProvider.isEmpty ? "Checking accounts…" : n == 0 ? "No accounts connected" : "\(n) \(n == 1 ? "account" : "accounts") connected"
    }
}
