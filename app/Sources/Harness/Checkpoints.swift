import AppKit
import SwiftUI

/// Your files as they were before an agent's turn: a git commit kept under refs/harness/, so
/// nothing in your branch, index or stash changes. Untracked files are included; ignored ones aren't.
struct Checkpoint: Codable, Identifiable, Equatable {
    var id = UUID()
    var at = Date()
    var who: String          // "Before Claude", "Before restore"
    var what: String         // the message that started the turn
    var commit: String
    var tree: String
    /// Taken before an agent's turn (not before a restore or an apply).
    var beforeAgent: Bool { who != "Before restore" && who != "Before applying" }
}

/// A chat working in its own git worktree, to try something without touching your folder.
struct Worktree: Codable, Equatable {
    var path: String         // the worktree's root
    var branch: String
    var repo: String         // the main folder's repository root
    var base: String         // the commit it started from
}

enum Git {
    /// Runs git in a folder. `env` adds variables; `ok` lists exit codes that count as success.
    /// posix_spawn, not Process: about 10 ms a call instead of 70, which matters before every agent turn.
    @discardableResult
    static func run(_ args: [String], in folder: String, env: [String: String] = [:], ok: Set<Int32> = [0], trim: Bool = true) -> String? {
        guard let (status, data) = spawn(["/usr/bin/git", "-C", folder] + args, env: env), ok.contains(status) else { return nil }
        let s = String(decoding: data, as: UTF8.self)
        return trim ? s.trimmingCharacters(in: .whitespacesAndNewlines) : s
    }

    static func spawn(_ args: [String], env: [String: String]) -> (Int32, Data)? {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        var fa: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fa)
        posix_spawn_file_actions_adddup2(&fa, fds[1], 1)
        posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addclose(&fa, fds[0])
        posix_spawn_file_actions_addclose(&fa, fds[1])
        var vars = ProcessInfo.processInfo.environment
        for (k, v) in env { vars[k] = v }
        let argv = args.map { strdup($0) } + [nil]
        let envp = vars.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, args[0], &fa, nil, argv, envp)
        posix_spawn_file_actions_destroy(&fa)
        close(fds[1])
        guard rc == 0 else { close(fds[0]); return nil }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fds[0], &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        close(fds[0])
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
        return (code, data)
    }

    static func root(of folder: URL) -> String? { run(["rev-parse", "--show-toplevel"], in: folder.path) }

    /// Every file under the repository as it is now, as a commit (parent: HEAD). Uses its own index file.
    static func snapshot(_ root: String, message: String) -> (commit: String, tree: String)? {
        snapshotLock.lock(); defer { snapshotLock.unlock() }
        // Harness's own index for this repository, kept between checkpoints: it remembers every file's
        // timestamp, untracked ones too, so only files that changed are read again.
        let index = NSTemporaryDirectory() + "harness-index-" + String(root.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }, radix: 36)
        let env = ["GIT_INDEX_FILE": index]
        let head = run(["rev-parse", "--verify", "-q", "HEAD"], in: root)
        if !FileManager.default.fileExists(atPath: index) {
            // Start from a copy of the real index, which already knows the tracked files.
            if let real = run(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: root),
               (try? FileManager.default.copyItem(atPath: real, toPath: index)) != nil {
            } else if let head { run(["read-tree", head], in: root, env: env) }
        }
        guard run(["add", "-A"], in: root, env: env) != nil, let tree = run(["write-tree"], in: root, env: env), !tree.isEmpty else { return nil }
        let args = ["-c", "user.name=Harness", "-c", "user.email=harness@localhost", "commit-tree", tree, "-m", message] + (head.map { ["-p", $0] } ?? [])
        guard let commit = run(args, in: root), !commit.isEmpty else { return nil }
        return (commit, tree)
    }

    private static let snapshotLock = NSLock()

    /// Files that differ between two trees: (status letter, path from the root). NUL-separated, so
    /// names with accents or spaces come through as they are, not quoted.
    static func changes(from a: String, to b: String, in root: String) -> [(String, String)] {
        let parts = (run(["diff", "--name-status", "--no-renames", "-z", a, b], in: root, trim: false) ?? "")
            .split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        return stride(from: 0, to: parts.count - 1, by: 2).map { (parts[$0], parts[$0 + 1]) }
    }
}

