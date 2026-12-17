import SwiftUI

enum WorkspacePage { case activity, trash }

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

    var body: some View {
        content
            .font(Fonts.panel)
            .foregroundStyle(Palette.text)
            .padding(20).frame(width: 560, alignment: .leading)
            .frame(minHeight: 48)
            .background(Palette.surface)
            .overlay(alignment: .topTrailing) {
                Button { Workspace.shared.sheet = nil } label: {
                    Image(systemName: "xmark").foregroundStyle(Palette.text2).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain).accessibilityLabel("Close").keyboardShortcut(.cancelAction).padding(12)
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
                .textFieldStyle(.roundedBorder).onSubmit(save)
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
        VStack(alignment: .leading, spacing: 12) {
            Text("Move chat to").font(Fonts.title)
            Text(session.title).lineLimit(1).foregroundStyle(Palette.text2)
            ScrollView {
                VStack(spacing: 4) {
                    option(nil, "No project")
                    ForEach(workspace.index.projects) { option($0.id, $0.title) }
                }
            }.frame(maxHeight: 220)
            Text("The chat keeps its working folder and permissions.").font(Fonts.small).foregroundStyle(Palette.text2)
            if session.pinned {
                Divider()
                let pins = workspace.ordered(model.sessions.filter(\.pinned))
                if let i = pins.firstIndex(where: { $0.id == session.id }) {
                    HStack {
                        Text("Pinned order")
                        Spacer()
                        Button("Move up") {
                            if i > 0 { workspace.pin(session, before: pins[i-1].id, model: model) }
                        }.disabled(i == 0)
                        Button("Move down") {
                            workspace.pin(session, before: i+2 < pins.count ? pins[i+2].id : nil, model: model)
                        }.disabled(i == pins.count-1)
                    }
                }
            }
        }
    }
    private func option(_ id: UUID?, _ title: String) -> some View {
        Button {
            workspace.move(session.id, to: id)
            workspace.sheet = nil
        } label: {
            HStack {
                Image(systemName: "folder")
                Text(title)
                Spacer()
                if workspace.projectID(for: session.id) == id { Image(systemName: "checkmark").foregroundStyle(Palette.accent) }
            }.padding(10).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct ChatAlertOptions: View {
    let id: UUID
    @StateObject private var options = Box(ChatAlerts())
    @StateObject private var choice = Box(0)
    private let labels = ["All activity", "For an hour", "Until tomorrow", "Until I turn alerts back on"]
    private var workspace: Workspace { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Chat notifications").font(Fonts.title)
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
                        Text(labels[i]); Spacer()
                        if choice.value == i { Image(systemName: "checkmark").foregroundStyle(Palette.accent) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if choice.value != 0 {
                Divider()
                Text("Still notify me about").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                Toggle("Approvals and questions", isOn: $options.value.requests)
                Toggle("Failed tasks", isOn: $options.value.failures)
                Toggle("Completed work", isOn: $options.value.completions)
                Text("Your global notification settings still apply.").font(Fonts.small).foregroundStyle(Palette.text2)
            }
            HStack {
                Spacer()
                PrimaryButton(label: "Save") {
                    workspace.index.alerts[id] = choice.value == 0 ? nil : options.value
                    workspace.sheet = nil
                }
            }
        }.onAppear {
            guard let prior = workspace.index.alerts[id], prior.until > Date() else { return }
            options.value = prior
            choice.value = prior.until == .distantFuture ? 3 : Calendar.current.isDateInTomorrow(prior.until) ? 2 : 1
        }
    }
}
