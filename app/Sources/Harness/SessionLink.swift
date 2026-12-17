import Foundation

// Sessions link: a model in a Meldryn chat can find, read and ask sessions the user has in Claude Code, Codex and
// Grok Build. Each tool is reached directly, by its own command-line tool and its own files on this Mac.
// Nothing goes through another app.

/// One session of one tool, as it's listed.
struct LinkedSession: Equatable {
    var app: Provider
    var id: String
    var title: String
    var folder: String
    var updated: Date
    /// It's open and working right now, so a message can't go into it safely.
    var busy = false
}

/// One message in a session: what was said, without the tool work behind it.
struct LinkedLine: Equatable {
    enum Who: String { case user, assistant }
    var who: Who
    var text: String
    var at: Date?
}

/// What a session that's asked may do. Never more than the model asking may do itself.
enum LinkReach { case read, edit }

struct LinkProblem: LocalizedError {
    var errorDescription: String?
    init(_ why: String) { errorDescription = why }
}

/// A question on its way to a session. `done` is called once, on the main thread.
final class LinkAsk {
    let id = UUID()
    let session: LinkedSession
    let started = Date()
    private(set) var result: Result<String, Error>?
    /// Set when the answer came from a copy, because the session itself was open elsewhere.
    var copied = false
    var cancel: (() -> Void)?
    private var waiting: [() -> Void] = []

    init(_ s: LinkedSession) { session = s }

    func finish(_ r: Result<String, Error>) {
        DispatchQueue.main.async {
            guard self.result == nil else { return }
            self.cancel = nil
            self.result = r
            let w = self.waiting; self.waiting = []
            w.forEach { $0() }
        }
    }
    /// Main thread. Runs `f` once there's a result, at once if there is one.
    func whenDone(_ f: @escaping () -> Void) { if result != nil { f() } else { waiting.append(f) } }
}

/// How one tool's sessions are reached. Calls block, so they're made off the main thread.
protocol SessionSource {
    var app: Provider { get }
    /// Newest first. `search` matches the title, the folder and, where that's quick, the words. Sessions made by
    /// tests and helpers (temporary folders, subagents, title writers) are left out.
    func list(search: String?, limit: Int) throws -> [LinkedSession]
    func find(_ id: String) throws -> LinkedSession?
    /// Oldest first, the last `limit` messages. Must stay quick on a session file of hundreds of megabytes.
    func read(_ id: String, limit: Int) throws -> [LinkedLine]
    /// Sends `text` into the session through the tool's own command and returns at once.
    func ask(_ s: LinkedSession, _ text: String, files: [String], reach: LinkReach) throws -> LinkAsk
}
