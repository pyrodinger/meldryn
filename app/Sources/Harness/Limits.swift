import AppKit

/// What came back from asking a tool about its plan. Only `known` carries numbers: a limit that couldn't be
/// read is never shown as zero, or as used up.
enum LimitRead: Equatable {
    case known(Usage)
    case signedOut
    case missing              // the tool isn't installed
    case unavailable(String)  // it's there, but gave no answer: offline, busy, timed out
    case unreadable           // it answered, in a shape this version doesn't know

    var usage: Usage? { if case let .known(u) = self { u } else { nil } }
    /// In a few words, for where the numbers would be.
    var words: String {
        switch self {
        case let .known(u): u.fiveHour == nil && u.weekly == nil ? "Not reported" : ""
        case .signedOut: "Signed out"
        case .missing: "Not installed"
        case .unavailable: "Can’t check right now"
        case .unreadable: "Couldn’t read it"
        }
    }
    /// Nothing wrong with the app: the test can't run here.
    var blocked: String? {
        switch self {
        case .signedOut: "signed out here"
        case .missing: "tool not installed here"
        case let .unavailable(why): why
        case .known, .unreadable: nil
        }
    }
}

/// Your plan's limits, read straight from each model's own tool, without sending a message:
/// Claude Code's get_usage, Codex's account/rateLimits/read, Grok's billing. A reply's own
/// limit updates still come in between reads.
enum Limits {
    static let patience: TimeInterval = 25