extension AppModel {
    /// Saves a checkpoint (when the files changed since the last one), then runs `go`. Only in git
    /// folders, and only when the agent may edit.
    func checkpointThen(_ s: Session, who: String, what: String, _ go: @escaping () -> Void) {
        guard s.turnAccess != .plan, s.gitRoot != "" else { go(); return }
        let folder = s.folder, known = s.gitRoot, lastTree = s.checkpoints.last?.tree
        DispatchQueue.global(qos: .userInitiated).async {
            let root = known ?? Git.root(of: folder) ?? ""
            let snap = root.isEmpty ? nil : Git.snapshot(root, message: "Harness checkpoint: \(who)")
            if let snap, snap.tree != lastTree { Git.run(["update-ref", "refs/harness/\(s.id.uuidString.prefix(8))/\(snap.commit.prefix(12))", snap.commit], in: root) }
            DispatchQueue.main.async { [weak self] in
                s.gitRoot = root
                if let snap, snap.tree != s.checkpoints.last?.tree {
                    s.checkpoints.append(Checkpoint(who: who, what: String(what.prefix(140)), commit: snap.commit, tree: snap.tree))
                    self?.save(s)
                }
                go()
            }
        }
    }

    /// Puts the files back as they were at a checkpoint. Saves the files as they are now first.
    func restore(_ cp: Checkpoint, in s: Session, done: @escaping (String?) -> Void) {
        guard let root = s.gitRoot, !root.isEmpty, !s.isWorking else { done("Wait for the reply to finish."); return }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let now = Git.snapshot(root, message: "Harness checkpoint: Before restore") else {
                DispatchQueue.main.async { done("Couldn't save your current files, so nothing was restored.") }; return
            }
            Git.run(["update-ref", "refs/harness/\(s.id.uuidString.prefix(8))/\(now.commit.prefix(12))", now.commit], in: root)
            var failed: [String] = []
            var back: [String] = []
            for (status, path) in Git.changes(from: cp.tree, to: now.tree, in: root) {
                if status.hasPrefix("A") {
                    do { try FileManager.default.removeItem(atPath: root + "/" + path) } catch { failed.append(path) }
                } else { back.append(path) }
            }
            if !back.isEmpty, Git.run(["restore", "--source=\(cp.commit)", "--worktree", "--"] + back, in: root) == nil { failed += back }
            DispatchQueue.main.async {
                if now.tree != s.checkpoints.last?.tree {
                    s.checkpoints.append(Checkpoint(who: "Before restore", what: "Files as they were before going back to \(cp.at.formatted(date: .omitted, time: .shortened))",
                                                    commit: now.commit, tree: now.tree))
                }
                s.messages.append(ChatMessage(author: .notice, text: "Files restored to \(cp.who.lowercased()) · \(cp.at.formatted(date: .omitted, time: .shortened))"))
                self.save(s)
                done(failed.isEmpty ? nil : "Couldn't restore: " + failed.joined(separator: ", "))
            }
        }
    }

    // MARK: Worktrees

    /// A new chat in its own worktree, starting from the files before the latest agent turn, that tries
    /// the last request again with another model.
    func tryAnotherWay(_ s: Session, with modelId: String, done: @escaping (String?) -> Void) {
        guard let root = s.gitRoot ?? Git.root(of: s.folder), !root.isEmpty else { done("Worktrees need a git repository."); return }
        let request = s.messages.last { $0.author == .you }?.forModel ?? ""
        let base = s.checkpoints.last(where: \.beforeAgent)?.commit
        let rel = s.folder.standardizedFileURL.path.hasPrefix(root + "/") ? String(s.folder.standardizedFileURL.path.dropFirst(root.count + 1)) : ""
        let tag = String(UUID().uuidString.prefix(4)).lowercased()
        let agent = Provider.of(modelId).agent.lowercased()
        let branch = "harness/try-\(agent)-\(tag)"
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Harness/Worktrees/\((root as NSString).lastPathComponent)-\(agent)-\(tag)").path
        DispatchQueue.global(qos: .userInitiated).async {
            // No checkpoint yet: start from the files as they are now.
            let start = base ?? Git.snapshot(root, message: "Harness: start of \(branch)")?.commit
            guard let start, Git.run(["worktree", "add", "-q", "-b", branch, dir, start], in: root) != nil else {
                DispatchQueue.main.async { done("Git couldn't make the worktree.") }; return
            }
            DispatchQueue.main.async {
                let folder = rel.isEmpty ? dir : dir + "/" + rel
                let n = Session(record: SessionRecord(id: UUID(), title: s.title + " · try " + ModelChoice.short(modelId), updated: Date(),
                                                      messages: s.messages.filter { $0.author != .notice }, claudeSessionId: nil, model: modelId,
                                                      effort: ModelChoice.efforts(for: modelId).contains { $0.0 == s.effort } ? s.effort : "medium",
                                                      folder: folder, unread: false))
                n.worktree = Worktree(path: dir, branch: branch, repo: root, base: start)
                n.gitRoot = dir
                n.access = s.access == .plan ? .acceptEdits : s.access
                n.carryOver = true
                n.messages.append(ChatMessage(author: .notice, text: "Working in a separate worktree (\(branch)). Your folder isn’t touched."))
                self.sessions.insert(n, at: 0)
                self.select(n)
                self.send("""
                Try another way: do my last request again in this worktree, with a different approach from the earlier attempt. \
                The files here are from before that attempt.

                My last request was:
                \(request)
                """, in: n)
                done(nil)
            }
        }
    }

    /// Brings the worktree's changes into the main folder, after a checkpoint there.
    func applyWorktree(_ s: Session, done: @escaping (String?) -> Void) {
        guard let w = s.worktree, !s.isWorking else { done("Wait for the reply to finish."); return }
        let main = sessions.first { $0.gitRoot == w.repo && $0.worktree == nil }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let now = Git.snapshot(w.path, message: "Harness: \(w.branch)"),
                  let patch = Git.run(["diff", "--binary", w.base, now.commit], in: w.path, trim: false), !patch.isEmpty else {
                DispatchQueue.main.async { done("There are no changes in the worktree to apply.") }; return
            }
            // Your folder first gets a checkpoint, so Apply can be undone.
            if let cp = Git.snapshot(w.repo, message: "Harness checkpoint: Before applying \(w.branch)") {
                Git.run(["update-ref", "refs/harness/apply/\(cp.commit.prefix(12))", cp.commit], in: w.repo)
                DispatchQueue.main.async {
                    main?.checkpoints.append(Checkpoint(who: "Before applying", what: w.branch, commit: cp.commit, tree: cp.tree))
                }
            }
            let file = NSTemporaryDirectory() + "harness-\(UUID().uuidString).patch"
            try? patch.write(toFile: file, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(atPath: file) }
            let ok = Git.run(["apply", "--whitespace=nowarn", file], in: w.repo) != nil
            DispatchQueue.main.async {
                if ok { s.messages.append(ChatMessage(author: .notice, text: "Applied this worktree’s changes to \((w.repo as NSString).lastPathComponent)")); self.save(s) }
                done(ok ? nil : "The changes don’t apply cleanly: your folder changed in the same places. Nothing was changed.")
            }
        }
    }

    /// Deletes the worktree and its branch. The chat stays, as a record.
    func removeWorktree(_ s: Session) {
        guard let w = s.worktree else { return }
        s.engine?.shutdown(); s.engine = nil
        DispatchQueue.global(qos: .userInitiated).async {
            Git.run(["worktree", "remove", "--force", w.path], in: w.repo)
            Git.run(["branch", "-D", w.branch], in: w.repo)
            DispatchQueue.main.async {
                s.worktree = nil
                s.messages.append(ChatMessage(author: .notice, text: "Removed the worktree and the \(w.branch) branch"))
                self.save(s)
            }
        }
    }
}

