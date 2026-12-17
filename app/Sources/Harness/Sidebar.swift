import SwiftUI

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    private var workspace: Workspace { .shared }
    @StateObject private var hovered = Box<UUID?>(nil)
    @StateObject private var renaming = Box<UUID?>(nil)
    @StateObject private var monitor = Box<Any?>(nil)
    @StateObject private var target = Box<String?>(nil)

    @StateObject private var projectHover = Box<UUID?>(nil)

    private var firstChat: Bool {
        workspace.index.projects.isEmpty && model.schedules.isEmpty && model.trashed.isEmpty &&
        workspace.page == nil && !model.showSchedules && workspace.filter == .all &&
        model.sessions.allSatisfy { $0.messages.isEmpty && $0.members.isEmpty && !$0.pinned &&
            !$0.titled && !$0.archived && !$0.isWorking && $0.queued.isEmpty && !$0.hasDraft }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar
            if firstChat {
                Spacer()
            } else {
                VStack(spacing: 2) {
                    entry("Activity", "waveform.path.ecg", workspace.page == .activity, model.sessions.filter { WorkStatus.state($0) == .waiting }.count) {
                        model.showSchedules = false
                        workspace.page = .activity
                    }
                    entry("Scheduled", "clock", model.showSchedules, model.schedules.filter(\.on).count) {
                        workspace.page = nil
                        model.showSchedules = true
                    }
                }.padding(.horizontal, 8).padding(.top, 6)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if workspace.filter == .all {
                            groups
                        } else {
                            let matches = model.sessions.filter(workspace.filter.matches)
                            heading(workspace.filter.rawValue) {
                                Button { workspace.filter = .all } label: { Image(systemName: "xmark") }
                                    .buttonStyle(.plain).help("Show all chats")
                            }
                            if matches.isEmpty { Text("No chats").font(Fonts.small).padding(8) }
                            rows(matches)
                        }
                    }.padding(.horizontal, 8).padding(.bottom, 12)
                }.scrollIndicators(.hidden).frame(maxHeight: .infinity)
                if !model.trashed.isEmpty {
                    entry("Recently deleted", "trash", workspace.page == .trash, model.trashed.count) {
                        model.showSchedules = false
                        workspace.page = .trash
                    }.padding(.horizontal, 8)
                }
            }
            UpdateNotice()
            AccountButton()
        }
        .foregroundStyle(Palette.text2)
        .animation(Motion.settle, value: Updates.shared.phase == .none || Updates.shared.hidden)
        .background(Palette.sidebar)
        .onAppear {
            monitor.value = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
                guard !model.showSettings, !model.showSetup, workspace.sheet == nil, FloatingMenu.shared.content == nil,
                      let id = hovered.value, let s = model.sessions.first(where: { $0.id == id }),
                      let point = FloatingMenu.mouseInWindow else { return event }
                openMenu(for: s, at: point)
                return nil
            }
        }
        .onDisappear { if let m = monitor.value { NSEvent.removeMonitor(m); monitor.value = nil } }
    }

    private var toolbar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer()
                Button { model.toggleSidebar() } label: { Image(systemName: "sidebar.left").frame(width: 28, height: 28) }
                    .help("Hide sidebar").accessibilityLabel("Hide sidebar")
            }.frame(height: 52)
            HStack(spacing: 6) {
                Button { workspace.sheet = .search } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                        Text("Search"); Spacer(minLength: 0)
                        Text("⌘K").font(Fonts.small).foregroundStyle(Palette.text3)
                    }
                    .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.border))
                }
                .contextMenu {
                    Button("Quick actions…") { workspace.sheet = .actions }
                    Button("New project…") { workspace.sheet = .project(nil) }
                    Button("Scheduled") { workspace.page = nil; model.showSchedules = true }
                    Divider()
                    filters
                }
                Button { workspace.filter = .all; model.newSession() } label: {
                    Image(systemName: "square.and.pencil").foregroundStyle(Palette.text).frame(width: 30, height: 30)
                        .background(firstChat ? .clear : Palette.surface, in: RoundedRectangle(cornerRadius: 6))
                }.help("New chat (⌘N)").accessibilityLabel("New chat")
            }
        }.padding(.horizontal, 8).buttonStyle(.plain).font(Fonts.panel)
    }

    @ViewBuilder private var filters: some View {
        ForEach(ChatFilter.allCases, id: \.self) { item in
            Button { workspace.filter = item } label: {
                if item == workspace.filter { Label(item.rawValue, systemImage: "checkmark") }
                else { Text(item.rawValue) }
            }
        }
    }

    private func entry(_ title: String, _ icon: String, _ selected: Bool, _ count: Int, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 14)
                Text(title)
                Spacer()
                if count > 0 { CountBadge(count: count) }
            }.font(Fonts.panel).foregroundStyle(selected ? Palette.text : Palette.text2)
            .padding(.horizontal, 8).frame(height: 30)
            .background(selected ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var groups: some View {
        let live = model.sessions.filter { s in
            ChatFilter.all.matches(s) || (!s.archived && (s.titled || s.pinned || !s.members.isEmpty ||
                workspace.projectID(for: s.id) != nil || s.chatState.continuedFrom != nil))
        }
        let pins = workspace.ordered(live.filter(\.pinned))
        let unpinned = live.filter { !$0.pinned }
        if !pins.isEmpty {
            heading("Pinned") { EmptyView() }
                .dropDestination(for: String.self) { list, _ in drop(list, pin: true) }
            rows(pins)
        }
        heading("Projects") {
            Button { workspace.sheet = .project(nil) } label: { Image(systemName: "plus").frame(width: 20, height: 20) }
                .buttonStyle(.plain).help("New project").accessibilityLabel("New project")
        }
        ForEach(workspace.index.projects) { p in
            projectHeading(p)
            if !p.collapsed {
                rows(unpinned.filter { workspace.projectID(for: $0.id) == p.id }, nested: true)
            }
        }
        heading("Recent") {
            Menu { filters } label: {
                Image(systemName: "line.3.horizontal.decrease").frame(width: 20)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Filter chats").help("Filter chats")
        }
            .background(target.value == "recent" ? Palette.surface2 : .clear)
            .dropDestination(for: String.self) { list, _ in drop(list) }
                isTargeted: { target.value = $0 ? "recent" : nil }
        rows(unpinned.filter { workspace.projectID(for: $0.id) == nil })
    }

    private func heading<Content: View>(_ title: String, @ViewBuilder _ trailing: () -> Content) -> some View {
        HStack {
            Text(title); Spacer(); trailing()
        }.font(Fonts.smallStrong).foregroundStyle(Palette.text3)
        .padding(.horizontal, 8).frame(height: 24).padding(.top, 12).contentShape(Rectangle())
    }

    private func projectHeading(_ project: ChatProject) -> some View {
        HStack(spacing: 4) {
            Button {
                if let i = workspace.index.projects.firstIndex(where: { $0.id == project.id }) {
                    workspace.index.projects[i].collapsed.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: project.collapsed ? "chevron.right" : "chevron.down").font(.system(size: 10, weight: .medium)).frame(width: 14)
                    Text(project.title).lineLimit(1)
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                Button("New chat") {
                    let s = model.newSession()
                    workspace.move(s.id, to: project.id)
                }
                Button("Rename") { workspace.sheet = .project(project.id) }
                Button("Remove project and keep chats") { workspace.index.removeProject(project.id) }
            } label: { Image(systemName: "ellipsis").frame(width: 20) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Project options")
                .opacity(projectHover.value == project.id ? 1 : 0)
        }.font(Fonts.panel).foregroundStyle(Palette.reading).padding(.horizontal, 8).frame(height: 32)
        .onHover { inside in
            if inside { projectHover.value = project.id }
            else if projectHover.value == project.id { projectHover.value = nil }
        }
        .background(target.value == project.id.uuidString ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 6))
        .dropDestination(for: String.self) { list, _ in drop(list, project: project.id) }
            isTargeted: { target.value = $0 ? project.id.uuidString : nil }
    }

    private func rows(_ list: [Session], nested: Bool = false) -> some View {
        ForEach(list) { s in
            SessionRow(session: s, selected: s.id == model.selectedId && !model.showSchedules && workspace.page == nil,
                       hovered: hovered.value == s.id, nested: nested, renaming: renaming.value == s.id,
                       more: { openMenu(for: s, at: $0) },
                       rename: { renaming.value = nil; if let t = $0 { model.rename(s, to: t) } })
                .onTapGesture { model.select(s) }
                .onHover { inside in
                    if inside { hovered.value = s.id } else if hovered.value == s.id { hovered.value = nil }
                }
                .draggable("meldryn-chat:" + s.id.uuidString)
                .overlay(alignment: .top) {
                    if target.value == s.id.uuidString { Rectangle().fill(Palette.accent).frame(height: 2) }
                }
                .dropDestination(for: String.self) { list, _ in
                    s.pinned && drop(list, pin: true, before: s.id)
                } isTargeted: { target.value = $0 && s.pinned ? s.id.uuidString : nil }
        }
    }

    private func drop(_ items: [String], pin: Bool = false, before: UUID? = nil, project: UUID? = nil) -> Bool {
        guard let raw = items.first, raw.hasPrefix("meldryn-chat:"),
              let s = model.sessions.first(where: { "meldryn-chat:" + $0.id.uuidString == raw }) else { return false }
        if pin { workspace.pin(s, before: before, model: model) }
        else {
            if s.pinned { model.togglePin(s) }
            workspace.move(s.id, to: project)
        }
        return true
    }

    private func openMenu(for s: Session, at point: CGPoint) {
        FloatingMenu.shared.show(at: point) { SessionMenu(session: s) { renaming.value = s.id } }
    }
}

struct SessionRow: View {
    let session: Session
    let selected: Bool
    var hovered = false
    var nested = false
    var renaming = false
    var more: (CGPoint) -> Void = { _ in }
    var rename: (String?) -> Void = { _ in }       // nil = cancelled
    @StateObject private var draft = Box("")
    @FocusState private var editing: Bool

    var body: some View {
        let strong = selected || session.unread
        HStack(spacing: 4) {
            // What it's doing, first: working, stuck on you, something new, or done.
            if session.needsYou { Circle().fill(Palette.amber).frame(width: 8, height: 8) }
            else if session.isWorking { Spinner(tint: session.provider.tint) }
            else if session.unread { Circle().fill(Palette.accent).frame(width: 8, height: 8) }
            else if session.didntAnswer { Image(systemName: "exclamationmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.amber).help("The last reply didn’t finish") }
            else if session.hasDraft { Image(systemName: "pencil").font(.system(size: 11)).foregroundStyle(Palette.text3).help("Draft") }
            else if let alert = Workspace.shared.index.alerts[session.id], alert.until > Date() {
                Image(systemName: "bell.slash").font(.system(size: 10)).foregroundStyle(Palette.text3).help("Muted")
            }
            if renaming {
                TextField("", text: $draft.value)
                    .textFieldStyle(.plain).font(Fonts.panel).foregroundStyle(Palette.text)
                    .focused($editing)
                    .onAppear { draft.value = session.title; editing = true }
                    .onSubmit { rename(draft.value) }
                    .onExitCommand { draft.value = session.title; rename(nil) }
                    .onChange(of: editing) { if !editing { rename(draft.value) } }
            } else {
                Text(session.title).font(session.unread ? Fonts.panel.weight(.medium) : Fonts.panel).help(session.title)
                    .foregroundStyle(strong ? Palette.text : Palette.reading).lineLimit(1)
            }
            Spacer(minLength: 0)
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
                if session.members.filter({ !$0.once }).count > 1 {
                    Image(systemName: "person.2").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text2)
                        .accessibilityLabel("Team chat")
                        .help("Team · " + session.members.filter { !$0.once }.map(\.name).joined(separator: ", "))
                }
            }
        }
        .padding(.leading, nested ? 36 : 10).padding(.trailing, 10).frame(height: 32)
        .background(selected ? Palette.surface2 : hovered ? Palette.surface2.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(renaming ? Palette.accent : .clear))
        .contentShape(Rectangle())
    }
}

enum UsagePanel {
    /// The window closest to running out.
    static func tightest(_ u: Usage?) -> (Int, String)? {
        guard let u else { return nil }
        let options = [(u.fiveHour, "5-hour"), (u.weekly, "weekly")].compactMap { value, name -> (Int, String)? in
            guard let value, value.isFinite else { return nil }
            return (Int(((1 - min(1, max(0, value))) * 100).rounded()), name)
        }
        return options.min { $0.0 < $1.0 }
    }
}

struct AccountButton: View {
    @Environment(Accounts.self) private var accounts
    @AppStorage("profileDisplayName") private var name = UserProfile.displayName
    var body: some View {
        GeometryReader { g in
            Button {
                let f = g.frame(in: .global)
                FloatingMenu.shared.show(at: CGPoint(x: f.minX + 8, y: f.minY - 4), upward: true) { AccountMenu() }
            } label: { label }
            .buttonStyle(.plain)
        }
        .frame(height: 48).padding(.bottom, 12)
    }

    private var label: some View {
        HStack(spacing: 10) {
            ProfileAvatar(size: 32)
            Text(name).lineLimit(1)
                .font(Fonts.panel.weight(.medium)).foregroundStyle(Palette.text)
            Spacer(minLength: 8)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text2)
        }
        .padding(.horizontal, 16).frame(height: 48)
        .contentShape(Rectangle())
        .help(planLeft.isEmpty ? subtitle : planLeft.map { "\($0.0.name) \($0.1)% left" }.joined(separator: " · "))
    }

    /// Your plans at a glance: each one's tightest limit, as % left. Click for the bars.
    private var planLeft: [(Provider, Int)] {
        accounts.connected.compactMap { p in UsagePanel.tightest(AppModel.shared.usage(for: p)).map { (p, $0.0) } }
    }

    private var subtitle: String {
        let n = accounts.connectedCount
        return accounts.byProvider.isEmpty ? "Checking accounts…" : n == 0 ? "No accounts connected" : "\(n) \(n == 1 ? "account" : "accounts") connected"
    }
}
