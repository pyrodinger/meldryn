import Foundation

/// The app server reports a per-call breakdown alongside a running thread total.
/// The running total identifies a call, including when two calls have equal costs.
/// Never carry a running total from one provider thread to another.
struct CodexUsage {
    private struct Turn {
        var spent: TokenUse?
        var seen = Set<String>()
        var completed = false
        var partial = false
    }
    private var turns = [String: Turn]()
    private var cumulative: TokenUse?
    private var highWater: Int?
    private var counters = Set<Int>()
    private var fresh = false

    mutating func opened(new: Bool) {
        self = CodexUsage()
        fresh = new
    }

    func completed(_ id: String) -> Bool { turns[id]?.completed == true }

    mutating func finish(_ id: String, thread: String, partial: Bool = false) -> [EngineEvent] {
        guard !completed(id) else { return [] }
        let partial = partial || turns[id]?.partial == true
        turns[id, default: Turn()].completed = true
        turns[id]?.partial = partial
        var events: [EngineEvent] = [.usageIdentity(thread: thread, turn: id)]
        if var use = turns[id]?.spent {
            if partial { use.partial = true }
            events.append(.turnTokens(use))
        }
        return events
    }

    mutating func receive(_ p: [String: Any], thread: String, active: String?) -> [EngineEvent] {
        guard let id = p["turnId"] as? String ?? active,
              let usage = p["tokenUsage"] as? [String: Any] else { return [] }
        let last = usage["last"] as? [String: Any]
        let total = usage["total"] as? [String: Any]
        let snapshot = total.flatMap(Self.breakdown)
        let counter = total?["totalTokens"] as? Int ?? snapshot?.total
        let identity = p["usageId"] ?? usage["usageId"] ?? p["responseId"] ?? p["eventId"]
        let explicit = identity as? String ?? (identity as? Int).map(String.init)
        var call = last.flatMap(Self.breakdown) ?? Self.breakdown(usage)
        // Compacting reports the new context size with no input or output, and leaves the running
        // total alone. Its own model call is never reported, so the turn is a lower bound.
        if call?.total == 0, let size = last?["totalTokens"] as? Int, size > 0 {
            turns[id, default: Turn()].partial = true
            return id == active ? [.context(used: size, window: usage["modelContextWindow"] as? Int)] : []
        }
        if let n = counter {
            // A resumed thread can replay its previous usage on opening the next turn.
            if counters.contains(n) {
                // A genuine zero-token turn does not advance the cumulative counter.
                // A replay without a call breakdown doesn't establish zero usage.
                guard turns[id]?.spent == nil, call?.total == 0 else { return [] }
            }
            if let snapshot, call == nil {
                if let previous = cumulative, n > (highWater ?? -1) {
                    call = Self.delta(snapshot, previous)
                } else if fresh && highWater == nil {
                    call = snapshot
                }
            }
            if n > (highWater ?? -1) {
                highWater = n
                cumulative = snapshot
            }
        }
        guard let call else { return [] }
        if let explicit {
            guard turns[id, default: Turn()].seen.insert(explicit).inserted else { return [] }
        }
        if let counter { counters.insert(counter) }
        var spent = turns[id]?.spent.map { $0 + call } ?? call
        if turns[id]?.partial == true { spent.partial = true }
        turns[id, default: Turn()].spent = spent
        if completed(id) { return [.lateUsage(thread: thread, turn: id, use: spent)] }
        guard id == active else { return [] }
        return [.context(used: last?["totalTokens"] as? Int ?? call.total, window: usage["modelContextWindow"] as? Int)]
    }

    /// Codex exec uses snake case. Cache reads, writes and reasoning are subsets.
    static func breakdown(_ d: [String: Any]) -> TokenUse? {
        func field(_ camel: String, _ snake: String) -> Int? {
            (d[camel] ?? d[snake]) as? Int
        }
        guard let input = field("inputTokens", "input_tokens"),
              let output = field("outputTokens", "output_tokens"), input >= 0, output >= 0 else { return nil }
        return TokenUse(read: input, cached: field("cachedInputTokens", "cached_input_tokens"),
                        written: output, made: field("cacheWriteInputTokens", "cache_write_input_tokens"),
                        thought: field("reasoningOutputTokens", "reasoning_output_tokens"))
    }

    /// Codex 0.177.4 reports the lifetime total from exec resume. A missing
    /// baseline must not charge old thread history to this reply.
    static func execUse(_ total: TokenUse, resuming: String?, returned: String?, baseline: TokenUse?) -> TokenUse? {
        guard let resuming else { return total }
        guard returned == nil || returned == resuming, let baseline else { return nil }
        return delta(total, baseline)
    }

    /// Decode numeric event counters only. Scan backwards in overlapping chunks
    /// to avoid loading a conversation or decoding other record types.
    static func baseline(_ file: URL) -> TokenUse? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        var pos = end
        let marker = Data(#""payload":{"type":"token_count""#.utf8)
        while pos > 0 {
            let start = pos - min(pos, 65536)
            guard (try? handle.seek(toOffset: start)) != nil,
                  let bytes = try? handle.read(upToCount: Int(min(end - start, pos - start + 65536))) else { return nil }
            for line in bytes.split(separator: 10).reversed() where line.range(of: marker) != nil {
                guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      row["type"] as? String == "event_msg",
                      let event = row["payload"] as? [String: Any], event["type"] as? String == "token_count",
                      let info = event["info"] as? [String: Any],
                      let total = info["total_token_usage"] as? [String: Any] else { continue }
                if let use = breakdown(total) { return use }
            }
            pos = start
        }
        return nil
    }

    static func delta(_ now: TokenUse, _ prior: TokenUse) -> TokenUse? {
        guard now.read >= prior.read, now.written >= prior.written else { return nil }
        func diff(_ a: Int?, _ b: Int?) -> Int? {
            guard let a, let b, a >= b else { return nil }
            return a - b
        }
        return TokenUse(read: now.read - prior.read, cached: diff(now.reportedCache, prior.reportedCache),
                        written: now.written - prior.written, made: diff(now.made, prior.made),
                        thought: diff(now.thought, prior.thought))
    }
}
