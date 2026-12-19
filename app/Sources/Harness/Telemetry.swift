import Foundation

/// This is the entire product analytics vocabulary. No free-form model names,
/// account fields, session identifiers, error messages or text from tools.
struct UsageLedger: Codable {
    struct Dimensions: Codable, Equatable {
        var provider: Provider
        var model, effort, role, outcome: String
        var members: [Provider]
        var retry: Bool

        static let models = Set(["opus", "fable", "sonnet", "haiku", "gpt-6.3-astra", "gpt-6.2-sol",
                                 "gpt-6.1-terra", "gpt-6-luna", "grok-4.7", "grok-4.7-build-fast", "grok-4.6", "grok-4.5"])
        static let efforts = Set(["minimal","low","medium","high","xhigh","max"])
        static let outcomes = Set(["done","stopped","failed","empty","signIn","network","busy","model","long",
                                   "declined","missing","crashed","closed","access","limit","other"])
        init?(_ r: Reading, members: [Provider]) {
            guard let p = Provider(rawValue: r.provider) else { return nil }
            provider = p
            model = Self.models.contains(r.model) ? r.model : "other"
            effort = Self.efforts.contains(r.effort) ? r.effort : "other"
            role = Member.Role.allCases.first { $0.name == r.role }?.rawValue ?? (r.role == "Asked once" ? "guest" : "solo")
            outcome = Self.outcomes.contains(r.outcome) ? r.outcome : "other"
            retry = r.retry == true
            self.members = members.sorted { $0.rawValue < $1.rawValue }
        }
    }
    struct Counts: Codable {
        var replies = 0, timed = 0, firstMS = 0, totalMS = 0
        var input = 0, output = 0, cached = 0, uncached = 0, reported = 0, cacheReported = 0, partial = 0

        mutating func add(_ use: TokenUse?, _ sign: Int) {
            guard let use else { return }
            if use.partial == true { partial += sign }
            reported += sign
            input += sign * min(1_000_000_000, max(0, use.read))
            output += sign * min(1_000_000_000, max(0, use.written))
            if let c = use.reportedCache, use.read <= 1_000_000_000 {
                cacheReported += sign
                cached += sign * c
                uncached += sign * (use.read - c)
            }
        }
    }

    struct Row: Codable {
        var id = UUID()
        let date: Date
        let version: String
        var action: UsageEvent?
        var providers: [Provider] = []
        var dimensions: Dimensions?
        var count = 1
        var counts = Counts()
        var event: PostHogEndpoint.Event {
            // Codable restoration bypasses the capture-time allowlist. Check
            // every stored string again where it crosses the network boundary.
            let valid = version.range(of: #"\A[0-9]{1,4}(\.[0-9]{1,4}){1,3}\z"#, options: .regularExpression) != nil
            var p: [String: Any] = ["app_version": valid ? version : "source", "count": count]
            let mix = dimensions?.members ?? providers
            if !mix.isEmpty {
                p["team"] = mix.count > 1
                p["providers"] = Set(mix.map(\.rawValue)).sorted().joined(separator: "+")
            }
            if let d = dimensions {
                let c = counts
                p["provider"] = d.provider.rawValue
                p["model"] = Dimensions.models.contains(d.model) ? d.model : "other"
                p["effort"] = Dimensions.efforts.contains(d.effort) ? d.effort : "other"
                p["role"] = Member.Role(rawValue: d.role)?.rawValue ?? (d.role == "guest" ? "guest" : "solo")
                p["outcome"] = Dimensions.outcomes.contains(d.outcome) ? d.outcome : "other"
                p["retry"] = d.retry
                p["count"] = c.replies
                p["timed"] = c.timed
                p["first_ms"] = c.firstMS
                p["total_ms"] = c.totalMS
                p["input"] = c.input
                p["output"] = c.output
                p["cached"] = c.cached
                p["uncached"] = c.uncached
                p["reported"] = c.reported
                p["cache_reported"] = c.cacheReported
                p["partial"] = c.partial
            }
            return .init(name: action?.rawValue ?? "reply_summary", id: id, at: date, properties: p)
        }
    }

