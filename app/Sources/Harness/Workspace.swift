import SwiftUI

enum WorkspacePage { case activity }

enum WorkspaceSheet: Identifiable, Hashable {
    case search, recent, actions
    case project(UUID?), move(UUID), notifications(UUID), export(UUID)
    case remind(UUID, UUID), snooze(UUID)
    var id: Self { self }
}

enum AlertKind { case completion, request, failure, schedule }

struct ChatAlerts: Codable, Equatable {
    var until: Date = .distantPast
    var requests = true
    var failures = true
    var completions = false

    func permits(_ kind: AlertKind, at now: Date = Date()) -> Bool {
        guard until > now else { return true }
        switch kind {
        case .request: return requests
        case .failure: return failures
        case .completion: return completions
        case .schedule: return false
        }
    }
}

struct ChatProject: Codable, Identifiable {
    var id = UUID()
    var title: String
    var collapsed = false
}

struct WorkspaceIndex: Codable {
    var projects: [ChatProject] = []
    var membership: [UUID: UUID] = [:]
    var recent: [UUID] = []
    var pins: [UUID] = []
    var alerts: [UUID: ChatAlerts] = [:]
    var foldedChats: Set<UUID>?

    mutating func toggleChat(_ id: UUID) {
        var folded = foldedChats ?? []
        if !folded.insert(id).inserted { folded.remove(id) }
        foldedChats = folded
    }

    mutating func reveal(_ id: UUID, in chats: [Session]) {
        guard var folded = foldedChats, !folded.isEmpty else { return }
        var seen = Set<UUID>()
        var current = id
        while seen.insert(current).inserted,
              let chat = chats.first(where: { $0.id == current }), !chat.pinned,
              let parent = chat.chatState.continuedFrom, membership[current] == membership[parent] {
            folded.remove(parent)
            current = parent
        }
        foldedChats = folded
    }

    mutating func move(_ chat: UUID, to project: UUID?) {
        if let project {
            guard let i = projects.firstIndex(where: { $0.id == project }) else { return }
            projects[i].collapsed = false
        }
        membership[chat] = project
    }

    mutating func removeProject(_ id: UUID) {
        membership = membership.filter { $0.value != id }
        projects.removeAll { $0.id == id }
    }

    mutating func select(_ id: UUID) {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        recent = Array(recent.prefix(50))
    }

    func order(_ ids: [UUID], using rank: [UUID]) -> [UUID] {
        let available = Set(ids), ranked = Set(rank)
        return rank.filter(available.contains) + ids.filter { !ranked.contains($0) }
    }

    mutating func reorder(_ id: UUID, before target: UUID?, visible: [UUID]) {
        guard target != id else { return }
        var result = order(visible, using: pins).filter { $0 != id }
        let i = target.flatMap { result.firstIndex(of: $0) } ?? result.count
        result.insert(id, at: i)
        pins = result
    }
}

/// A view of existing chats. Pinning or moving a child gives it a separate
/// place in the sidebar without breaking the link back to its parent.
struct ContinuationTree {
    struct Row: Identifiable {
        let session: Session
        var depth = 0
        var hasChildren = false
        var id: UUID { session.id }
    }

    var pinned: [Row] = []
    var others: [Row] = []

