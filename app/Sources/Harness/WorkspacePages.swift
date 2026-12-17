import SwiftUI

enum WorkStatus: String, CaseIterable {
    case waiting = "Needs you", working = "Working", finished = "Completed", failed = "Failed"

    static func state(_ s: Session) -> Self? {
        if s.needsYou || s.plan?.phase == .paused || s.plan?.phase == .proposed { return .waiting }
        if s.isWorking || !s.sideRuns.isEmpty || !s.turns.isEmpty || s.plan?.phase == .running { return .working }
        if s.didntAnswer { return .failed }
        guard !s.archived, let message = s.messages.last(where: { $0.author != .notice }),
              message.author == .claude, !message.stopped else { return nil }
        return .finished
    }
}

struct WorkspacePageView: View {
    @Environment(AppModel.self) private var model
    private var workspace: Workspace { .shared }
    @StateObject private var filter = Box<WorkStatus?>(nil)
    @StateObject private var project = Box<UUID?>(nil)
    @StateObject private var hover = Box<UUID?>(nil)

    var body: some View {
        GeometryReader { geo in
            let margin = geo.size.width < 860 ? 24.0 : 55.0
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Text("Activity").font(.custom("Geist", size: 22).weight(.semibold))
                    Spacer()
                    Button { workspace.page = nil } label: { Image(systemName: "xmark").frame(width: 24, height: 28) }
                        .foregroundStyle(Palette.text2).buttonStyle(.plain).help("Back to chat").accessibilityLabel("Back to chat")
                }.padding(.bottom, 20)
                activity
            }.padding(.horizontal, margin).padding(.top, geo.size.height < 660 ? 24 : 36)
        }
        .font(Fonts.panel).foregroundStyle(Palette.text).background(Palette.bg)
    }

    @ViewBuilder private var activity: some View {
        let projects = workspace.index.projects
        let selected = projects.contains { $0.id == project.value } ? project.value : nil
        let groups = Dictionary(grouping: model.sessions.filter {
            selected == nil || workspace.projectID(for: $0.id) == selected
        }, by: WorkStatus.state)
        let visible = WorkStatus.allCases.filter { (filter.value == nil || $0 == filter.value) && groups[$0] != nil }
        let tabs: [(String, WorkStatus?)] = [("All", nil)] + WorkStatus.allCases.map { kind in
            let count = kind == .waiting || kind == .working ? "  \(groups[kind]?.count ?? 0)" : ""
            return (kind.rawValue + count, Optional(kind))
        }
        let options: [(String, UUID?)] = [("All projects", nil)] + projects.map { ($0.title, Optional($0.id)) }
        HStack {
            ChoiceTabs(options: tabs, selected: filter.value) { filter.value = $0 }
                .fixedSize()
            Spacer(minLength: 6)
            ChoiceButton(label: "Project", options: options, selected: selected) { project.value = $0 }
                .frame(maxWidth: 160, alignment: .trailing)
        }.padding(.bottom, 20)
        Rectangle().fill(Palette.border).frame(height: 1)
        if visible.isEmpty {
            VStack(spacing: 14) {
                Text("Up to date").font(Fonts.smallStrong).foregroundStyle(Palette.green)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(Palette.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                Text(filter.value == .waiting || groups.keys.allSatisfy { $0 == nil } ? "You’re all caught up" : "No matching activity").font(Fonts.title)
                Text("New questions and approval requests will appear here.").foregroundStyle(Palette.text2)
                if filter.value != nil || selected != nil {
                    SecondaryButton(label: "See all activity") { filter.value = nil; project.value = nil }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 60)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(visible, id: \.self) { kind in
                        Text(kind.rawValue).font(Fonts.panel.weight(.medium)).foregroundStyle(Palette.text2)
                            .padding(.top, 22).accessibilityAddTraits(.isHeader)
                        ForEach(groups[kind] ?? []) { s in
                            activityRow(s, kind: kind, first: kind == .waiting && groups[kind]?.first?.id == s.id)
                        }
                    }
                }.padding(.bottom, 30)
            }.scrollIndicators(.hidden)
        }
    }

    private func activityRow(_ s: Session, kind: WorkStatus, first: Bool) -> some View {
        let recent = kind == .failed || kind == .finished ? s.messages.last(where: { $0.author == .claude }) : nil
        let provider = recent?.provider ?? s.provider
        let action = actionTitle(kind, s, recent)
        return Button {
            if kind == .waiting {
                s.requestTarget = s.approvals.first?.id ?? s.questions.first?.id ?? s.plans.first?.id
                if s.requestTarget == nil { s.jumpTarget = s.plan?.proposedIn }
            } else if kind != .working { s.jumpTarget = recent?.id ?? s.messages.last?.id }
            model.select(s)
            if action == "Reconnect" { model.openSettings("accounts") }
        } label: {
            HStack(spacing: 14) {
                Avatar(provider: provider, size: 24)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(s.title).font(Fonts.bodyStrong)
                        Text(recent?.agent ?? s.who).font(Fonts.small).foregroundStyle(provider.tint)
                        if s.unread { Circle().fill(Palette.accent).frame(width: 6, height: 6) }
                    }
                    Text(detail(s, kind, recent)).foregroundStyle(Palette.text2)
                }
                Spacer(minLength: 0)
                timestamp(s, kind).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize()
                Text(action).font(Fonts.smallStrong).foregroundStyle(first ? Palette.onColor : Palette.accent)
                    .padding(.horizontal, first ? 10 : 4).frame(height: 28)
                    .background(first ? Palette.accentFill : .clear, in: RoundedRectangle(cornerRadius: 7)).fixedSize()
            }.lineLimit(1).padding(.horizontal, 14).frame(height: 68)
                .background(hover.value == s.id || (hover.value == nil && first) ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { inside in
            if inside { hover.value = s.id } else if hover.value == s.id { hover.value = nil }
        }
    }

    @ViewBuilder private func timestamp(_ s: Session, _ kind: WorkStatus) -> some View {
        if kind == .working, case .working(let since, _) = s.state {
            TimelineView(.periodic(from: .now, by: 1)) { tick in Text(ActivityLine.elapsed(tick.date.timeIntervalSince(since))) }
        } else if kind == .waiting {
            TimelineView(.periodic(from: .now, by: 60)) { tick in
                Text(tick.date.timeIntervalSince(s.updated) < 60 ? "Just now" : s.updated.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
            }
        } else {
            Text(s.updated.formatted(date: Calendar.current.isDateInToday(s.updated) ? .omitted : .abbreviated, time: .shortened))
        }
    }

    private func actionTitle(_ kind: WorkStatus, _ s: Session, _ message: ChatMessage?) -> String {
        switch kind {
        case .waiting: return s.approvals.isEmpty && !s.questions.isEmpty ? "Answer" : "Review"
        case .working: return "View"
        case .finished: return message?.report == nil ? "Open chat" : "Open report"
        case .failed: return message?.error.map(Trouble.of) == .signIn ? "Reconnect" : "Review"
        }
    }

    private func detail(_ s: Session, _ kind: WorkStatus, _ message: ChatMessage?) -> String {
        switch kind {
        case .waiting:
            if let approval = s.approvals.first { return "Needs permission to \(approval.plain)" }
            if let question = s.questions.first?.items.first { return question.question }
            return s.plan?.phase == .paused ? "Plan paused" : "Review request"
        case .working:
            if let plan = s.plan, plan.live { return "\(plan.doneCount) of \(plan.steps.count) steps complete" }
            if case .working(_, let activity) = s.state { return activity }
            return "Working"
        case .failed: return message?.error.map { Trouble.of($0).advice } ?? "The reply didn’t finish."
        case .finished: return String((message?.text ?? "").prefix(160))
        }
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

extension Notification.Name {
    static let chooseChatModel = Notification.Name("chooseChatModel")
}

private struct FinderResult {
    var title: String
    var detail: String?
    var hint: String?
    var action: () -> Void
}

struct ChatFinder: View {
    @Environment(AppModel.self) private var model
    let mode: WorkspaceSheet
    @StateObject private var query = Box("")
    @StateObject private var folder = Box<String?>(nil)
    @StateObject private var scope = Box(SearchScope.all)
    @StateObject private var index = Box(0)
    @StateObject private var limit = Box(60)
    @FocusState private var active: Bool
    private var workspace: Workspace { .shared }
    private var term: String { query.value.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let list = mode == .actions ? commands : results
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                TextField(mode == .actions ? "Find an action…" : mode == .recent ? "Recent chats" : "Search chats and messages", text: $query.value)
                    .textFieldStyle(.plain).font(Fonts.body).focused($active)
                    .onSubmit { if list.indices.contains(index.value) { list[index.value].action() } }
                    .onKeyPress(.upArrow) { move(-1, count: list.count) }
                    .onKeyPress(.downArrow) { move(1, count: list.count) }
                if mode == .search {
                    ChoiceButton(label: "Folder", options: folders, selected: folder.value) { folder.value = $0 }
                        .frame(maxWidth: 156, alignment: .trailing)
                } else if mode == .recent {
                    Button("Search all chats") { workspace.sheet = .search }.buttonStyle(QuietActionStyle())
                }
                Button("Esc") { workspace.sheet = nil }
                    .font(Fonts.small).buttonStyle(.plain).foregroundStyle(Palette.text2)
                    .keyboardShortcut(.cancelAction).accessibilityLabel("Close")
            }.frame(height: 30).padding(.horizontal, 10)
            Rectangle().fill(Palette.border).frame(height: 1)
            if mode == .search {
                ChoiceTabs(options: SearchScope.allCases.map { ($0.rawValue, $0) }, selected: scope.value) { scope.value = $0 }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: mode == .recent ? 2 : 10) {
                        if list.isEmpty { Text("No results").padding(12).foregroundStyle(Palette.text2) }
                        ForEach(list.indices, id: \.self) { i in
                            row(list[i], at: i).id(i)
                        }
                        if list.count == limit.value {
                            Button("Show more") { limit.value += 60 }.buttonStyle(QuietActionStyle()).padding(8)
                        }
                    }
                }.frame(height: mode == .recent ? 288 : mode == .actions ? 386 : 254).onChange(of: index.value) { proxy.scrollTo(index.value) }
                    .onChange(of: query.value) { reset(); proxy.scrollTo(0) }
                    .onChange(of: scope.value) { reset(); proxy.scrollTo(0) }
                    .onChange(of: folder.value) { reset(); proxy.scrollTo(0) }
            }
            if mode != .recent {
                Rectangle().fill(Palette.border).frame(height: 1)
                HStack(spacing: 18) {
                    Text(mode == .actions ? "↑ ↓  Choose" : "↑ ↓  Move")
                    Text(mode == .actions ? "↵  Run" : "↵  Open")
                    if mode == .actions { Text("Esc  Close") }
                    Spacer()
                    if mode == .search, let chat = model.selected, !chat.messages.isEmpty {
                        Button("Search this chat") {
                            open(chat)
                            DispatchQueue.main.async { NotificationCenter.default.post(name: .findInConversation, object: nil) }
                        }.buttonStyle(QuietActionStyle())
                    }
                }.font(Fonts.small).foregroundStyle(Palette.text2).padding(.horizontal, 10).frame(height: 24)
            }
        }.onAppear { active = true }
    }

    private var folders: [(String, String?)] {
        let paths = Set(model.sessions.map { $0.folder.path }).sorted()
        let grouped = Dictionary(grouping: paths) { URL(fileURLWithPath: $0).lastPathComponent }
        return [("All folders", nil)] + paths.map { path in
            let name = URL(fileURLWithPath: path).lastPathComponent
            return ((grouped[name]?.count ?? 0) > 1 ? path : name, Optional(path))
        }
    }

    private func row(_ item: FinderResult, at i: Int) -> some View {
        Button(action: item.action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).lineLimit(1)
                    if let detail = item.detail { Text(detail).lineLimit(1).font(Fonts.small).foregroundStyle(Palette.text2) }
                }
                Spacer()
                if i == index.value && mode == .recent {
                    Image(systemName: "return").foregroundStyle(Palette.text2)
                } else if let hint = item.hint {
                    Text(hint).font(Fonts.small).foregroundStyle(mode == .search && i == index.value ? Palette.accent : Palette.text2).fixedSize()
                }
            }.padding(.horizontal, 12).frame(height: item.detail == nil ? 40 : 56).contentShape(Rectangle())
                .background(i == index.value ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).accessibilityAddTraits(i == index.value ? .isSelected : [])
    }

    private func recency(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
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
            if let path = folder.value, s.folder.path != path { continue }
            if mode == .recent && (s.archived || s.id == model.selectedId) { continue }
            if scope.value == .archived && !s.archived { continue }
            if scope.value != .archived && s.archived && q.isEmpty && scope.value != .bookmarks { continue }
            if s.messages.isEmpty && !s.hasDraft && !s.isWorking { continue }
            let group = workspace.index.projects.first(where: { $0.id == workspace.projectID(for: s.id) })?.title
            let context = [s.archived ? "Archived" : nil, group, s.folder.lastPathComponent].compactMap { $0 }.joined(separator: " · ")
            if scope.value != .messages && scope.value != .bookmarks,
               q.isEmpty || s.title.localizedStandardContains(q) || context.localizedStandardContains(q) {
                output.append(FinderResult(title: s.title, detail: context, hint: s.needsYou ? "Needs you" : recency(s.updated)) { open(s) })
            }
            if mode == .recent || scope.value == .chats || (q.isEmpty && scope.value == .all) || (q.isEmpty && scope.value == .archived) { continue }
            for m in s.messages.reversed() {
                if output.count >= limit.value { break }
                if scope.value == .bookmarks && !s.bookmarks.contains(m.id) { continue }
                guard let snippet = SearchScope.excerpt(m.text, matching: q) else { continue }
                let author = m.author == .you ? "You" : m.author == .notice ? "Meldryn" : m.agent
                let label = s.bookmarks.contains(m.id) && scope.value != .bookmarks ? "Bookmark · \(author)" : author
                output.append(FinderResult(title: s.title, detail: "\(label)  ·  \(snippet)", hint: recency(m.date)) {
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
        func add(_ title: String, _ hint: String? = nil, detail: String? = nil, _ action: @escaping () -> Void) {
            guard term.isEmpty || title.localizedStandardContains(term) else { return }
            items.append(FinderResult(title: title, detail: detail, hint: hint) {
                workspace.sheet = nil
                DispatchQueue.main.async { action() }
            })
        }
        if let s = model.selected {
            add(s.isCollab ? "Choose recipient" : "Switch model", "⇧⌘I", detail: s.title) {
                model.select(s)
                DispatchQueue.main.async { NotificationCenter.default.post(name: .chooseChatModel, object: nil) }
            }
            add("Open terminal", "⌃`", detail: s.folder.lastPathComponent) { model.select(s); model.openPanel(.terminal) }
        }
        let waiting = model.sessions.filter { WorkStatus.state($0) == .waiting }.count
        add("Go to activity", "Open", detail: waiting == 0 ? "You’re all caught up" : waiting == 1 ? "1 chat needs you" : "\(waiting) chats need you") {
            model.showSchedules = false
            workspace.page = .activity
        }
        if let s = model.selected {
            add("Move chat to project", "Choose", detail: s.folder.lastPathComponent) { workspace.sheet = .move(s.id) }
            add("Export chat", "Export…", detail: "Markdown or PDF") { workspace.sheet = .export(s.id) }
        }
        add("Open settings", "⌘,", detail: "Accounts and preferences") { model.openSettings() }
        add("New chat", "⌘N") { model.newSession() }
        add("Search chats", "⌘K") { workspace.sheet = .search }
        add("Recent chats", "⌃⇥") { workspace.sheet = .recent }
        add("Scheduled") { workspace.page = nil; model.showSchedules = true }
        add("New project") { workspace.sheet = .project(nil) }
        add("Toggle sidebar", "⌃⌘S") { model.toggleSidebar() }
        if let s = model.selected {
            add(s.pinned ? "Unpin chat" : "Pin chat") { model.togglePin(s) }
            add("Chat notifications", detail: s.title) { workspace.sheet = .notifications(s.id) }
            add("Bookmarks", detail: s.title) { model.select(s); model.focusMode = false; s.showBookmarks = true }
            add("Show changes", detail: s.title) { model.select(s); model.openPanel(.changes) }
        }
        add("Keyboard shortcuts") { model.openSettings("shortcuts") }
        add("Memory") { model.openSettings("memory") }
        return items
    }
}