    struct Receipt: Codable {
        let localID: UUID
        let dimensions: Dimensions
        let version: String
        let at: Date
        var use: TokenUse?
    }
    var installation = UUID()
    var since = Date()
    var lastActive: Date?
    var lastVersion: String?
    var milestones: Set<UsageEvent> = []
    var connected: Set<Provider> = []
    var pending: [Row] = []
    var receipts: [Receipt] = []
    // A batch's keys and values are immutable once a request might have reached the server.
    var sending: [Row] = []
    var requestID = UUID()
    var created = Date()
    var attempt = 0
    var retryAt: Date?

    private func sameDay(_ a: Date, _ b: Date) -> Bool {
        floor(a.timeIntervalSince1970 / 86400) == floor(b.timeIntervalSince1970 / 86400)
    }
    mutating func record(_ event: UsageEvent, providers: [Provider] = [], now: Date = Date(), version: String = BuildInfo.version) {
        if event == .messageSubmitted { record(.activeDay, now: now, version: version) }
        if event == .activeDay {
            if let lastActive, sameDay(lastActive, now) { return }
            lastActive = now
        } else if event == .versionAdopted {
            guard lastVersion != version else { return }
            lastVersion = version
        } else if event == .providerConnected {
            guard let provider = providers.first, connected.insert(provider).inserted else { return }
        } else if [.firstSeen, .firstSuccess, .setupStarted, .setupCompleted].contains(event) {
            guard milestones.insert(event).inserted else { return }
        }
        let list = providers.sorted { $0.rawValue < $1.rawValue }
        if let i = pending.lastIndex(where: { $0.action == event && $0.providers == list && $0.version == version && sameDay(now, $0.date) }) {
            pending[i].count += 1
        } else {
            pending.append(Row(date: now, version: version, action: event, providers: list))
        }
    }

    mutating func reply(_ r: Reading, members: [Provider], version: String = BuildInfo.version) {
        guard r.at >= since, let id = r.reply, !receipts.contains(where: { $0.localID == id }),
              let d = Dimensions(r, members: members) else { return }
        let use: TokenUse?
        if let read = r.read, let written = r.written {
            use = TokenUse(read: read, cached: r.cached, written: written, partial: r.partial)
        } else { use = nil }
        if d.outcome == "done" { record(.firstSuccess, now: r.at, version: version) }
        let i = index(d, version: version, date: r.at)
        pending[i].counts.replies += 1
        func ms(_ seconds: Double) -> Int { seconds.isFinite ? Int((min(86400, max(0, seconds)) * 1000).rounded()) : 0 }
        pending[i].counts.totalMS += ms(r.total)
        if let first = r.text, first.isFinite, first >= 0 {
            pending[i].counts.timed += 1
            pending[i].counts.firstMS += ms(first)
        }
        pending[i].counts.add(use, 1)
        receipts.append(Receipt(localID: id, dimensions: d, version: version, at: r.at, use: use))
        if receipts.count > 128 { receipts.removeFirst() }
    }

    mutating func correct(_ id: UUID, _ use: TokenUse) {
        guard let n = receipts.lastIndex(where: { $0.localID == id }), receipts[n].use != use else { return }
        let prior = receipts[n]
        let i = index(prior.dimensions, version: prior.version, date: prior.at)
        pending[i].counts.add(prior.use, -1)
        pending[i].counts.add(use, 1)
        receipts[n].use = use
    }

    private mutating func index(_ d: Dimensions, version: String, date: Date) -> Int {
        if let i = pending.lastIndex(where: { $0.dimensions == d && $0.version == version && sameDay(date, $0.date) }) { return i }
        pending.append(Row(date: date, version: version, dimensions: d))
        return pending.count - 1
    }

    mutating func batch() -> [PostHogEndpoint.Event] {
        // A previous process may have exited during its final attempt.
        if !(0..<PostHogEndpoint.maxAttempts).contains(attempt) { sending.removeAll() }
        if sending.isEmpty {
            guard !pending.isEmpty else { return [] }
            sending = Array(pending.prefix(40))
            pending.removeFirst(sending.count)
            requestID = UUID()
            created = Date()
            attempt = 0
        }
        attempt += 1
        return sending.map(\.event)
    }

