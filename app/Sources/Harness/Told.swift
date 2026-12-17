import Foundation

/// What each chat's model has already been told of the app's instructions, yours, and shared memory.
/// Claude Code and Codex write their instructions down once, when a chat starts, and reuse them word for word
/// (which keeps the chat cheap to carry on). So anything that changes later has to go along with a message, or a
/// chat that's already going would never hear of a new fact, or would go on believing one you deleted.
enum Told {
    /// One mark per part: the app's note, your own instructions, the saved facts.
    typealias Marks = [String]

    private static func mark(_ s: String) -> String { String(s.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }, radix: 36) }
    private static var app: String { ClaudeEngine.displayNote + "\n\n" + ClaudeEngine.scheduleNote }
    private static var mine: String { UserProfile.instructions() }

    // Count lets us check a prefix after an import. Lengths keep multiline facts distinct.
    private static func memoryMark(_ facts: ArraySlice<Fact>) -> String {
        let digest = mark(facts.map { "\($0.text.utf8.count):\($0.text)" }.joined())
        return "\(facts.count):\(digest)"
    }

    static func now() -> Marks { [mark(app), mark(mine), memoryMark(SharedMemory.shared.facts[...])] }

    private static var all: [String: Marks] {
        get { UserDefaults.standard.dictionary(forKey: "told") as? [String: Marks] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "told") }
    }
    static func stored(_ thread: String) -> Marks? { all[thread] }
    static func store(_ thread: String, _ m: Marks?) { if all[thread] != m { all[thread] = m } }
    static func isCurrent(_ thread: String?) -> Bool { thread.flatMap(stored) == now() }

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
    static func news(since was: Marks?) -> String? {
        let now = now()
        guard was != now else { return nil }
        let was = was?.count == now.count ? was : nil
        var parts: [String] = []
        if was?[0] != now[0] { parts.append("The app's instructions. These replace what you were told about the chat window before:\n" + app) }
        if was?[1] != now[1], !(was == nil && mine.isEmpty) {
            parts.append(mine.isEmpty ? "The user removed their own instructions for every chat, so the earlier ones no longer hold."
                         : "The user's own instructions, for every chat. These replace any earlier ones:\n" + mine)
        }
        if was?[2] != now[2], let update = memoryUpdate(since: was?[2]) { parts.append(update) }
        return parts.isEmpty ? nil : "<system-reminder>Changed since this chat began. No need to mention it.\n\n" + parts.joined(separator: "\n\n") + "</system-reminder>"
    }
}

/// Keeps one engine's chat up to date (see Told).
final class Briefing {
    private var last: Told.Marks?      // what the open thread has been told, until its id is known
    private(set) var atStart = Told.now()

    /// The tool starts: a new chat reads today's instructions; a reopened one keeps those it began with.
    func opening(new: Bool) { atStart = Told.now(); last = new ? atStart : nil }
    func named(_ thread: String?, was: String?) { if let thread, thread != was, let last { Told.store(thread, last) } }
    /// What to put with the next message, if anything.
    func news(for thread: String?) -> String? {
        let out = Told.news(since: thread.flatMap(Told.stored) ?? last)
        last = Told.now()
        if let thread { Told.store(thread, last) }
        return out
    }
    /// Going back to an earlier reply may drop what was said since, so it's said again.
    func rewound(_ thread: String?) { if let thread { Told.store(thread, nil) }; last = nil }
    /// Compacting writes the instructions afresh from how the tool was started (Claude Code), or keeps the chat's
    /// first ones (Codex, Grok): what came with messages since may have been summarised away.
    func compacted(_ thread: String?, rewrites: Bool) { if let thread { Told.store(thread, rewrites ? atStart : nil) }; last = rewrites ? atStart : nil }
}
