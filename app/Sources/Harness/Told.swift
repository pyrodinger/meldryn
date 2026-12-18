import Foundation

/// What each chat's model has already been told of the app's instructions, yours, and shared memory.
/// Claude Code and Codex write their instructions down once, when a chat starts, and reuse them word for word
/// (which keeps the chat cheap to carry on). So anything that changes later has to go along with a message, or a
/// chat that's already going would never hear of a new fact, or would go on believing one you deleted.
enum Told {
    /// One mark per part: the app's note, your own instructions, the saved facts.
    typealias Marks = [String]

    private static func mark(_ s: String) -> String { String(s.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }, radix: 36) }
    static let app = ClaudeEngine.displayNote + "\n\n" + ClaudeEngine.scheduleNote
    // Keep examples available even when the user doesn't explicitly name a
    // chart or schedule. Native execution guidance stays with each engine.
    static let formats = """
    Markdown tables, labeled fences, verified absolute links, results and how to try. Match the result: link live localhost (keep running), pages or video files. Images only: ![alt](/path.png), verify ≥2x, never upscale. Figma download_assets defaultScale 2, web scale 2, split long pages.
    Chart comparisons inline only (no tools/files/ASCII/publishing). Label examples, give key numbers. Interactive pages use Artifact. Bar/line/area, ≤4 series:
    ```chart
    {"type":"bar","title":"Sales","unit":"USD","x":["A"],"series":[{"name":"Total","values":[3]}]}
    ```
    Offer user-confirmed schedule blocks only (no tools/scripts/cron/calendar). Local at, repeat once/hourly/daily/weekdays/weekly. Reminders omit prompt. Tasks need self-contained prompt. Monitoring adds "here":true instead of at, repeat every 15 minutes/every 30 minutes/hourly, report changes only.
    ```schedule
    {"title":"Call","at":"15:30","repeat":"once"}
    ```
    """
    private static var mine: String { UserProfile.instructions() }

    // Count lets us check a prefix after an import. Lengths keep multiline facts distinct.
    private static func memoryMark(_ facts: ArraySlice<Fact>) -> String {
        let digest = mark(facts.map { "\($0.text.utf8.count):\($0.text)" }.joined())
        return "\(facts.count):\(digest)"
    }

    static func now(app: String = Told.app) -> Marks { [mark(app), mark(mine), memoryMark(SharedMemory.shared.facts[...])] }

    private static var all: [String: Marks] {
        get { UserDefaults.standard.dictionary(forKey: "told") as? [String: Marks] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "told") }
    }
    static func stored(_ thread: String) -> Marks? { all[thread] }
    static func store(_ thread: String, _ m: Marks?) { if all[thread] != m { all[thread] = m } }
    static func isCurrent(_ thread: String?, app: String = Told.app) -> Bool { thread.flatMap(stored) == now(app: app) }

    private static func memoryUpdate(since old: String?) -> String? {
        let facts = SharedMemory.shared.facts
        if let old {
            // Older versions stored just a digest. Skip the update if that list is unchanged.
            if !old.contains(":"), old == mark(facts.map(\.text).joined(separator: "\n")) { return nil }
            if let count = Int(old.prefix { $0 != ":" }), facts.indices.contains(count),
               memoryMark(facts.prefix(count)) == old {
                return "Added to shared memory. Earlier facts still apply:\n" +
                    facts.dropFirst(count).map { "- " + $0.text }.joined(separator: "\n")
            }
        }
        let instructions = old == nil ? SharedMemory.howTo + "\n" : ""
        if facts.isEmpty { return instructions + "Shared memory is now empty: don't rely on facts listed earlier in this chat." }
        return instructions + "Shared memory as it is now. It replaces any earlier list; what's missing from it was deleted or corrected, so don't rely on that:\n" +
            facts.map { "- " + $0.text }.joined(separator: "\n")
    }

    /// What changed since `was`, in words for the model; nil when nothing did. Not known: all of it.
    static func news(since was: Marks?, current now: Marks, app: String) -> String? {
        guard was != now else { return nil }
        let was = was?.count == now.count ? was : nil
        var parts: [String] = []
        if was?[0] != now[0] { parts.append("The app's instructions. These replace what you were told about the chat window before:\n" + app) }
        if was?[1] != now[1], !(was == nil && mine.isEmpty) {
            parts.append(mine.isEmpty ? "The user removed their own instructions for every chat, so the earlier ones no longer hold."
                         : "The user's own instructions, for every chat. These replace any earlier ones:\n" + mine)
        }
        if was?[2] != now[2], let update = memoryUpdate(since: was?[2].nilIfEmpty) { parts.append(update) }
        return parts.isEmpty ? nil : "<system-reminder>Changed since this chat began. No need to mention it.\n\n" + parts.joined(separator: "\n\n") + "</system-reminder>"
    }
}

