import AppKit

/// Harness's own tools for the models: its browser, its terminal and your other sessions. Each model's tool starts the
/// HarnessTools bridge, which connects here over a local socket and passes MCP messages through.
/// Each engine gets a separate identifier, valid only while the chat still owns it.
final class ToolServer {
    static let shared = ToolServer()
    let path = NSTemporaryDirectory() + "harness-\(getpid()).sock"
    private var listener: Int32 = -1

    /// The bridge, inside the app (or next to the test kit).
    static var bridge: String {
        ProcessInfo.processInfo.environment["HARNESS_TOOLS"] ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/HarnessTools").path
    }
    static var available: Bool { FileManager.default.isExecutableFile(atPath: bridge) }

    func start() {
        guard listener < 0 else { return }
        unlink(path)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in raw.copyBytes(from: Array(path.utf8.prefix(raw.count - 1)) + [0]) }
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0 else { close(listener); listener = -1; return }
        chmod(path, 0o600)   // only you
        listen(listener, 16)
        let l = listener
        Thread.detachNewThread { [weak self] in
            while true {
                let c = accept(l, nil, nil)
                if c < 0 { return }
                Thread.detachNewThread { self?.serve(c) }
            }
        }
        atexit { unlink(ToolServer.shared.path) }
    }

    private func serve(_ fd: Int32) {
        var pending = Data()
        var session: UUID?
        var kind = ""
        var buf = [UInt8](repeating: 0, count: 65536)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        let out = NSLock()
        var open = true
        defer { out.withLock { open = false; close(fd) } }
        func reply(_ obj: [String: Any]) {
            guard var d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
            d.append(0x0A)
            out.lock(); defer { out.unlock() }
            guard open else { return }
            d.withUnsafeBytes { p in var off = 0; while off < p.count { let n = write(fd, p.baseAddress! + off, p.count - off); if n <= 0 { break }; off += n } }
        }
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return }
            pending.append(contentsOf: buf[0..<n])
            while let nl = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex..<nl]
                pending.removeSubrange(pending.startIndex...nl)
                guard let msg = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if msg["harness"] as? String == "hello" {
                    guard session == nil else { return }
                    session = (msg["session"] as? String).flatMap(UUID.init(uuidString:))
                    kind = msg["kind"] as? String ?? ""
                    continue
                }
                Self.handle(msg, session: session, kind: kind, reply: reply)
            }
        }
    }
}

extension ToolServer {
    @MainActor private static func origin(_ id: UUID) -> (Session, any ModelEngine)? {
        for chat in AppModel.shared.sessions {
            if let e = chat.engine, e.chatId == id { return (chat, e) }
            if let e = chat.engines.values.first(where: { $0.chatId == id }) { return (chat, e) }
            for run in chat.sideRuns where !run.finished {
                if let e = run.engine, e.chatId == id { return (chat, e) }
            }
        }
        return nil
    }

    /// One MCP message for a chat's browser, terminal or sessions tools, from the socket bridge or straight from Claude Code.
    static func handle(_ msg: [String: Any], session: UUID?, kind: String, reply: @escaping ([String: Any]) -> Void) {
        guard let id = msg["id"] else { return }   // notifications need no answer
        let method = msg["method"] as? String ?? ""
        let params = msg["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            reply(["jsonrpc": "2.0", "id": id, "result": [
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "harness-\(kind)", "version": "1"],
                "instructions": kind == "browser" ? Browser.instructions : kind == "sessions" ? SessionTools.instructions : Terminals.instructions]])
        case "tools/list":
            if kind == "sessions", let session {
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    origin(session)?.1.contextBriefing?.sessionToolsReady = true
                } }
            }
            reply(["jsonrpc": "2.0", "id": id, "result": ["tools": kind == "browser" ? Browser.tools : kind == "sessions" ? SessionTools.tools : Terminals.tools]])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let input = params["arguments"] as? [String: Any] ?? [:]
            let s = session
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let done: (ToolResult) -> Void = { r in
                    var content: [[String: Any]] = [["type": "text", "text": r.text]]
                    if let png = r.image { content.append(["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]) }
                    reply(["jsonrpc": "2.0", "id": id, "result": ["content": content, "isError": r.failed]])
                }
                guard let s, let (chat, caller) = origin(s) else { return done(.fail("This chat is closed.")) }
                guard kind == "sessions" || caller.access != .plan else { return done(.fail("This turn is read-only.")) }
                if kind == "browser" { Browser.call(name, input, in: chat, turn: chat.engine === caller ? chat.meter : nil, done: done) }
                else if kind == "sessions" { SessionTools.call(name, input, in: chat, caller: caller, done: done) }
                else if kind == "terminal" { Terminals.call(name, input, in: chat, done: done) }
                else { done(.fail("Unknown tool server.")) }
            } }
        default:
            reply(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method \(method)"]])
        }
    }
}

struct ToolResult {
    var text: String
    var image: Data? = nil
    var failed = false
    static func fail(_ t: String) -> ToolResult { ToolResult(text: t, failed: true) }
}

extension ToolServer {
    /// The three servers, as a model's tool is told to start them.
    static func servers(for session: UUID) -> [(name: String, args: [String])] {
        guard available else { return [] }
        let sock = shared.path
        return [("harness-browser", [sock, session.uuidString, "browser"]), ("harness-terminal", [sock, session.uuidString, "terminal"]),
                ("harness-sessions", [sock, session.uuidString, "sessions"])]
    }

    /// Claude Code: an --mcp-config file, added to your own connections.
    static func claudeArgs(for session: UUID) -> [String] {
        let list = servers(for: session)
        guard !list.isEmpty else { return [] }
        let file = NSTemporaryDirectory() + "harness-tools-\(session.uuidString.prefix(8)).json"
        // In-channel ("sdk") servers: Claude Code asks Harness over the same pipe as the chat. Unlike a
        // command it starts, these don't make it wait for every other connector before the first reply.
        let inChannel = Dictionary(uniqueKeysWithValues: list.map { ($0.name, ["type": "sdk", "name": $0.name] as [String: Any]) })
        guard let data = try? JSONSerialization.data(withJSONObject: ["mcpServers": inChannel], options: .sortedKeys),
              (try? data.write(to: URL(fileURLWithPath: file))) != nil else { return [] }
        return ["--mcp-config", file]
    }

    /// Codex: config overrides for this app-server.
    static func codexArgs(for session: UUID) -> [String] {
        servers(for: session).flatMap { s -> [String] in
            let args = "[" + s.args.map { "\"\($0)\"" }.joined(separator: ",") + "]"
            return ["-c", "mcp_servers.\(s.name).command=\"\(bridge)\"", "-c", "mcp_servers.\(s.name).args=\(args)"]
        }
    }

    /// Grok: servers for the session, in ACP's form.
    static func grokServers(for session: UUID) -> [[String: Any]] {
        servers(for: session).map { ["name": $0.name, "command": bridge, "args": $0.args, "env": [] as [Any]] }
    }
}
