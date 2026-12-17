import Foundation

/// How one reply went, in numbers: what took the time and what it read. Kept on this Mac only
/// (Diagnostics/replies.jsonl), with no words from the chat, no names, folders or accounts in it.
struct Reading: Codable, Equatable {
    var at = Date()
    var provider = "", model = "", effort = "", role: String?
    var ready: Bool            // the tool was already up
    var prep: Double           // Meldryn's own part: from sending to handing it to the tool (saving your files first)
    var first: Double?         // from sending to the first sign of work: thinking, a step or a word
    var text: Double?          // from sending to the first word of the reply
    var total: Double
    var tools: Double          // of that, with a step running
    var steps: Int
    var read: Int?, cached: Int?, made: Int?, written: Int?, thought: Int?
    var handoff: Int?          // about how many tokens of chat went along for a model that hadn't seen it
    var outcome: String        // done, stopped, or the kind of trouble
}

/// Times a reply from when you send it to when it's done.
final class Meter {
    var lastPage: Browser.PageSnapshot?   // transient per turn, never part of Reading
    let start = Date(), ready: Bool
    var handed: Date?, first: Date?, text: Date?
    private var running: Set<String> = [], since: Date?, tools = 0.0   // time with at least one step running
    init(ready: Bool) { self.ready = ready }

    func saw(_ events: [EngineEvent]) {
        for e in events {
            switch e {
            case let .step(s) where !s.done:
                first = first ?? Date()
                if running.isEmpty { since = Date() }
                running.insert(s.id)
            case let .stepResult(id, _, _, _): ended(id)
            case .text: first = first ?? Date(); text = text ?? Date()
            case .thinking, .step, .textBlock, .blockStarted: first = first ?? Date()
            default: break
            }
        }
    }

    private func ended(_ id: String) {
        guard running.remove(id) != nil, running.isEmpty, let from = since else { return }
        tools += Date().timeIntervalSince(from); since = nil
    }

    func reading(_ s: Session, _ m: ChatMessage?, outcome: String) -> Reading {
        func since(_ d: Date?) -> Double? { d.map { ($0.timeIntervalSince(start) * 1000).rounded() / 1000 } }
        let steps = m?.steps ?? []
        let t = m?.tokens
        return Reading(provider: s.provider.rawValue, model: s.model, effort: s.effort, role: m?.role, ready: ready,
                       prep: since(handed) ?? 0, first: since(first), text: since(text), total: since(Date()) ?? 0,
                       tools: ((tools + (self.since.map { Date().timeIntervalSince($0) } ?? 0)) * 1000).rounded() / 1000, steps: steps.count,
                       read: t?.read, cached: t?.reportedCache, made: t?.made, written: t?.written, thought: t?.thought,
                       handoff: m?.handoff?.tokens, outcome: outcome)
    }
}

enum Readings {
    static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Harness/Diagnostics/replies.jsonl")
    private static let queue = DispatchQueue(label: "readings", qos: .utility)
    static let keep = 5000

    static func add(_ r: Reading) {
        queue.async {
            let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .sortedKeys
            guard var line = try? e.encode(r) else { return }
            line.append(0x0A)
            let fm = FileManager.default
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: file) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: line)
            } else { try? line.write(to: file, options: .atomic) }
            // Past 2 MB, the oldest go.
            if let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int, size > 2_000_000, let all = try? String(contentsOf: file, encoding: .utf8) {
                try? (all.split(separator: "\n").suffix(keep).joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
            }
        }
    }
    static func flush() { queue.sync {} }
}