    mutating func finish(_ delivery: PostHogEndpoint.Delivery, now: Date = Date()) {
        sending.removeAll { !delivery.retry.contains($0.id) }
        retryAt = sending.isEmpty ? nil : PostHogEndpoint.nextAttempt(after: attempt, retryAfter: delivery.retryAfter, now: now)
        if attempt >= PostHogEndpoint.maxAttempts { sending.removeAll() }
    }

    private static let storage = "usageSummaryV1"
    static func restore(enabled: Bool, reset: Bool, defaults: UserDefaults = .standard) -> UsageLedger? {
        if reset || !enabled { defaults.removeObject(forKey: storage) }
        guard enabled else { return nil }
        return defaults.data(forKey: storage).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    mutating func save(defaults: UserDefaults = .standard) {
        let excess = pending.count - 256
        if excess > 0 { pending.removeFirst(excess) }
        if let bytes = try? JSONEncoder().encode(self) { defaults.set(bytes, forKey: Self.storage) }
    }
}

/// Mutations, opt-out and queue snapshots are serialized. No blocking HTTP
/// work on the main thread. Only already-sanitized summaries are enqueued.
enum Telemetry {
    private static let queue = DispatchQueue(label: "meldryn.usage", qos: .utility)
    private static var ledger: UsageLedger?
    private static var uploading: Task<Void, Never>?
    private static var timer: DispatchWorkItem?
    private static var generation = UUID()

    static func configure(enabled: Bool, reset: Bool = false) {
        queue.sync {
            generation = UUID()
            uploading?.cancel()
            uploading = nil
            timer?.cancel()
            timer = nil
            ledger = UsageLedger.restore(enabled: enabled, reset: reset)
            guard enabled, PostHogEndpoint.current != nil, !CommandLine.arguments.contains("--wake") else { ledger = nil; return }
            ledger?.record(.firstSeen)
            ledger?.record(.versionAdopted)
            ledger?.save()
            schedule(15)
        }
    }
    static func record(_ event: UsageEvent, providers: [Provider] = []) {
        change { $0.record(event, providers: providers) }
    }
    static func reply(_ r: Reading, members: [Provider]) { change { $0.reply(r, members: members) } }
    static func correct(_ id: UUID, use: TokenUse) { change { $0.correct(id, use) } }

    private static func change(_ apply: @escaping (inout UsageLedger) -> Void) {
        queue.async {
            guard ledger != nil else { return }
            apply(&ledger!)
            ledger?.save()
            schedule(120)
        }
    }
    static func flush() { queue.sync { ledger?.save() } }
    private static func schedule(_ seconds: Double) {
        guard timer == nil, uploading == nil, let l = ledger, !l.pending.isEmpty || !l.sending.isEmpty else { return }
        let item = DispatchWorkItem {
            timer = nil
            dispatch()
        }
        timer = item
        queue.asyncAfter(deadline: .now() + max(seconds, l.retryAt?.timeIntervalSinceNow ?? 0), execute: item)
    }
    private static func dispatch() {
        guard let endpoint = PostHogEndpoint.current, uploading == nil,
              var state = ledger, !state.pending.isEmpty || !state.sending.isEmpty else { return }
        let events = state.batch()
        ledger = state
        ledger?.save()
        guard !events.isEmpty else { return }
        let generationAtStart = generation
        uploading = Task {
            let result: PostHogEndpoint.Delivery
            do {
                result = try await endpoint.post(events, distinctID: state.installation, requestID: state.requestID,
                                                 attempt: state.attempt, created: state.created)
            } catch PostHogEndpoint.DeliveryError.rejected {
                result = .init()
            } catch {
                let after: Date?
                if case PostHogEndpoint.DeliveryError.deferred(let date) = error { after = date } else { after = nil }
                result = .init(retry: Set(events.map(\.id)), retryAfter: after)
            }
            guard !Task.isCancelled else { return }
            queue.async {
                guard generationAtStart == generation else { return }
                uploading = nil
                ledger?.finish(result)
                ledger?.save()
                schedule(ledger?.sending.isEmpty == true ? 120 : 0)
            }
        }
    }
}