    /// Why a tool said no, from its words.
    static func refusal(_ words: String) -> LimitRead {
        let w = words.lowercased()
        if w.contains("api key"), w.contains("limit") || w.contains("usage"),
           ["unavailable", "not available", "unsupported", "not supported"].contains(where: w.contains),
           !["invalid", "expired", "401", "unauthorized"].contains(where: w.contains) {
            return .unavailable("no plan usage for API keys")
        }
        if w.range(of: #"not (logged|signed) in|log ?in|sign ?in|unauthori[sz]ed|authenticat|\b401\b|credential|api key|token (has )?expired"#, options: .regularExpression) != nil { return .signedOut }
        return .unavailable(w.range(of: #"network|connect|dns|resolve|offline|timed? ?out|unreachable|fetch failed"#, options: .regularExpression) != nil
            ? "no connection to the service" : "the tool said: " + String(words.prefix(120)))
    }

    /// Starts the tool, writes the lines, and reads its answers until `pick` settles it. Always answers once.
    private static func ask(_ exe: URL?, _ args: [String], _ lines: [String], afterInitialize: String? = nil,
                            patience: TimeInterval, pick: @escaping ([String: Any]) -> LimitRead?,
                            _ done: @escaping (LimitRead) -> Void) {
        let tell: (LimitRead) -> Void = { r in DispatchQueue.main.async { done(r) } }
        guard let exe else { return tell(.missing) }
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = exe
            p.arguments = args
            p.currentDirectoryURL = FileManager.default.temporaryDirectory
            let inPipe = Pipe(), outPipe = Pipe()
            p.standardInput = inPipe; p.standardOutput = outPipe; p.standardError = FileHandle.nullDevice
            // A tool that quits before reading must not take the app with it.
            _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            guard (try? p.run()) != nil else { return tell(.unavailable("the tool didn’t start")) }
            defer { if p.isRunning { p.terminate() } }
            let w = inPipe.fileHandleForWriting
            func send(_ line: String) { try? w.write(contentsOf: Data((line + "\n").utf8)) }
            lines.forEach(send)
            var pending = afterInitialize
            let started = Date()
            let kill = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: kill)
            defer { kill.cancel() }
            var buf = Data()
            let r = outPipe.fileHandleForReading
            while true {
                let chunk = r.availableData
                if chunk.isEmpty {
                    return tell(.unavailable(Date().timeIntervalSince(started) >= patience - 0.5 ? "no answer within \(Int(patience)) seconds" : "the tool closed without answering"))
                }
                buf.append(chunk)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf[buf.startIndex..<nl]
                    buf.removeSubrange(buf.startIndex...nl)
                    guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                    if let request = pending {
                        guard d["id"] as? Int == 1, d["method"] == nil else { continue }
                        if let error = d["error"] { return tell(refusal(words(error))) }
                        guard d["result"] is [String: Any] else { return tell(.unreadable) }
                        pending = nil
                        send(request)
                        continue
                    }
                    if let got = pick(d) { return tell(got) }
                }
            }
        }
    }

    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static func date(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        return iso.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
    private static func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
    private static func words(_ error: Any?) -> String {
        (error as? String) ?? ((error as? [String: Any])?["message"] as? String) ?? "\(error ?? "no reason given")"
    }
    private static func settled(_ u: Usage) -> LimitRead {
        guard u.fiveHour != nil || u.weekly != nil else { return .unreadable }
        var u = u; u.at = Date()
        return .known(u)
    }

    // MARK: What each tool's answer means (nil: not the answer yet)

    static func readClaude(_ d: [String: Any]) -> LimitRead? {
        guard d["type"] as? String == "control_response", let resp = d["response"] as? [String: Any],
              resp["request_id"] as? String == "u" else { return nil }
        if resp["subtype"] as? String == "error" { return refusal(words(resp["error"])) }
        guard let body = resp["response"] as? [String: Any] else { return .unreadable }
        guard let rl = body["rate_limits"] as? [String: Any] else {
            // Signed out, or on an API key, Claude Code answers without limits and says which.
            if body["rate_limits_available"] as? Bool == false { return body["subscription_type"] is String ? .unavailable("Claude Code has no limits to give right now") : .signedOut }
            return body["rate_limits"] is NSNull ? .unavailable("Claude Code has no limits to give right now") : .unreadable
        }
        let five = rl["five_hour"] as? [String: Any], week = rl["seven_day"] as? [String: Any]
        func pct(_ w: [String: Any]?) -> Double? { (number(w?["utilization_precise"]) ?? number(w?["utilization"])).map { $0 / 100 } }
        return settled(Usage(fiveHour: pct(five), weekly: pct(week), fiveHourResets: date(five?["resets_at"]), weeklyResets: date(week?["resets_at"])))
    }

    static func readCodex(_ d: [String: Any]) -> LimitRead? {
        guard d["id"] as? Int == 2 else { return nil }
        if let e = d["error"] { return refusal(words(e)) }
        for case let .usage(u) in CodexEngine.limitEvents(d["result"] as? [String: Any] ?? [:]) { return settled(u) }
        return .unreadable
    }

    static func readGrok(_ d: [String: Any]) -> LimitRead? {
        guard d["id"] as? Int == 2 else { return nil }
        if let e = d["error"] { return refusal(words(e)) }
        let c = (d["result"] as? [String: Any])?["config"] as? [String: Any]
        let end = date((c?["currentPeriod"] as? [String: Any])?["end"] ?? c?["billingPeriodEnd"])
        // Right after a reset Grok leaves the percentage out: nothing used yet.
        guard let used = number(c?["creditUsagePercent"]) ?? (end.map { $0 > Date() } == true ? 0 : nil) else { return .unreadable }
        return settled(Usage(fiveHour: nil, weekly: used / 100, fiveHourResets: nil, weeklyResets: end))
    }

    // MARK: Asking

    /// Claude Code: one get_usage request; no message, no MCP connections started.
    static func claude(_ exe: URL? = ClaudeEngine.executable, patience: TimeInterval = patience, _ done: @escaping (LimitRead) -> Void) {
        ask(exe, ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--strict-mcp-config"],
            [#"{"type":"control_request","request_id":"i","request":{"subtype":"initialize"}}"#,
             #"{"type":"control_request","request_id":"u","request":{"subtype":"get_usage"}}"#], patience: patience, pick: readClaude, done)
    }

    /// Codex: account/rateLimits/read, the numbers the Codex app shows.
    static func gpt(_ exe: URL? = CodexEngine.executable, patience: TimeInterval = patience, _ done: @escaping (LimitRead) -> Void) {
        ask(exe, ["app-server"],
            [#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"harness","version":"0.1"}}}"#,
             #"{"method":"initialized"}"#, #"{"id":2,"method":"account/rateLimits/read","params":{}}"#], patience: patience, pick: readCodex, done)
    }

    /// Grok Build: its billing call, the share of this period's credits used. Grok has one weekly allowance.
    static func grok(_ exe: URL? = GrokEngine.executable, patience: TimeInterval = patience,
                     isCurrent: @escaping () -> Bool = { true }, _ done: @escaping (LimitRead) -> Void) {
        func read(_ finish: @escaping (LimitRead) -> Void) {
            ask(exe, ["agent", "stdio"],
                [#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}"#],
                afterInitialize: #"{"jsonrpc":"2.0","id":2,"method":"_x.ai/billing","params":{}}"#,
                patience: patience, pick: readGrok, finish)
        }
        // A fresh Grok process can resolve a transient billing authentication failure.
        // Only the final answer should reach the account and usage caches.
        read { result in
            switch result {
            case .signedOut, .unavailable:
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if isCurrent() { read(done) }
                }
            default: done(result)
            }
        }
    }
}
