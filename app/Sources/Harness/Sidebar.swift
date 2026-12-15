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
            PrimaryButton(label: "New session", icon: "plus", fill: true) { model.newSession() }
                .padding(.horizontal, 12)
            // Search never takes the cursor on its own: until you click it or press ⌘K it is only a label,
            // so nothing you type elsewhere can land in it.
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Palette.text2)
                if searching.value || !model.search.isEmpty {
                    TextField("Search sessions", text: $model.search)
                        .textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text)
                        .focused($searchFocused)
                        .onExitCommand { model.search = ""; searching.value = false }
                        .onChange(of: searchFocused) { if !searchFocused && model.search.isEmpty { searching.value = false } }
                } else {
                    Text("Search sessions").font(Fonts.small).foregroundStyle(Palette.text3)
                    Spacer(minLength: 0)
                }
                Text("⌘K").font(Fonts.small).foregroundStyle(Palette.text2)
            }
            .padding(.horizontal, 12).frame(height: 32)
            .contentShape(Rectangle())
            .onTapGesture { startSearch() }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searchFocused ? Palette.accent : Palette.borderStrong))
            .padding(.horizontal, 12).padding(.top, 12)
            .background(Button("") { startSearch() }.keyboardShortcut("k").opacity(0))

            ScheduledEntry().padding(.horizontal, 12).padding(.top, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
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
                            Text(name).font(Fonts.small).foregroundStyle(Palette.text2)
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
                .padding(.horizontal, 12)
            }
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
        let pinned = live.filter(\.pinned)
        // Rows carry no times; these groups say when instead.
        let cal = Calendar.current
        let weekAgo = cal.date(byAdding: .day, value: -7, to: cal.startOfDay(for: Date()))!
        let rest = live.filter { !$0.pinned }
        let today = rest.filter { cal.isDateInToday($0.updated) }
        let yesterday = rest.filter { cal.isDateInYesterday($0.updated) }
        let week = rest.filter { !cal.isDateInToday($0.updated) && !cal.isDateInYesterday($0.updated) && $0.updated >= weekAgo }
        let older = rest.filter { $0.updated < weekAgo }
        return [("Pinned", pinned), ("Today", today), ("Yesterday", yesterday), ("Previous 7 days", week), ("Older", older),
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
                Image(systemName: "clock").font(.system(size: 12)).foregroundStyle(Palette.text2).frame(width: 12)
                Text("Scheduled").font(Fonts.small).foregroundStyle(model.showSchedules ? Palette.text : Palette.text2)
                Spacer()
                if count > 0 { CountBadge(count: count) }
            }
            .padding(.horizontal, 8).frame(height: 32)
            .background(model.showSchedules ? Palette.surface2 : hover.value ? Palette.surface2.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
    }
}

/// One line: who it's with (the model's mark, a spinner while working), the title, and a blue dot
/// for a reply you haven't read. Times live in the group names, not on rows.
struct SessionRow: View {
    let session: Session
    let selected: Bool
    var hovered = false
    var renaming = false
    var more: (CGPoint) -> Void = { _ in }
    var rename: (String?) -> Void = { _ in }       // nil = cancelled
    @StateObject private var draft = Box("")
    @FocusState private var editing: Bool

    var body: some View {
        let strong = selected || session.unread
        HStack(spacing: 8) {
            if session.isCollab && !session.isWorking {
                // A collaboration shows each company in it, overlapped like a group chat.
                let companies = session.members.filter { !$0.once }.map(\.provider).reduce(into: [Provider]()) { if !$0.contains($1) { $0.append($1) } }
                HStack(spacing: -4) {
                    ForEach(companies.prefix(3), id: \.self) { p in
                        ZStack {
                            Circle().fill(selected ? Palette.surface2 : Palette.surface)
                            if let logo = p.logo {
                                Image(nsImage: logo).resizable().renderingMode(.template).interpolation(.high)
                                    .foregroundStyle(Palette.text2).frame(width: 10, height: 10)
                            }
                        }
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Palette.bg, lineWidth: 1.5))
                    }
                }
                .help("Collaboration · " + companies.map(\.agent).joined(separator: ", "))
            } else {
                ZStack {
                    if session.isWorking { Spinner() }
                    else if let logo = session.provider.logo {
                        Image(nsImage: logo).resizable().renderingMode(.template).interpolation(.high)
                            .foregroundStyle(Palette.text2).frame(width: 12, height: 12)
                    }
                }
                .frame(width: 12, height: 12)
                .help(session.provider.agent)
            }
            if renaming {
                TextField("", text: $draft.value)
                    .textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text)
                    .focused($editing)
                    .onAppear { draft.value = session.title; editing = true }
                    .onSubmit { rename(draft.value) }
                    .onExitCommand { draft.value = session.title; rename(nil) }
                    .onChange(of: editing) { if !editing { rename(draft.value) } }
            } else {
                Text(session.title).font(session.unread ? Fonts.smallStrong : Fonts.small)
                    .foregroundStyle(strong ? Palette.text : Palette.text2).lineLimit(1)
            }
            Spacer(minLength: 8)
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
            } else if session.unread && !renaming {
                Circle().fill(Palette.accent).frame(width: 8, height: 8)
            }
        }
        .padding(.horizontal, 8).frame(height: 32)
        .background(selected ? Palette.surface2 : hovered ? Palette.surface2.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(renaming ? Palette.accent : .clear))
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
        .frame(height: 52)
        .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
    }

    private var label: some View {
        HStack(spacing: 12) {
            Text(String(NSFullUserName().prefix(1)).uppercased())
                .font(Fonts.smallStrong).foregroundStyle(Palette.onColor)
                .frame(width: 28, height: 28).background(Palette.accentFill, in: Circle())
            VStack(alignment: .leading, spacing: 0) {
                Text(NSFullUserName().components(separatedBy: " ").first ?? "You")
                    .font(Fonts.smallStrong).foregroundStyle(Palette.text)
                let usage = planLeft
                if usage.isEmpty {
                    Text(subtitle).font(Fonts.small).foregroundStyle(Palette.text2)
                } else {
                    // Each plan's tightest limit, as % left, behind its company's logo.
                    HStack(spacing: 8) {
                        ForEach(usage, id: \.0) { p, left in
                            HStack(spacing: 4) {
                                if let logo = p.logo {
                                    Image(nsImage: logo).resizable().renderingMode(.template).interpolation(.high)
                                        .foregroundStyle(p.tint).frame(width: 10, height: 10)
                                }
                                Text("\(left)%").font(Fonts.small).foregroundStyle(Palette.text2).monospacedDigit()
                            }
                        }
                    }
                    .help("Plan usage left. Click for details.")
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text2)
        }
        .padding(12)
        .contentShape(Rectangle())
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