    init(_ live: [Session], index: WorkspaceIndex) {
        let ids = Set(live.map(\.id))
        var parents: [UUID: UUID] = [:]
        var children: [UUID: [Session]] = [:]
        for chat in live where !chat.pinned {
            guard let parent = chat.chatState.continuedFrom, ids.contains(parent), parent != chat.id,
                  index.membership[parent] == index.membership[chat.id] else { continue }
            parents[chat.id] = parent
            children[parent, default: []].append(chat)
        }

        // A new continuation brings the whole group up in Recent. Resolve
        // each path once, including the case of a malformed circular link.
        var roots: [UUID: UUID] = [:]
        var groups: [UUID: [Row]] = [:]
        var order: [UUID] = []
        for chat in live {
            var root = chat.id
            var path = Set<UUID>()
            while let parent = parents[root], roots[root] == nil, path.insert(root).inserted {
                root = parent
            }
            root = roots[root] ?? root
            if roots[root] == nil { order.append(root) }
            roots[root] = root
            for id in path { roots[id] = root }
        }

        let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<UUID>()
        for id in order {
            guard let root = byID[id] else { continue }
            var stack = [(root, 0)]
            while let (chat, depth) = stack.popLast() {
                guard seen.insert(chat.id).inserted else { continue }
                let next = children[chat.id] ?? []
                groups[id, default: []].append(Row(session: chat, depth: depth, hasChildren: !next.isEmpty))
                if index.foldedChats?.contains(chat.id) != true {
                    for child in next.reversed() { stack.append((child, depth + 1)) }
                }
            }
        }
        let pins = index.order(order.filter { byID[$0]?.pinned == true }, using: index.pins)
        pinned = pins.flatMap { groups[$0] ?? [] }
        others = order.filter { byID[$0]?.pinned != true }.flatMap { groups[$0] ?? [] }
    }
}

@Observable final class Workspace {
    static let shared = Workspace()
    private let file: URL
    var page: WorkspacePage?
    var sheet: WorkspaceSheet?
    var index: WorkspaceIndex { didSet { Store.shared.save(index, to: file) } }
    var removedTask: ScheduledTask?
    var filter: ChatFilter = .all

    private init() {
        file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Harness/workspace.json")
        index = Store.shared.read(WorkspaceIndex.self, from: file) ?? WorkspaceIndex()
    }

    func projectID(for chat: UUID) -> UUID? { index.membership[chat] }
    func move(_ chat: UUID, to project: UUID?) { index.move(chat, to: project) }
    func didSelect(_ id: UUID) {
        page = nil
        index.select(id)
        if let key = index.membership[id],
           let i = index.projects.firstIndex(where: { $0.id == key && $0.collapsed }) {
            index.projects[i].collapsed = false
        }
    }

    func forget(_ id: UUID) {
        var value = index
        value.membership[id] = nil
        value.pins.removeAll { $0 == id }
        value.recent.removeAll { $0 == id }
        value.alerts[id] = nil
        value.foldedChats?.remove(id)
        index = value
    }

    func ordered(_ list: [Session], recent: Bool = false) -> [Session] {
        let map = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { old, _ in old })
        return index.order(list.map(\.id), using: recent ? index.recent : index.pins).compactMap { map[$0] }
    }

    func pin(_ session: Session, before id: UUID?, model: AppModel) {
        if !session.pinned { model.togglePin(session) }
        index.reorder(session.id, before: id, visible: model.sessions.filter(\.pinned).map(\.id))
    }
}

enum ChatFilter: String, CaseIterable {
    case all = "All", unread = "Unread", working = "Working", needsYou = "Needs you", archived = "Archived"

    func matches(_ s: Session) -> Bool {
        if self == .archived { return s.archived }
        if s.archived { return false }
        switch self {
        case .unread: return s.unread
        case .working: return s.isWorking || !s.sideRuns.isEmpty
        case .needsYou: return WorkStatus.state(s) == .waiting
        default: return !s.messages.isEmpty || s.hasDraft || s.isWorking || !s.queued.isEmpty
        }
    }
}

struct WorkspaceSheetView: View {
    @Environment(AppModel.self) private var model
    let sheet: WorkspaceSheet

    @ViewBuilder private var content: some View {
        switch sheet {
        case .search, .recent, .actions: ChatFinder(mode: sheet)
        case .project(let id): ProjectEditor(id: id)
        case .move(let id):
            if let s = session(id) { MoveChatView(session: s) }
        case .notifications(let id): ChatAlertOptions(id: id)
        case .export(let id):
            if let s = session(id) { ExportConversation(session: s) }
        case .remind(let id, let message):
            if let s = session(id) { ScheduleTimeSheet(session: s, message: message) }
        case .snooze(let id): ScheduleTimeSheet(task: id)
        }
    }