/// Keeps one engine's chat up to date (see Told).
final class Briefing {
    // Only advertise optional evidence after this process discovered the sessions bridge.
    var sessionToolsReady = false
    private var unnamed: Told.Marks?
    private var pending: (thread: String?, sent: Told.Marks, retry: Told.Marks)?
    let app: String
    private(set) var atStart: Told.Marks
    private var instructions = 0, memory = 0

    init(app: String = Told.app) {
        self.app = app
        atStart = Told.now(app: app)
    }

    /// Count the serialized launch note once, even for an engine warmed before a turn.
    /// This is transport size. A provider may reuse an earlier cached prompt.
    func launchNote() -> String {
        // A user can change preferences or memory while the provider opens.
        atStart = Told.now(app: app)
        let note = ClaudeEngine.systemNote(app: app)
        memory = SharedMemory.shared.note.utf8.count
        instructions = note.utf8.count - memory
        return note
    }

    func submitted(extra: Int) -> [EngineEvent] {
        // If the app exits before the provider acknowledges this turn, the
        // replacement still needs the sections that were in flight.
        if let update = pending, let thread = update.thread, Told.stored(thread) == update.sent {
            Told.store(thread, update.retry)
        }
        defer { instructions = 0; memory = 0 }
        return [.submitted, .contextBytes(instructions: instructions, memory: memory, extra: extra)]
    }


    /// The tool starts: a new chat reads today's instructions; a reopened one keeps those it began with.
    func opening(new: Bool) {
        unnamed = new ? atStart : nil
        pending = nil
    }
    func named(_ thread: String?, was: String?) {
        guard let thread, thread != was, let marks = unnamed else { return }
        Told.store(thread, marks)
        unnamed = nil
        pending?.thread = thread
    }
    /// What to put with the next message, if anything.
    func news(for thread: String?) -> String? {
        let stored = thread.flatMap(Told.stored)
        let previous = stored ?? unnamed
        let marks = Told.now(app: app)
        let out = Told.news(since: previous, current: marks, app: app)
        pending = nil
        if out != nil {
            // No valid fingerprint is empty. A blank forces a replacement even
            // if the user undoes an edit while delivery is uncertain.
            let retry = marks.enumerated().map { i, mark in
                previous?.count == marks.count && previous?[i] == mark ? mark : ""
            }
            pending = (thread, marks, retry)
        }
        unnamed = thread == nil ? marks : nil
        if let thread, stored != marks { Told.store(thread, marks) }
        return out
    }

    func confirm() {
        defer { pending = nil }
        if let update = pending, let thread = update.thread, Told.stored(thread) == update.retry {
            Told.store(thread, update.sent)
        }
    }

    /// An interrupted turn may have read none or all of the update. Force just
    /// the changed sections to be replaced, even if a change was later undone.
    func invalidate() {
        guard let update = pending else { return }
        pending = nil
        if let thread = update.thread {
            if Told.stored(thread) == update.sent { Told.store(thread, update.retry) }
        } else {
            unnamed = update.retry
        }
    }
    /// Going back to an earlier reply may drop what was said since, so it's said again.
    func rewound(_ thread: String?) { compacted(thread, rewrites: false) }
    /// Compacting writes the instructions afresh from how the tool was started (Claude Code, Codex), or keeps the
    /// chat's first ones (Grok): what came with messages since may have been summarised away.
    func compacted(_ thread: String?, rewrites: Bool) {
        pending = nil
        let marks = rewrites ? atStart : nil
        unnamed = thread == nil ? marks : nil
        if let thread { Told.store(thread, marks) }
    }
}

/// Read complete JSON lines in pipe order. EOF follows the last usage record even
/// when Foundation reports process termination before the last readability callback.
final class ProviderOutput: @unchecked Sendable {
    private let queue = DispatchQueue(label: "meldryn.provider.output")
    private var pending = Data()
    private var ended = false

    func follow(_ pipe: Pipe, process: Process, receive: @escaping ([[String: Any]], Bool) -> Void) {
        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { [self] file in
            let chunk = file.availableData
            if chunk.isEmpty { file.readabilityHandler = nil }
            queue.async { self.drain(chunk, receive: receive) }
        }
        // A child may have inherited the writer. Don't wait indefinitely for that child.
        process.terminationHandler = { [self] _ in
            queue.asyncAfter(deadline: .now() + 1) {
                guard !self.ended else { return }
                handle.readabilityHandler = nil
                self.drain(Data(), receive: receive)
            }
        }
    }

    private func drain(_ data: Data, receive: ([[String: Any]], Bool) -> Void) {
        guard !ended else { return }
        ended = data.isEmpty
        pending.append(data)
        if ended && !pending.isEmpty { pending.append(0x0A) }
        var rows: [[String: Any]] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            if let row = try? JSONSerialization.jsonObject(with: pending[..<nl]) as? [String: Any] { rows.append(row) }
            pending.removeSubrange(pending.startIndex...nl)
        }
        if ended || !rows.isEmpty { receive(rows, ended) }
    }
}
