import Foundation

/// Only the saved chat needs native identities. Diagnostics use a random per-reply ID.
struct TurnReceipt: Codable, Equatable {
    var id = UUID()
    var tools: Int?
    var handoffEstimate: Int?
    var provider: String?
    var thread: String?
    var turn: String?
    var retry = false
    var instructionsBytes: Int?
    var memoryBytes: Int?
    var extraBytes: Int?
    var teamBytes: Int?
    var handoffBytes: Int?
    var retainedMessages: Int?, reusedInstructionBytes: Int?, duplicateBytes: Int?
    var retrievedBytes: Int?, retrievalCalls: Int?, recoveryBytes: Int?
}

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
    var reply: UUID?
    var build: String?
    var partial: Bool?
    var retry: Bool?
    var instructionsBytes: Int?, memoryBytes: Int?, extraBytes: Int?, teamBytes: Int?, handoffBytes: Int?
    var retainedMessages: Int?, reusedInstructionBytes: Int?, duplicateBytes: Int?
    var retrievedBytes: Int?, retrievalCalls: Int?, recoveryBytes: Int?
    var connectorsDeferred: Bool?, catalogStable: Bool?
    var connectedServers: Int?, pendingServers: Int?, availableTools: Int?
    // Durations in seconds. Provider times include the local CLI and transport.
    var startup: Double?, submission: Double?, timeToText: Double?, streaming: Double?, completion: Double?
    var handoffPrep: Double?, resumeGap: Double?
    var outcome: String        // done, stopped, or the kind of trouble
    var providers: [Provider]? = nil
}

/// Times a reply from when you send it to when it's done.
final class Meter {
    var lastPage: Browser.PageSnapshot?   // transient per turn, never part of Reading
    let start = Date(), ready: Bool
    var receipt = TurnReceipt()
    let evidence = TeamEvidence()
    var teamPolicy: Data?
    var recoveryPolicy: String?
    var compacted = false
    var pendingOutputs: [UUID] = []
    private var connectorsDeferred: Bool?, catalogStable: Bool?
    private var connectedServers: Int?, pendingServers: Int?, availableTools: Int?
    var dispatch: Date?, submitted: Date?, connected: Date?, ended: Date?
    var handoffPrep: Double?, resumeGap: Double?
    var handed: Date?, first: Date?, text: Date?
    private var running: Set<String> = [], since: Date?, tools = 0.0   // time with at least one step running
    init(ready: Bool) { self.ready = ready }

    func saw(_ events: [EngineEvent]) {
        for e in events {
            switch e {
            case .started where submitted == nil: connected = connected ?? Date()
            case .submitted: submitted = submitted ?? Date()
            case let .connectorStartup(deferred, stable):
                connectorsDeferred = deferred
                catalogStable = stable
            case let .setup(info):
                connectedServers = info.connections.filter { $0.status == "connected" }.count
                pendingServers = info.connections.filter { $0.status == "pending" }.count
                availableTools = info.toolCount
            case let .contextBytes(instructions, memory, extra):
                receipt.instructionsBytes = (receipt.instructionsBytes ?? 0) + instructions
                receipt.memoryBytes = (receipt.memoryBytes ?? 0) + memory
                receipt.extraBytes = (receipt.extraBytes ?? 0) + extra
            case let .usageIdentity(thread, turn):
                receipt.thread = thread
                receipt.turn = turn
            case .turnDone, .exited: ended = ended ?? Date()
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

    func reading(_ s: Session, _ m: ChatMessage?, outcome: String, model: String? = nil, effort: String? = nil) -> Reading {
        func duration(_ from: Date?, _ to: Date?) -> Double? {
            guard let from, let to, to >= from else { return nil }
            return to.timeIntervalSince(from)
        }
        func since(_ d: Date?) -> Double? { d.map { ($0.timeIntervalSince(start) * 1000).rounded() / 1000 } }
        let steps = m?.steps ?? []
        let t = m?.tokens
        let id = model ?? s.model
        return Reading(provider: Provider.of(id).rawValue, model: id, effort: effort ?? s.effort, role: m?.role, ready: ready,
                       prep: since(handed) ?? 0, first: since(first), text: since(text), total: since(Date()) ?? 0,
                       tools: ((tools + (self.since.map { Date().timeIntervalSince($0) } ?? 0)) * 1000).rounded() / 1000, steps: steps.count,
                       read: t?.read, cached: t?.reportedCache, made: t?.made, written: t?.written, thought: t?.thought,
                       handoff: m?.handoff?.tokens, reply: receipt.id,
                       build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                       partial: t?.partial, retry: receipt.retry,
                       instructionsBytes: receipt.instructionsBytes, memoryBytes: receipt.memoryBytes,
                       extraBytes: receipt.extraBytes, teamBytes: receipt.teamBytes, handoffBytes: receipt.handoffBytes,
                       retainedMessages: receipt.retainedMessages, reusedInstructionBytes: receipt.reusedInstructionBytes,
                       duplicateBytes: receipt.duplicateBytes, retrievedBytes: receipt.retrievedBytes,
                       retrievalCalls: receipt.retrievalCalls, recoveryBytes: receipt.recoveryBytes,
                       connectorsDeferred: connectorsDeferred, catalogStable: catalogStable,
                       connectedServers: connectedServers, pendingServers: pendingServers, availableTools: availableTools,
                       startup: duration(dispatch, connected), submission: duration(connected ?? dispatch, submitted),
                       timeToText: duration(submitted, text), streaming: duration(text, ended), completion: duration(ended, Date()),
                       handoffPrep: handoffPrep, resumeGap: resumeGap, outcome: outcome,
                       providers: s.members.isEmpty ? [Provider.of(id)] : s.members.map(\.provider))
    }
}

enum Readings {
    static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Harness/Diagnostics/replies.jsonl")
    private static let queue = DispatchQueue(label: "readings", qos: .utility)
    static let keep = 5000

    static func add(_ r: Reading) {
        Telemetry.reply(r, members: r.providers ?? [])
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
    /// Corrections replace the original numeric row, never append another charged reply.
    static func correct(_ id: UUID, use: TokenUse) {
        Telemetry.correct(id, use: use)
        queue.async {
            guard let data = try? Data(contentsOf: file) else { return }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = .sortedKeys
            var lines = data.split(separator: 10).map { Data($0) }
            let needle = Data(id.uuidString.utf8)
            guard let i = lines.lastIndex(where: { $0.range(of: needle) != nil }),
                  var r = try? decoder.decode(Reading.self, from: lines[i]), r.reply == id else { return }
            r.read = use.read; r.cached = use.reportedCache; r.made = use.made
            r.written = use.written; r.thought = use.thought; r.partial = use.partial
            guard let updated = try? encoder.encode(r) else { return }
            lines[i] = updated
            var output = Data()
            for line in lines { output.append(line); output.append(10) }
            try? output.write(to: file, options: .atomic)
        }
    }

    static func flush() { queue.sync {} }
}