// MARK: Views

/// Changes › Checkpoints.
struct CheckpointList: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var confirming = Box<UUID?>(nil)
    @StateObject private var error = Box<String?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Checkpoints").font(Fonts.smallStrong).foregroundStyle(Palette.text2)
                CountBadge(count: session.checkpoints.count)
            }
            .padding(.leading, 8)
            VStack(spacing: 0) {
                ForEach(session.checkpoints.reversed()) { cp in
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 12)).foregroundStyle(Palette.text2)
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 4) {
                                Text(cp.who).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                                Text("“\(cp.what)”").font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                            }
                            Text(cp.at.formatted(date: .omitted, time: .shortened)).font(Fonts.small).foregroundStyle(Palette.text3)
                        }
                        Spacer(minLength: 8)
                        SecondaryButton(label: "Restore") { confirming.value = cp.id }
                            .disabled(session.isWorking)
                            .popover(isPresented: Binding(get: { confirming.value == cp.id }, set: { if !$0 { confirming.value = nil } }), arrowEdge: .bottom) {
                                confirm(cp)
                            }
                    }
                    .padding(.leading, 8).padding(.trailing, 4).padding(.vertical, 8)
                }
            }
            .padding(4)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
            if let e = error.value { Text(e).font(Fonts.small).foregroundStyle(Palette.red).padding(.leading, 8) }
            Text("Meldryn saves your files before each agent turn that can change them, untracked files too. Restoring saves your current files first, so it can be undone.")
                .font(Fonts.small).foregroundStyle(Palette.text3).fixedSize(horizontal: false, vertical: true).padding(.leading, 8)
        }
    }

    private func confirm(_ cp: Checkpoint) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Restore files from \(cp.at.formatted(date: .omitted, time: .shortened))?").font(Fonts.smallStrong).foregroundStyle(Palette.text)
            Text("Files go back to how they were \(cp.who.lowercased())’s turn. Your files as they are now are saved as a checkpoint first.")
                .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                QuietButton(icon: nil, label: "Cancel", color: Palette.text) { confirming.value = nil }
                PrimaryButton(label: "Restore") {
                    confirming.value = nil
                    model.restore(cp, in: session) { error.value = $0 }
                }
            }
        }
        .padding(16).frame(width: 320)
    }
}

