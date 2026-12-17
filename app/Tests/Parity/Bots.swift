import AppKit
import Network

private final class TestBotKeys: BotKeys {
    private let lock = NSLock()
    private var values: [UUID: String] = [:]
    func saveKey(_ key: String, for id: UUID) -> Bool { lock.withLock { values[id] = key }; return true }
    func readKey(_ id: UUID) -> String? { lock.withLock { values[id] } }
    func remove(_ id: UUID) { lock.withLock { values[id] = nil } }
    var empty: Bool { lock.withLock { values.isEmpty } }
}

/// Sending to Grok Bot: a little server on this Mac stands in for it, and a memory store holds the test key.
@MainActor func grokBots(work: URL, check: @escaping (String, Bool, String) -> Void) {
    let hits = Box<[String]>([]), keys = TestBotKeys(), secret = "test-key-\(UUID().uuidString)"
    let file = work.appendingPathComponent("grokbots-\(UUID().uuidString).json")
    let server = try! NWListener(using: .tcp, on: .any)
    server.newConnectionHandler = { c in
        c.start(queue: .main)
        func more(_ got: Data) {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { d, _, end, _ in
                let all = got + (d ?? Data()), text = String(decoding: all, as: UTF8.self)
                let parts = text.components(separatedBy: "\r\n\r\n")
                let size = parts[0].components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                guard parts.count > 1, parts[1].utf8.count >= size else { if !end { more(all) }; return }
                hits.value.append(text)
                let path = text.split(separator: " ")[1].dropFirst()
                if path == "drop" { c.cancel(); return }
                let code = path == "busy" ? "500" : String(path)
                let body = path == "busy" ? "Automation run rate limit exceeded" : ""
                let extra = code == "401" ? "WWW-Authenticate: Basic realm=\"x\"\r\n" : code.hasPrefix("3") ? "Location: http://localhost:\(server.port!.rawValue)/200\r\n" : ""
                c.send(content: Data("HTTP/1.1 \(code) X\r\n\(extra)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
        more(Data())
    }
    server.start(queue: .main)
    func until(_ ok: () -> Bool) { let end = Date().addingTimeInterval(20); while !ok() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
    until { (server.port?.rawValue ?? 0) != 0 }
    let base = "http://127.0.0.1:\(server.port!.rawValue)/"
    let bots = GrokBots(file: file, keys: keys, allowed: { $0.host == "127.0.0.1" })
    func send(_ path: String, _ text: String = "Hello “there”\nline two") -> GrokBotError? {
        if let r = bots.add(name: "T\(path)", url: path.hasPrefix("http") ? path : base + path, key: "Authorization: Bearer \(secret)") { check("GrokBots: add \(path)", false, r); return nil }
        let b = bots.find("T\(path)")!; var out: Result<Void, Error>?, main = false
        bots.send(text, to: b, from: "GPT") { out = $0; main = Thread.isMainThread }
        until { out != nil }; bots.remove(b.id)
        if !main { check("GrokBots: answers on main", false, path) }
        guard case .failure(let e)? = out else { return nil }
        check("GrokBots: \(path) keeps the key out of its words", !"\(e) \(e.localizedDescription)".contains(secret), e.localizedDescription)
        return e as? GrokBotError
    }
    let ok = send("200"), h = hits.value.first ?? ""
    let json = (try? JSONSerialization.jsonObject(with: Data((h.components(separatedBy: "\r\n\r\n").last ?? "").utf8))) as? [String: String]
    check("GrokBots: accepted", ok == nil && hits.value.count == 1 && h.hasPrefix("POST /200 "), "\(hits.value.count) request")
    check("GrokBots: key only in Authorization", h.contains("\r\nAuthorization: Bearer \(secret)\r\n") && h.components(separatedBy: secret).count == 2, "seen \(h.components(separatedBy: secret).count - 1) time")
    check("GrokBots: message arrives whole", json == ["from": "GPT", "message": "Hello “there”\nline two"], "\(json?.count ?? 0) fields")
    let want: [(String, GrokBotError)] = [("401", .wrongKey), ("403", .wrongKey), ("404", .notFound), ("429", .tooMany), ("busy", .tooMany), ("413", .tooLong), ("202", .refused(202)),
        ("408", .refused(408)), ("503", .refused(503)), ("301", .redirected), ("302", .redirected), ("307", .redirected), ("308", .redirected), ("drop", .unsure)]
    for (path, e) in want {
        hits.value = []
        let got = send(path); RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        check("GrokBots: \(path)", got == e && hits.value.count == 1, "\(got.map { "\($0)" } ?? "accepted"), \(hits.value.count) request")
    }
    check("GrokBots: offline", send("http://127.0.0.1:1/") == .offline, "nothing listening")
    hits.value = []
    check("GrokBots: empty isn’t sent", send("200", " \n") == .empty && hits.value.isEmpty, "0 requests")

    let savedStore = SessionTools.botStore
    SessionTools.botStore = bots
    let app = AppModel.shared, s = app.newSession(), caller = Ear()
    s.engine = caller
    s.allowedThisSession.insert(s.allowKey("mcp__harness-sessions__ask_session"))
    let input = ["app": "grokbot", "id": "Inbox", "message": "Test delivery"]
    var reply: ToolResult?
    func request(_ access: Access) {
        reply = nil
        app.setAccess(s, access)
        SessionTools.call("ask_session", input, in: s, caller: caller) { reply = $0 }
    }
    _ = bots.add(name: "Inbox", url: base + "200", key: secret)
    request(.plan)
    check("GrokBots: a read-only turn cannot send", reply?.failed == true && s.approvals.isEmpty && hits.value.isEmpty, "")
    request(.ask)
    let pending = s.approvals.first
    check("GrokBots: a previous grant cannot send a webhook", pending?.summary.contains("Inbox") == true && pending?.summary.contains("Test delivery") == true && hits.value.isEmpty, "")
    if let pending { app.answer(pending, in: s, allow: false) }
    check("GrokBots: declining sends nothing", reply?.failed == true && hits.value.isEmpty, "")
    request(.full)
    check("GrokBots: full access still asks before sending", caller.access == .full && s.approvals.first?.tool == "grokbot_send" && hits.value.isEmpty, "")
    if let pending = s.approvals.first { app.answer(pending, in: s, allow: false) }
    request(.acceptEdits)
    if let next = s.approvals.first {
        app.answer(next, in: s, allow: true)
        app.answer(next, in: s, allow: true)
    }
    until { reply != nil }
    check("GrokBots: approval sends the message once", reply?.failed == false && hits.value.count == 1, "")
    bots.all.map(\.id).forEach(bots.remove)
    SessionTools.botStore = savedStore
    app.delete(s)
    Store.shared.flush()
    let real = GrokBots(file: file, keys: keys)   // the real address rule
    let bad = ["http://api2.cursor.sh/x", "https://cursor.sh.evil.com/x", "https://evilcursor.sh/x", "https://a.b.cursorvm.com/x", "https://me:pw@api2.cursor.sh/x", "https://api2.cursor.sh:8443/x", "https://api2.cursor.sh@evil.com/x", "file:///x", "x"]
    check("GrokBots: wrong addresses refused", bad.allSatisfy { real.add(name: "A", url: $0, key: secret) != nil } && real.all.isEmpty, "\(bad.count) tried")
    check("GrokBots: bad keys refused", ["", "a b", "a\r\nX: y", "Bearer "].allSatisfy { real.add(name: "A", url: "https://api2.cursor.sh/x", key: $0) != nil }, "4 tried")
    let encoded = secret.replacingOccurrences(of: "t", with: "%74")
    check("GrokBots: a key in an encoded address stays out of the file", real.add(name: "Encoded", url: "https://api2.cursor.sh/x?token=" + encoded, key: secret) != nil && real.all.isEmpty, "")
    check("GrokBots: invalid bytes cannot hide a key", real.add(name: "Invalid", url: "https://api2.cursor.sh/%FF/" + encoded, key: secret) != nil && real.all.isEmpty, "")
    check("GrokBots: repeated encoding cannot hide a key", real.add(name: "Nested", url: "https://api2.cursor.sh/" + encoded.replacingOccurrences(of: "%", with: "%25"), key: secret) != nil && real.all.isEmpty, "")
    let added = ["Inbox", "Daily Digest", "Daily Sales"].map { real.add(name: $0, url: "https://api2.cursor.sh/x", key: secret) }
    check("GrokBots: added, a repeat refused", added == [nil, nil, nil] && real.add(name: "inbox", url: "https://api2.cursor.sh/x", key: secret) != nil, "\(real.all.count) bots")
    check("GrokBots: find forgives", real.find("my INBOX bot")?.name == "Inbox" && real.find("digest")?.name == "Daily Digest" && real.find("daily") == nil && real.find("bot") == nil && real.find("") == nil, "by name, never a guess")
    Store.shared.flush()
    let saved = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    check("GrokBots: key not in the file", saved.contains("Inbox") && !saved.contains(secret) && GrokBots(file: file, keys: keys).all == real.all, "\(saved.count) characters")
    check("GrokBots: key not in defaults", !"\(UserDefaults.standard.dictionaryRepresentation())".contains(secret), "looked")
    real.all.map(\.id).forEach(real.remove)
    check("GrokBots: removing a bot removes its key", keys.empty && real.all.isEmpty, "")
    server.cancel(); Store.shared.remove(file)
}
