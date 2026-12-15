import AppKit

/// Your plan's limits, read straight from each model's own tool, without sending a message:
/// Claude Code's get_usage, Codex's account/rateLimits/read, Grok's billing. A reply's own
/// limit updates still come in between reads.
enum Limits {
    /// Starts the tool, writes the lines, and reads its answers until `pick` finds the usage (or 25s pass).
    private static func ask(_ exe: URL?, _ args: [String], _ lines: [String], pick: @escaping ([String: Any], (String) -> Void) -> Usage?,
                            _ done: @escaping (Usage) -> Void) {
        guard let exe else { return }
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = exe
            p.arguments = args
            p.currentDirectoryURL = FileManager.default.temporaryDirectory
            let inPipe = Pipe(), outPipe = Pipe()
            p.standardInput = inPipe; p.standardOutput = outPipe; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            defer { p.terminate() }
            let w = inPipe.fileHandleForWriting
            let write: (String) -> Void = { line in _ = try? w.write(contentsOf: Data((line + "\n").utf8)) }
            lines.forEach(write)
            let kill = DispatchWorkItem { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: kill)
            var buf = Data()
            let r = outPipe.fileHandleForReading
            while true {
                let chunk = r.availableData
                if chunk.isEmpty { return }
                buf.append(chunk)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf[buf.startIndex..<nl]
                    buf.removeSubrange(buf.startIndex...nl)
                    guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                    if let u = pick(d, write) {
                        kill.cancel()
                        DispatchQueue.main.async { done(u) }
                        return
                    }
                }
            }
        }
    }

    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static func date(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        return iso.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    /// Claude Code: one get_usage request; no message, no MCP connections started.
    static func claude(_ done: @escaping (Usage) -> Void) {
        ask(ClaudeEngine.executable, ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--strict-mcp-config"],
            [#"{"type":"control_request","request_id":"i","request":{"subtype":"initialize"}}"#,
             #"{"type":"control_request","request_id":"u","request":{"subtype":"get_usage"}}"#],
            pick: { d, _ in
                guard d["type"] as? String == "control_response", let resp = d["response"] as? [String: Any],
                      resp["request_id"] as? String == "u", let body = resp["response"] as? [String: Any],
                      let rl = body["rate_limits"] as? [String: Any] else { return nil }
                let five = rl["five_hour"] as? [String: Any], week = rl["seven_day"] as? [String: Any]
                func pct(_ w: [String: Any]?) -> Double? { ((w?["utilization_precise"] ?? w?["utilization"]) as? Double).map { $0 / 100 } }
                return Usage(fiveHour: pct(five), weekly: pct(week), fiveHourResets: date(five?["resets_at"]), weeklyResets: date(week?["resets_at"]))
            }, done)
    }

    /// Codex: account/rateLimits/read, the numbers the Codex app shows.
    static func gpt(_ done: @escaping (Usage) -> Void) {
        ask(CodexEngine.executable, ["app-server"],
            [#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"harness","version":"0.1"}}}"#,
             #"{"method":"initialized"}"#, #"{"id":2,"method":"account/rateLimits/read","params":{}}"#],
            pick: { d, _ in
                guard d["id"] as? Int == 2 else { return nil }
                for case let .usage(u) in CodexEngine.limitEvents(d["result"] as? [String: Any] ?? [:]) { return u }
                return Usage()
            }, done)
    }

    /// Grok Build: its billing call, the share of this period's credits used. Grok has one weekly allowance.
    static func grok(_ done: @escaping (Usage) -> Void) {
        ask(GrokEngine.executable, ["agent", "stdio"],
            [#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}"#,
             #"{"jsonrpc":"2.0","id":2,"method":"_x.ai/billing","params":{}}"#],
            pick: { d, _ in
                guard d["id"] as? Int == 2 else { return nil }
                let c = (d["result"] as? [String: Any])?["config"] as? [String: Any]
                guard let used = c?["creditUsagePercent"] as? Double else { return Usage() }
                let end = (c?["currentPeriod"] as? [String: Any])?["end"] ?? c?["billingPeriodEnd"]
                return Usage(fiveHour: nil, weekly: used / 100, fiveHourResets: nil, weeklyResets: date(end))
            }, done)
    }
}