/// A chat in a worktree: where it is, Apply, Open, Remove.
struct WorktreeBlock: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let worktree: Worktree
    @StateObject private var message = Box<String?>(nil)
    @StateObject private var confirmRemove = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 14)).foregroundStyle(Palette.accent)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Worktree · \(worktree.branch)").font(Fonts.smallStrong).foregroundStyle(Palette.text).lineLimit(1)
                    Text("Separate from \((worktree.repo as NSString).lastPathComponent). Your folder isn’t touched until you apply.")
                        .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                PrimaryButton(label: "Apply to main folder", icon: "checkmark") { model.applyWorktree(session) { message.value = $0 ?? "Applied. Your folder has a checkpoint from just before." } }
                    .disabled(session.isWorking)
                SecondaryButton(label: "Open", icon: "folder") { NSWorkspace.shared.open(URL(fileURLWithPath: worktree.path)) }
                Spacer()
                QuietButton(icon: "trash", label: "Remove", color: Palette.text) { confirmRemove.value = true }
                    .popover(isPresented: $confirmRemove.value, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Remove this worktree?").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Text("Deletes the worktree folder and the \(worktree.branch) branch. Changes you haven’t applied are lost.")
                                .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                            HStack { Spacer(); QuietButton(icon: nil, label: "Cancel", color: Palette.text) { confirmRemove.value = false }
                                DangerButton(label: "Remove") { confirmRemove.value = false; model.removeWorktree(session) } }
                        }
                        .padding(16).frame(width: 320)
                    }
            }
            if let m = message.value { Text(m).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

/// "Try another way": a model picker that starts a worktree chat.
struct TryAnotherWayMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let close: () -> Void
    @StateObject private var error = Box<String?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Try another way").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Text("A new chat in its own git worktree, with this chat so far. Your folder stays as it is.")
                    .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            ForEach([Provider.claude, .openai, .grok], id: \.self) { p in
                Button {
                    model.tryAnotherWay(session, with: p == session.provider ? session.model : ModelChoice.everyday(p)) { err in
                        if let err { error.value = err } else { close() }
                    }
                } label: {
                    HStack(spacing: 8) { Avatar(provider: p, size: 16); Text(p.agent).font(Fonts.small).foregroundStyle(Palette.text); Spacer() }
                        .padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if let e = error.value { Text(e).font(Fonts.small).foregroundStyle(Palette.red).padding(8) }
        }
        .padding(4).frame(width: 300)
    }
}