    private func session(_ id: UUID) -> Session? { model.sessions.first { $0.id == id } }

    private var finder: Bool { sheet == .search || sheet == .recent || sheet == .actions }

    private var usesSidePanel: Bool {
        switch sheet {
        case .move, .notifications: true
        default: false
        }
    }

    var body: some View {
        if usesSidePanel {
            content.font(Fonts.panel).foregroundStyle(Palette.text)
                .padding(.horizontal, 16).padding(.top, 12)
                .frame(width: 324).frame(maxHeight: .infinity, alignment: .topLeading)
                .background(Palette.bg, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
                .contentShape(Rectangle())
                .padding(8).frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            panel
        }
    }

    private var panel: some View {
        content
            .font(Fonts.panel)
            .foregroundStyle(Palette.text)
            .padding(finder ? 14 : 22)
            .frame(width: sheet == .search ? 610 : sheet == .actions ? 590 : 536, alignment: .leading)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.borderStrong))
            .overlay(alignment: .topTrailing) {
                if !finder {
                    Button { Workspace.shared.sheet = nil } label: {
                        Image(systemName: "xmark").foregroundStyle(Palette.text2).frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Close").keyboardShortcut(.cancelAction).padding(15)
                }
            }
    }
}

private struct ProjectEditor: View {
    let id: UUID?
    private var workspace: Workspace { .shared }
    @StateObject private var title = Box("")
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(id == nil ? "New project" : "Rename project").font(Fonts.title)
            TextField("Project name", text: $title.value).focused($focused)
                .textFieldStyle(.plain).onSubmit(save)
                .padding(10).background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
            Text("Moving chats keeps their folders and permissions unchanged.")
                .font(Fonts.small).foregroundStyle(Palette.text2)
            HStack {
                Spacer()
                SecondaryButton(label: "Cancel") { workspace.sheet = nil }
                PrimaryButton(label: id == nil ? "Create project" : "Rename", action: save).disabled(!canSave)
            }
        }
        .onAppear {
            title.value = workspace.index.projects.first { $0.id == id }?.title ?? ""
            focused = true
        }
    }

    private var value: String { title.value.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool {
        !value.isEmpty && !workspace.index.projects.contains { $0.id != id && $0.title.localizedCaseInsensitiveCompare(value) == .orderedSame }
    }
    private func save() {
        guard canSave else { return }
        if let id, let i = workspace.index.projects.firstIndex(where: { $0.id == id }) {
            workspace.index.projects[i].title = value
        } else {
            workspace.index.projects.append(ChatProject(title: value))
        }
        workspace.filter = .all
        workspace.sheet = nil
    }
}

private struct MoveChatView: View {
    @Environment(AppModel.self) private var model
    let session: Session
    private var workspace: Workspace { .shared }

    var body: some View {
        let pins = workspace.ordered(model.sessions.filter { $0.pinned && !$0.archived })
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Organise chats").font(Fonts.bodyStrong)
                Spacer()
                Button("Done") { workspace.sheet = nil }.buttonStyle(QuietActionStyle()).keyboardShortcut(.cancelAction)
            }.frame(height: 32)
            Rectangle().fill(Palette.border).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !pins.isEmpty {
                        Text("Pinned order").font(Fonts.bodyStrong).padding(.vertical, 6)
                        ForEach(pins.indices, id: \.self) { i in
                            let pin = pins[i]
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(pin.title).lineLimit(1).help(pin.title)
                                    Text(position(i)).font(Fonts.small).foregroundStyle(Palette.text2)
                                }
                                Spacer(minLength: 0)
                                if i > 0 {
                                    Button("Move up") {
                                        workspace.pin(pin, before: pins[i-1].id, model: model)
                                    }.buttonStyle(QuietActionStyle()).fixedSize()
                                }
                                if i + 1 < pins.count {
                                    Button("Move down") {
                                        workspace.pin(pin, before: i+2 < pins.count ? pins[i+2].id : nil, model: model)
                                    }.buttonStyle(QuietActionStyle()).fixedSize()
                                }
                            }.frame(height: 60).padding(.horizontal, 10)
                        }
                        Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 8)
                    }
                    Text("Move chat to").font(Fonts.bodyStrong).padding(.top, 4)
                    Text(session.title).font(Fonts.small).lineLimit(1).foregroundStyle(Palette.text2)
                    ForEach(workspace.index.projects) { option($0.id, $0.title) }
                    option(nil, "No project")
                    Text("Moving a chat keeps its folder, models and permissions unchanged.")
                        .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                }.padding(.bottom, 18)
            }.scrollIndicators(.hidden)
        }
    }

    private func position(_ index: Int) -> String {
        switch index {
        case 0: return "First"
        case 1: return "Second"
        case 2: return "Third"
        default: return "Position \(index + 1)"
        }
    }

    private func option(_ id: UUID?, _ title: String) -> some View {
        let current = workspace.projectID(for: session.id) == id
        return Button {
            workspace.move(session.id, to: id)
            workspace.sheet = nil
        } label: {
            HStack {
                Text(title).lineLimit(1)
                Spacer()
                Text(current ? "Current" : "Move").font(Fonts.smallStrong).foregroundStyle(Palette.accent)
            }.padding(.horizontal, 10).frame(height: 48).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
    }
}

