import SwiftUI

/// Which page the side panel shows.
enum PanelTab: String { case overview, changes, browser, terminal }

/// Every change in the chat in one place: each file once, its edits in order with who made them,
/// plus the folder's git state and files changed outside the chat.
struct ChangesView: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var git = Box(GitState())
    @StateObject private var current = Box<String?>(nil)   // the latest review's files as they are now
    @StateObject private var trying = Box(false)

    @StateObject private var teammate = Box<String?>(nil)

    struct Edit: Identifiable {
        let id: String
        let message: UUID?
        let who: String
        let provider: Provider
        let date: Date
        let diff: String
    }
    struct File { let path: String; var name: String; var added = 0; var removed = 0; var edits: [Edit] = []; var providers: [Provider] = [] }

    var body: some View {
        let authors = editAuthors
        let filter = teammate.value.flatMap { authors.contains($0) && authors.count > 1 ? $0 : nil }
        let files = chatFiles(by: filter)
        let outside = filter == nil ? git.value.entries.filter { e in !files.contains { $0.path == e.path } } : []
        // Changed since this chat's first checkpoint, but not by an edit tool: a command did it.
        let byCommand = outside.filter { git.value.byChat.contains($0.path) }
        let others = outside.filter { !git.value.byChat.contains($0.path) }
        let selected = model.changesFile.flatMap { p in files.first { $0.path == p } } ?? (model.changesFile == nil ? files.first : nil)
        VStack(alignment: .leading, spacing: 16) {
            gitLine(outside: others.count)
            HStack(spacing: 8) {
                if git.value.branch != nil && session.worktree == nil && !session.messages.isEmpty {
                    QuietButton(icon: nil, label: "Try another way", color: Palette.text) { trying.value = true }
                        .disabled(session.isWorking)
                        .popover(isPresented: $trying.value, arrowEdge: .bottom) { TryAnotherWayMenu(session: session) { trying.value = false } }
                        .help("Redo the last request with another model in a separate git worktree")
                }
                if (!files.isEmpty || !git.value.entries.isEmpty) && session.reviews.last?.state != .running {
                    PrimaryButton(label: session.reviews.isEmpty ? "Codex review" : "Review again") { model.startReview(session) }
                        .disabled(session.isWorking).opacity(session.isWorking ? 0.5 : 1)
                        .help(session.isWorking ? "Wait for the reply to finish" : "Codex reviews a frozen copy of these changes. It can't edit anything.")
                }
            }
            if let w = session.worktree { WorktreeBlock(session: session, worktree: w) }
            if let r = session.reviews.last {
                ReviewBlock(session: session, review: r, outdated: r.state == .done && current.value != nil && current.value != r.diff)
            }
            if authors.count > 1 {
                let people = authors.map { ($0, Optional($0)) }
                ChoiceButton(label: "Edited by", options: [("Everyone", String?.none)] + people,
                             selected: teammate.value) { teammate.value = $0 }
                .onChange(of: teammate.value) { model.changesFile = nil }
            }
            if files.isEmpty && outside.isEmpty {
                Text("No changes yet. Edits made in this chat show here, file by file.")
                    .font(Fonts.small).foregroundStyle(Palette.text3)
            }
            if !files.isEmpty {
                list {
                    ForEach(files, id: \.path) { f in
                        fileRow(name: f.name, selected: selected?.path == f.path, path: f.path) {
                            HStack(spacing: -4) { ForEach(f.providers, id: \.self) { Avatar(provider: $0, size: 16) } }
                            Text("+\(f.added)").font(Fonts.smallStrong).foregroundStyle(Palette.green).monospacedDigit()
                            Text("−\(f.removed)").font(Fonts.smallStrong).foregroundStyle(Palette.red).monospacedDigit()
                        }
                    }
                }
            }
            if !byCommand.isEmpty {
                Text("Changed by commands in this chat").font(Fonts.smallStrong).foregroundStyle(Palette.text2).padding(.leading, 8)
                list {
                    ForEach(byCommand, id: \.path) { e in
                        fileRow(name: e.name, selected: model.changesFile == e.path, path: e.path) {
                            Text(e.label).font(Fonts.small).foregroundStyle(Palette.text2)
                        }
                    }
                }
            }
            if !others.isEmpty {
                Text("Changed outside this chat").font(Fonts.smallStrong).foregroundStyle(Palette.text2).padding(.leading, 8)
                list {
                    ForEach(others, id: \.path) { e in
                        fileRow(name: e.name, selected: model.changesFile == e.path, path: e.path, dim: true) {
                            Text(e.label).font(Fonts.small).foregroundStyle(Palette.text3)
                        }
                    }
                }
            }
            if let f = selected {
                fileHeader(f.path, name: f.name)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(f.edits) { e in
                        HStack(spacing: 8) {
                            Avatar(provider: e.provider, size: 16)
                            Text("\(e.who) · \(e.date.formatted(date: .omitted, time: .shortened))").font(Fonts.small).foregroundStyle(Palette.text2)
                            Spacer(minLength: 0)
                            if let id = e.message {
                                Button { session.jumpTarget = id } label: {
                                    Image(systemName: "arrow.up.backward").frame(width: 22, height: 22)
                                }.buttonStyle(.plain).help("Jump to message")
                                    .accessibilityLabel("Jump to edit by \(e.who)")
                            }
                        }
                        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
                        if e.diff.isEmpty {
                            Text("Written in full; no line-by-line change to show.").font(Fonts.small).foregroundStyle(Palette.text3)
                                .padding(.horizontal, 12).padding(.bottom, 8)
                        } else {
                            DiffView(diff: e.diff)
                        }
                    }
                }
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
            } else if let path = model.changesFile, let e = outside.first(where: { $0.path == path }) {
                fileHeader(e.path, name: e.name)
                Group {
                    if let d = git.value.diffs[e.path], !d.isEmpty { DiffView(diff: d) }
                    else { Text(e.code == "??" ? "A new file git isn't tracking yet." : "Reading the change…").font(Fonts.small).foregroundStyle(Palette.text3).padding(12) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
                .task(id: e.path) { if e.code != "??" { loadDiff(e.path) } }
            }
            if !session.checkpoints.isEmpty { CheckpointList(session: session) }
        }
        .task(id: session.messages.count) { loadGit() }
        .onChange(of: session.isWorking) { if !session.isWorking { loadGit() } }
        .onChange(of: session.reviews.last?.state) { loadGit() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loadGit() }
    }

    // MARK: Chat edits, by file

    private var editAuthors: [String] {
        var authors = Set(session.messages.compactMap { m -> String? in
            guard m.author == .claude, m.steps?.contains(where: { $0.kind == .edit && !$0.failed && $0.detail?.isEmpty == false }) == true else { return nil }
            return m.agent
        })
        if session.liveSteps.contains(where: { $0.kind == .edit && !$0.failed && $0.detail?.isEmpty == false }) {
            authors.insert(session.who)
        }
        return authors.sorted()
    }

    private func chatFiles(by author: String?) -> [File] {
        var order: [String] = [], by: [String: File] = [:]
        let base = session.folder.path + "/"
        func take(_ steps: [Step], who: String, provider: Provider, date: Date, message: UUID?) {
            for s in steps where s.kind == .edit && !s.failed {
                guard let path = s.detail, !path.isEmpty else { continue }
                if by[path] == nil {
                    order.append(path)
                    by[path] = File(path: path, name: path.hasPrefix(base) ? String(path.dropFirst(base.count)) : (path as NSString).lastPathComponent)
                }
                by[path]!.added += s.added ?? 0
                by[path]!.removed += s.removed ?? 0
                by[path]!.edits.append(Edit(id: (message?.uuidString ?? "live") + s.id, message: message, who: who, provider: provider, date: date, diff: s.diff ?? ""))
                if !by[path]!.providers.contains(provider) { by[path]!.providers.append(provider) }
            }
        }
        for m in session.messages where m.author == .claude {
            guard author == nil || author == m.agent else { continue }
            take(m.steps ?? [], who: [m.agent, m.role].compactMap { $0 }.joined(separator: " · "), provider: m.provider, date: m.date, message: m.id)
        }
        if author == nil || author == session.who {
            take(session.liveSteps, who: [session.who, session.current?.role.name].compactMap { $0 }.joined(separator: " · "), provider: session.provider, date: Date(), message: nil)
        }
        return order.compactMap { by[$0] }
    }

    // MARK: Parts

    private func gitLine(outside: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 12)).foregroundStyle(Palette.text2)
            if let b = git.value.branch {
                Text(b).font(Fonts.smallStrong).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle).help(b)
                Text(["\(git.value.entries.count) uncommitted", outside > 0 ? "\(outside) changed outside this chat" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
            } else {
                Text(git.value.loaded ? "This folder isn't a git repository" : "Reading git…").font(Fonts.small).foregroundStyle(Palette.text2)
            }
        }
    }

    private func list<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .padding(4)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }

    private func fileRow<T: View>(name: String, selected: Bool, path: String, dim: Bool = false, @ViewBuilder trailing: () -> T) -> some View {
        Button { model.changesFile = path } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc").font(.system(size: 12)).foregroundStyle(dim ? Palette.text3 : Palette.text2)
                Text(name).font(Fonts.small).foregroundStyle(dim ? Palette.text2 : Palette.text).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, 8).frame(height: 36)
            .background(selected ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(path)
    }

    private func fileHeader(_ path: String, name: String) -> some View {
        HStack(spacing: 8) {
            Text(name).font(Fonts.smallStrong).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 8)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc").frame(width: 26, height: 26)
            }.buttonStyle(.plain).help("Copy path").accessibilityLabel("Copy path")
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            } label: {
                Image(systemName: "arrow.up.forward.square").frame(width: 26, height: 26)
            }.buttonStyle(.plain).help("Open file").accessibilityLabel("Open file")
            .disabled(!FileManager.default.fileExists(atPath: path))
        }
    }

    // MARK: Git, read off the main thread

    struct GitState {
        struct Entry { let path: String; let name: String; let code: String
            var label: String {
                if code == "??" { return "New" }
                let c = code.trimmingCharacters(in: .whitespaces).prefix(1)
                return ["A": "Added", "D": "Deleted", "R": "Renamed", "M": "Modified"][String(c)] ?? "Changed"
            }
        }
        var loaded = false
        var branch: String?
        var entries: [Entry] = []
        var diffs: [String: String] = [:]
        var byChat: Set<String> = []     // changed since the chat's first checkpoint
    }

    /// Files changed since the chat's first checkpoint (absolute paths), whoever changed them.
    static func changedSinceStart(_ first: Checkpoint?, root: String?) -> [String]? {
        guard let first, let root, !root.isEmpty, let now = Git.workingTree(root) else { return nil }
        return Git.changes(from: first.tree, to: now, in: root).map { root + "/" + $0.1 }
    }

    private func loadGit() {
        let folder = session.folder
        let review = session.reviews.last.flatMap { $0.state == .done ? $0.files : nil }
        let s = session
        let first = session.checkpoints.first, root = session.gitRoot
        DispatchQueue.global(qos: .userInitiated).async {
            var st = Self.status(of: folder)
            st.byChat = Set(Self.changedSinceStart(first, root: root ?? Git.root(of: folder)) ?? [])
            let now = review.map { ReviewInput.diff(files: $0, in: folder, chat: s) }
            DispatchQueue.main.async { var st = st; st.diffs = git.value.diffs; git.value = st; current.value = now }
        }
    }

    /// The folder's branch and changed files, from `git status`.
    static func status(of folder: URL) -> GitState {
        let out = git(["-c", "core.quotePath=false", "status", "--porcelain=v1", "-b", "--untracked-files=normal"], in: folder)
        var st = GitState(loaded: true)
        do {
            if let out {
                for line in out.split(separator: "\n").map(String.init) {
                    if line.hasPrefix("## ") {
                        st.branch = (String(line.dropFirst(3)).components(separatedBy: "...").first ?? "").replacingOccurrences(of: "No commits yet on ", with: "")
                        continue
                    }
                    guard line.count > 3 else { continue }
                    var rel = String(line.dropFirst(3))
                    if let arrow = rel.range(of: " -> ") { rel = String(rel[arrow.upperBound...]) }
                    rel = rel.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    st.entries.append(.init(path: folder.appendingPathComponent(rel).path, name: rel, code: String(line.prefix(2))))
                }
            }
        }
        return st
    }

    private func loadDiff(_ path: String) {
        let folder = session.folder
        DispatchQueue.global(qos: .userInitiated).async {
            let raw = Self.git(["diff", "HEAD", "--no-color", "-U3", "--", path], in: folder) ?? ""
            // Keep the "+", "-" and " " lines, as the chat's own diffs are.
            let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                .filter { !$0.hasPrefix("diff ") && !$0.hasPrefix("index ") && !$0.hasPrefix("+++") && !$0.hasPrefix("---") && !$0.hasPrefix("@@") && !$0.hasPrefix("\\") }
            DispatchQueue.main.async { git.value.diffs[path] = lines.joined(separator: "\n") }
        }
    }

    static func git(_ args: [String], in folder: URL) -> String? {
        Git.run(args, in: folder.path, trim: false)
    }
}
