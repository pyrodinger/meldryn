import SwiftUI

enum WorkStatus: String, CaseIterable {
    case waiting = "Needs you", working = "Working", failed = "Failed", finished = "Finished"

    static func state(_ s: Session) -> Self? {
        if s.needsYou || s.plan?.phase == .paused || s.plan?.phase == .proposed { return .waiting }
        if s.isWorking || !s.sideRuns.isEmpty || !s.turns.isEmpty || s.plan?.phase == .running { return .working }
        if s.didntAnswer { return .failed }
        guard !s.archived, let message = s.messages.last(where: { $0.author != .notice }),
              message.author == .claude, !message.stopped else { return nil }
        return .finished
    }

    var icon: String {
        switch self {
        case .waiting: return "hand.raised"
        case .working: return "waveform.path.ecg"
        case .failed: return "exclamationmark.triangle"
        case .finished: return "checkmark.circle"
        }
    }
}

struct WorkspacePageView: View {
    @Environment(AppModel.self) private var model
    let page: WorkspacePage
    private var workspace: Workspace { .shared }
    @StateObject private var filter = Box<WorkStatus?>(nil)
    @StateObject private var project = Box<UUID?>(nil)
    @StateObject private var removing = Box<Session?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(page == .trash ? "Recently deleted" : "Activity").font(Fonts.title)
                Spacer()
                if page == .activity && !workspace.index.projects.isEmpty {
                    Picker("Project", selection: $project.value) {
                        Text("All projects").tag(UUID?.none)
                        ForEach(workspace.index.projects) { Text($0.title).tag(Optional($0.id)) }
                    }.labelsHidden().frame(maxWidth: 160)
                }
                Button { workspace.page = nil } label: { Image(systemName: "xmark").frame(width: 28, height: 28) }
                    .buttonStyle(.plain).help("Back to chat").accessibilityLabel("Back to chat")
            }.padding(.horizontal, 24).frame(height: 64)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if page == .trash {
                        if model.trashed.isEmpty { empty("No deleted chats") }
                        ForEach(model.trashed) { s in deleted(s) }
                    } else {
                        activity
                    }
                }.frame(maxWidth: 720).padding(24).frame(maxWidth: .infinity)
            }
        }
        .font(Fonts.panel).foregroundStyle(Palette.text).background(Palette.bg)
        .alert("Delete this chat permanently?", isPresented: Binding(get: { removing.value != nil }, set: { if !$0 { removing.value = nil } }),
               presenting: removing.value) { s in
            Button("Delete forever", role: .destructive) {
                if model.trashed.contains(where: { $0.id == s.id }) { model.delete(s) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { s in Text("“\(s.title)” can’t be restored. Files in its folder stay in place.") }
    }

    @ViewBuilder private var activity: some View {
        let groups = Dictionary(grouping: model.sessions.filter {
            project.value == nil || workspace.projectID(for: $0.id) == project.value
        }, by: WorkStatus.state)
        let visible = WorkStatus.allCases.filter { (filter.value == nil || $0 == filter.value) && groups[$0] != nil }
        Picker("Status", selection: $filter.value) {
            Text("All").tag(WorkStatus?.none)
            ForEach(WorkStatus.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }.pickerStyle(.segmented).labelsHidden()
        if visible.isEmpty { empty("No activity here") }
        ForEach(visible, id: \.self) { kind in
            let chats = groups[kind] ?? []
            HStack {
                Text(kind.rawValue).font(Fonts.smallStrong)
                CountBadge(count: chats.count)
            }.foregroundStyle(Palette.text2).padding(.top, 14)
            ForEach(chats) { s in
                Button {
                    if kind == .waiting {
                        s.requestTarget = s.approvals.first?.id ?? s.questions.first?.id ?? s.plans.first?.id
                        if s.requestTarget == nil { s.jumpTarget = s.plan?.proposedIn }
                    } else if kind != .working { s.jumpTarget = s.messages.last?.id }
                    model.select(s)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: kind.icon)
                            .foregroundStyle(kind == .waiting || kind == .failed ? Palette.amber : Palette.text2)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(s.title).font(Fonts.bodyStrong).lineLimit(1)
                            Text(detail(s, kind)).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                        }
                        Spacer()
                        if s.unread { Circle().fill(Palette.accent).frame(width: 6, height: 6) }
                        Text(kind == .waiting ? "Review" : "Open").font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Palette.text3)
                    }.padding(14).background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private func detail(_ s: Session, _ kind: WorkStatus) -> String {
        switch kind {
        case .waiting:
            if let approval = s.approvals.first { return "\(s.who) wants to \(approval.plain)" }
            if let question = s.questions.first?.items.first { return question.question }
            return s.plan?.phase == .paused ? "Plan paused" : "Review request"
        case .working:
            if let plan = s.plan, plan.live { return "\(plan.doneCount) of \(plan.steps.count) steps complete" }
            if case .working(_, let activity) = s.state { return "\(s.who) · \(activity)" }
            return s.who
        case .finished, .failed:
            let last = s.messages.last { $0.author == .claude }
            return s.updated.formatted(date: .abbreviated, time: .shortened) + " · " + String((last?.error ?? last?.text ?? "").prefix(160))
        }
    }

    private func deleted(_ s: Session) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(s.title).lineLimit(1)
                Text("\(s.messages.count) messages · \(s.folder.lastPathComponent)").font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
            }
            Spacer()
            SecondaryButton(label: "Restore") { model.restoreChat(s) }
            Button { removing.value = s } label: { Image(systemName: "trash").frame(width: 28, height: 28) }
                .buttonStyle(.plain).help("Delete forever…").accessibilityLabel("Delete forever")
        }.padding(12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    private func empty(_ label: String) -> some View {
        Text(label).foregroundStyle(Palette.text2).frame(maxWidth: .infinity).padding(.top, 100)
    }
}

enum SearchScope: String, CaseIterable {
    case all = "All", chats = "Chats", messages = "Messages", bookmarks = "Bookmarks", archived = "Archived"

    static func excerpt(_ text: String, matching query: String) -> String? {
        if query.isEmpty { return String(text.prefix(140)) }
        guard let found = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let start = text.index(found.lowerBound, offsetBy: -32, limitedBy: text.startIndex) ?? text.startIndex
        return (start == text.startIndex ? "" : "…") + text[start...].prefix(150).replacingOccurrences(of: "\n", with: " ")
    }
}

private struct FinderResult {
    var title: String
    var icon: String
    var detail: String?
    var action: () -> Void
}

struct ChatFinder: View {
    @Environment(AppModel.self) private var model
    let mode: WorkspaceSheet
    @StateObject private var query = Box("")
    @StateObject private var scope = Box(SearchScope.all)
    @StateObject private var index = Box(0)
    @StateObject private var limit = Box(60)
    @FocusState private var active: Bool
    private var workspace: Workspace { .shared }
    private var term: String { query.value.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let list = mode == .actions ? commands : results
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: mode == .actions ? "command" : "magnifyingglass").foregroundStyle(Palette.text2)
                TextField(mode == .actions ? "Quick actions" : mode == .recent ? "Recent chats" : "Search chats and messages", text: $query.value)
                    .textFieldStyle(.plain).font(Fonts.body).focused($active)
                    .onSubmit { if list.indices.contains(index.value) { list[index.value].action() } }
                    .onKeyPress(.upArrow) { move(-1, count: list.count) }
                    .onKeyPress(.downArrow) { move(1, count: list.count) }
            }.padding(.trailing, 32)
            if mode == .search {
                Picker("Search in", selection: $scope.value) {
                    ForEach(SearchScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if list.isEmpty { Text("No results").padding(12).foregroundStyle(Palette.text2) }
                        ForEach(list.indices, id: \.self) { i in
                            let item = list[i]
                            Button(action: item.action) {
                                HStack(spacing: 10) {
                                    Image(systemName: item.icon).foregroundStyle(Palette.text2).frame(width: 20)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.title).lineLimit(1)
                                        if let detail = item.detail { Text(detail).lineLimit(1).font(Fonts.small).foregroundStyle(Palette.text2) }
                                    }
                                    Spacer()
                                    if i == index.value { Image(systemName: "return").foregroundStyle(Palette.text3) }
                                }.padding(10).contentShape(Rectangle())
                                .background(i == index.value ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain).id(i)
                        }
                        if list.count == limit.value { Button("Show more") { limit.value += 60 }.padding(8) }
                    }
                }.frame(height: 340).onChange(of: index.value) { proxy.scrollTo(index.value) }
                    .onChange(of: query.value) { reset(); proxy.scrollTo(0) }
                    .onChange(of: scope.value) { reset(); proxy.scrollTo(0) }
            }
        }.onAppear { active = true }
    }

    private func reset() { index.value = 0; limit.value = 60 }
    private func move(_ by: Int, count: Int) -> KeyPress.Result {
        if count > 0 { index.value = (index.value + by + count) % count }
        return .handled
    }

    private var results: [FinderResult] {
        var output = [FinderResult]()
        let q = term
        for s in workspace.ordered(model.sessions, recent: true) {
            if output.count >= limit.value { break }
            if mode == .recent && (s.archived || s.id == model.selectedId) { continue }
            if scope.value == .archived && !s.archived { continue }
            if scope.value != .archived && s.archived && q.isEmpty && scope.value != .bookmarks { continue }
            if s.messages.isEmpty && !s.hasDraft && !s.isWorking { continue }
            let group = workspace.index.projects.first(where: { $0.id == workspace.projectID(for: s.id) })?.title
            let context = [s.archived ? "Archived" : nil, group, s.folder.lastPathComponent].compactMap { $0 }.joined(separator: " · ")
            if scope.value != .messages && scope.value != .bookmarks,
               q.isEmpty || s.title.localizedStandardContains(q) || context.localizedStandardContains(q) {
                output.append(FinderResult(title: s.title, icon: s.archived ? "archivebox" : "bubble.left", detail: context) { open(s) })
            }
            if mode == .recent || scope.value == .chats || (q.isEmpty && scope.value == .all) || (q.isEmpty && scope.value == .archived) { continue }
            for m in s.messages.reversed() {
                if output.count >= limit.value { break }
                if scope.value == .bookmarks && !s.bookmarks.contains(m.id) { continue }
                guard let snippet = SearchScope.excerpt(m.text, matching: q) else { continue }
                output.append(FinderResult(title: s.title, icon: s.bookmarks.contains(m.id) ? "bookmark.fill" : "text.alignleft", detail: snippet) {
                    open(s, message: m.id)
                })
            }
        }
        return output
    }

    private func open(_ s: Session, message: UUID? = nil) {
        workspace.sheet = nil
        s.jumpTarget = message
        model.select(s)
    }

    private var commands: [FinderResult] {
        var items = [FinderResult]()
        func add(_ title: String, _ icon: String, _ action: @escaping () -> Void) {
            guard term.isEmpty || title.localizedStandardContains(term) else { return }
            items.append(FinderResult(title: title, icon: icon) {
                workspace.sheet = nil
                DispatchQueue.main.async { action() }
            })
        }
        add("New chat", "square.and.pencil") { model.newSession() }
        add("Search chats", "magnifyingglass") { workspace.sheet = .search }
        add("Recent chats", "clock") { workspace.sheet = .recent }
        add("Activity", "waveform.path.ecg") { model.showSchedules = false; workspace.page = .activity }
        add("Scheduled", "clock") { workspace.page = nil; model.showSchedules = true }
        add("New project", "folder.badge.plus") { workspace.sheet = .project(nil) }
        add("Recently deleted", "trash") { model.showSchedules = false; workspace.page = .trash }
        add("Toggle sidebar", "sidebar.left") { model.toggleSidebar() }
        if let s = model.selected {
            add(s.pinned ? "Unpin chat" : "Pin chat", "pin") { model.togglePin(s) }
            add("Move chat to project", "folder") { workspace.sheet = .move(s.id) }
            add("Chat notifications", "bell") { workspace.sheet = .notifications(s.id) }
            add("Export chat", "square.and.arrow.up") { workspace.sheet = .export(s.id) }
            add("Bookmarks", "bookmark") { model.select(s); s.showBookmarks = true }
            add("Show changes", "doc.text") { model.select(s); model.openPanel(.changes) }
            add("Open terminal", "terminal") { model.select(s); model.openPanel(.terminal) }
        }
        add("Settings", "gearshape") { model.openSettings() }
        add("Keyboard shortcuts", "keyboard") { model.openSettings("shortcuts") }
        add("Memory", "brain") { model.openSettings("memory") }
        return items
    }
}