private struct ChatAlertOptions: View {
    @Environment(AppModel.self) private var model
    let id: UUID
    @StateObject private var options = Box(ChatAlerts())
    @StateObject private var choice = Box(0)
    private let labels = ["All activity", "For an hour", "Until tomorrow", "Until I turn alerts back on"]
    private var workspace: Workspace { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Chat notifications").font(Fonts.bodyStrong)
                Spacer()
                Button("Done") {
                    workspace.index.alerts[id] = choice.value == 0 ? nil : options.value
                    workspace.sheet = nil
                }.buttonStyle(QuietActionStyle()).keyboardShortcut(.defaultAction)
            }.frame(height: 32)
            Rectangle().fill(Palette.border).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.sessions.first { $0.id == id }?.title ?? "This chat")
                        .font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                    VStack(spacing: 0) {
                        ForEach(labels.indices, id: \.self) { i in
                            Button {
                                choice.value = i
                                switch i {
                                case 0: options.value.until = .distantPast
                                case 1: options.value.until = Date().addingTimeInterval(3600)
                                case 2: options.value.until = ScheduleTimeSheet.tomorrow
                                default: options.value.until = .distantFuture
                                }
                            } label: {
                                HStack {
                                    Text(labels[i])
                                    Spacer()
                                    if choice.value == i {
                                        Text("Selected").font(Fonts.small).foregroundStyle(Palette.accent)
                                    }
                                }.padding(.horizontal, 12).frame(height: 42).contentShape(Rectangle())
                                    .background(choice.value == i ? Palette.surface2 : .clear)
                            }.buttonStyle(.plain).accessibilityAddTraits(choice.value == i ? .isSelected : [])
                        }
                    }
                    .background(Palette.surface).clipShape(RoundedRectangle(cornerRadius: 10))
                    if choice.value != 0 {
                        Text("Still notify me about").font(Fonts.smallStrong).padding(.top, 6)
                        VStack(spacing: 0) {
                            PreferenceSwitch(title: "Approvals and questions", on: $options.value.requests)
                            PreferenceSwitch(title: "Failed tasks", on: $options.value.failures)
                            PreferenceSwitch(title: "Completed work", on: $options.value.completions)
                        }.background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                        Text("Your global notification settings still apply.")
                            .font(Fonts.small).foregroundStyle(Palette.text2)
                    }
                }
            }
            Button("Cancel") { workspace.sheet = nil }
                .buttonStyle(QuietActionStyle()).keyboardShortcut(.cancelAction).padding(.bottom, 12)
        }.onAppear {
            guard let prior = workspace.index.alerts[id], prior.until > Date() else { return }
            options.value = prior
            choice.value = prior.until == .distantFuture ? 3 : Calendar.current.isDateInTomorrow(prior.until) ? 2 : 1
        }
    }
}
