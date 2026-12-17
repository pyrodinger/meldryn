import Foundation

// The user's Claude Code sessions: listed and read from its own files, asked through its own command.
// The files grow to hundreds of megabytes, so only their ends are ever read.

struct ClaudeSessions: SessionSource {
    let app = Provider.claude
    /// Claude Code's own folder, in the real home (not a test one).
    var root = URL(fileURLWithPath: GrokEngine.home).appendingPathComponent(".claude")
    var executable = ClaudeEngine.executable
    var managedRoot: URL? = URL(fileURLWithPath: "/Library/Application Support/ClaudeCode")

    // MARK: Finding

    func list(search: String?, limit: Int) throws -> [LinkedSession] {
        guard limit > 0 else { return [] }
        let terms = Self.fold(search ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        let files = sessionFiles().filter { !Self.temporary($0.deletingLastPathComponent().lastPathComponent) }
            .map { ($0, Self.modified($0)) }.sorted { $0.1 > $1.1 }
        let live = live()
        var out: [LinkedSession] = [], seen = Set<String>(), at = 0
        // A batch at a time, newest first, until there are enough.
        while at < files.count, out.count < limit {
            let batch = Array(files[at..<min(files.count, at + max(32, min(limit, 64)))])
            at += batch.count
            var found = [LinkedSession?](repeating: nil, count: batch.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: batch.count) { i in
                autoreleasepool {
                    guard let g = Self.glance(batch[i].0, words: !terms.isEmpty), !g.hidden, !Self.temporary(g.folder) else { return }
                    let s = session(batch[i].0, batch[i].1, g, live)
                    if !terms.isEmpty {
                        // Not the home folder's name: it's in every path, so it would match everything.
                        let folder = s.folder.hasPrefix(GrokEngine.home) ? String(s.folder.dropFirst(GrokEngine.home.count)) : s.folder
                        let hay = Self.fold([s.title, folder, g.words].joined(separator: "\n"))
                        guard terms.allSatisfy(hay.contains) else { return }
                    }
                    lock.lock(); found[i] = s; lock.unlock()
                }
            }
            for s in found.compactMap({ $0 }) where out.count < limit && seen.insert(s.id).inserted { out.append(s) }
        }
        return out
    }

    func find(_ id: String) throws -> LinkedSession? {
        guard let f = file(id), let g = Self.glance(f, words: false) else { return nil }
        return session(f, Self.modified(f), g, live())
    }

    private func session(_ f: URL, _ updated: Date, _ g: Glance, _ live: [String: Live]) -> LinkedSession {
        let id = f.deletingPathExtension().lastPathComponent
        let title = [g.title, live[id]?.name ?? "", "Untitled session"].first { !$0.isEmpty }!
        return LinkedSession(app: app, id: id, title: title, folder: g.folder, updated: updated, busy: live[id]?.busy == true)
    }

    /// Every session, one file each. A session's helpers are a folder deeper, so they're left out.
    private func sessionFiles() -> [URL] {
        let fm = FileManager.default, projects = root.appendingPathComponent("projects")
        return ((try? fm.contentsOfDirectory(atPath: projects.path)) ?? []).flatMap { dir -> [URL] in
            let d = projects.appendingPathComponent(dir)
            return ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { $0.hasSuffix(".jsonl") }.map { d.appendingPathComponent($0) }
        }
    }

    private func file(_ id: String) -> URL? {
        // Ids come from a model: only a plain name, never a path or an option.
        guard id.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]*$"#, options: .regularExpression) != nil else { return nil }
        return sessionFiles().filter { $0.lastPathComponent == id + ".jsonl" }.max { Self.modified($0) < Self.modified($1) }
    }

    private struct Live { var name: String; var busy: Bool }

    /// Sessions open in some process right now. One that crashed leaves its file behind, so the process is checked.
    private func live() -> [String: Live] {
        let dir = root.appendingPathComponent("sessions")
        var out: [String: Live] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let id = d["sessionId"] as? String, let n = d["pid"] as? Int, let pid = pid_t(exactly: n), pid > 0,
                  kill(pid, 0) == 0 || errno == EPERM else { continue }
            out[id] = Live(name: Self.oneLine(d["name"] as? String ?? ""), busy: d["status"] as? String == "busy" || out[id]?.busy == true)
        }
        return out
    }

    private static func modified(_ f: URL) -> Date {
        var s = stat()
        guard stat(f.path, &s) == 0 else { return .distantPast }
        return Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9)
    }

    /// Tests and helpers work in temporary folders. Takes a path, or Claude Code's name for one (dashes for slashes).
    private static func temporary(_ folder: String) -> Bool {
        let f = folder.replacingOccurrences(of: "/", with: "-") + "-"
        return ["-private-tmp-", "-tmp-", "-var-folders-", "-private-var-folders-"].contains { f.hasPrefix($0) }
    }

    private static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    // MARK: A quick look at one file

    private struct Glance { var title = "", folder = "", words = "", hidden = false }

    private static func glance(_ f: URL, words: Bool) -> Glance? {
        guard let h = Lines(f) else { return nil }
        var g = Glance(), first: String?, hasUser = false, folders: [String] = [], titles: [String: String] = [:], said: [String] = []
        func note(_ d: [String: Any]) {
            if let c = d["cwd"] as? String, folders.last != c { folders.append(c) }
            for (type, key) in [("custom-title", "customTitle"), ("ai-title", "aiTitle"), ("summary", "summary")] where d["type"] as? String == type {
                if let t = d[key] as? String, !oneLine(t).isEmpty { titles[type] = oneLine(t) }
            }
        }
        // The start: who began it, where, and the first thing asked. It can sit behind large attachments.
        h.forward(atMost: 8 << 20) { line in
            guard line.has(#""type":"user""#) || line.has(#"-title""#) || line.has(#""type":"summary""#), let d = line.json else { return true }
            note(d)
            guard d["type"] as? String == "user", d["isMeta"] as? Bool != true else { return true }
            if d["isSidechain"] as? Bool == true { g.hidden = true; return false }
            guard let m = spoken(d) else { return true }
            hasUser = true
            first = title(from: m.text)
            if words { said.append(m.text) }
            return first?.isEmpty != false
        }
        guard hasUser || g.hidden else { return nil }
        // The end: a title is written again as the session goes on, so the latest is here.
        h.tail(256 << 10) { line in
            let talk = words && line.isTalk
            guard talk || line.has(#"-title""#) || line.has(#""type":"summary""#) || line.has(#""type":"user""#), let d = line.json else { return }
            note(d)
            if talk, let m = spoken(d) { said.append(m.text) }
        }
        // Claude Code files a session under the folder it started in, and only resumes it from there.
        let home = f.deletingLastPathComponent().lastPathComponent
        g.folder = folders.first { filed($0) == home } ?? folders.first ?? ""
        g.title = titles["custom-title"] ?? titles["ai-title"] ?? titles["summary"] ?? first ?? ""
        g.words = said.joined(separator: "\n")
        // Meldryn's own small calls, from when they were still saved.
        if let first, first.hasPrefix("Write a title of 2 to 5 words for this chat") || first.hasPrefix("Here is a chat between a user and AI models") { g.hidden = true }
        return g
    }

    /// How Claude Code names a folder's sessions: everything but letters and digits becomes a dash.
    private static func filed(_ path: String) -> String {
        String(decoding: path.utf16.map { c -> UInt8 in
            (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) ? UInt8(c) : 45
        }, as: UTF8.self)
    }

    private static func oneLine(_ s: String) -> String {
        let t = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.count > 80 ? t.prefix(79).trimmingCharacters(in: .whitespaces) + "…" : t
    }

    /// A title from the first message. In a session Meldryn runs that starts with a briefing: the user's words are inside it.
    private static func title(from text: String) -> String {
        var t = text
        for tag in ["conversation_so_far", "missed"] { t = t.replacingOccurrences(of: "<\(tag)>[\\s\\S]*?</\(tag)>", with: "", options: .regularExpression) }
        t = t.replacingOccurrences(of: #"^<scheduled-task\b[^>]*>|</scheduled-task>$"#, with: "", options: .regularExpression)
        if t.hasPrefix(briefed), let r = t.range(of: #"(?m)^User: "#, options: .regularExpression) {
            t = String(t[r.upperBound...])
            if let end = t.range(of: "\n\n") { t = String(t[..<end.lowerBound]) }
        } else if t.hasPrefix(briefed) { return "Meldryn chat" }
        return oneLine(String(t.prefix(2000)))
    }
    /// Stands in for the briefing, so what's left of one can be told from something the user typed.
    private static let briefed = "In a Meldryn chat:\n"

    // MARK: Reading

    func read(_ id: String, limit: Int) throws -> [LinkedLine] {
        guard let f = file(id) else { throw LinkProblem("There's no Claude Code session with that id on this Mac.") }
        guard let h = Lines(f) else { throw LinkProblem("That Claude Code session's file couldn't be opened.") }
        guard limit > 0 else { return [] }
        let dates = ISO8601DateFormatter(); dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [LinkedLine] = [], last: String?, seen = Set<String>()
        h.backward { line in
            guard line.isTalk, let d = line.json, let m = Self.spoken(d) else { return true }
            // Compacting and going back can write a message again.
            if let u = d["uuid"] as? String, !seen.insert(u).inserted { return true }
            // One reply is written in pieces, with its tool work between them.
            if let id = m.id, id == last { out[out.count - 1].text = m.text + "\n\n" + out[out.count - 1].text; return true }
            if out.count == limit { return false }
            last = m.id
            out.append(LinkedLine(who: m.who, text: m.text, at: (d["timestamp"] as? String).flatMap(dates.date(from:))))
            return true
        }
        return out.reversed()
    }

    /// What a line says in words, if it's the user's or Claude's. Nil for tool results, thinking and the tool's own notes.
    private static func spoken(_ d: [String: Any]) -> (who: LinkedLine.Who, text: String, id: String?)? {
        guard d["isMeta"] as? Bool != true, d["isSidechain"] as? Bool != true, d["isCompactSummary"] as? Bool != true,
              d["isVisibleInTranscriptOnly"] as? Bool != true else { return nil }
        func words(_ content: Any?) -> String {
            let parts = (content as? String).map { [$0] } ?? (content as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            return parts.map { plain($0) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        let message = d["message"] as? [String: Any]
        switch d["type"] as? String {
        case "assistant":
            // "<synthetic>": Claude Code's filler, except where it says why it stopped.
            if message?["model"] as? String == "<synthetic>", d["isApiErrorMessage"] as? Bool != true { return nil }
            let t = words(message?["content"])
            return t.isEmpty ? nil : (.assistant, t, message?["id"] as? String)
        case "user":
            let t = words(message?["content"])
            // News of a background task isn't the user's; a scheduled task's instructions are.
            if (d["origin"] as? [String: Any])?["kind"] as? String == "task-notification", !t.hasPrefix("<scheduled-task") { return nil }
            return t.isEmpty || t.hasPrefix("[Request interrupted by user") ? nil : (.user, t, nil)
        case "attachment":
            // Typed while Claude was working: it's kept as an attachment, not a message.
            guard let a = d["attachment"] as? [String: Any], a["type"] as? String == "queued_command",
                  a["commandMode"] as? String == "prompt", a["isMeta"] as? Bool != true else { return nil }
            let t = words(a["prompt"])
            return t.isEmpty ? nil : (.user, t, nil)
        default: return nil
        }
    }

    private static func plain(_ text: String) -> String {
        guard text.contains("<") else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func cut(_ t: String, _ pattern: String, _ with: String = "") -> String { t.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        var t = cut(text, #"<system-reminder\b[^>]*>[\s\S]*?</system-reminder\b[^>]*>"#).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("<task-notification>") || t.hasPrefix("<local-command-") || t.hasPrefix("<bash-stdout>") { return "" }
        if t.hasPrefix("<command-") {
            // A slash command, as it was typed.
            func part(_ tag: String) -> String {
                guard let a = t.range(of: "<\(tag)>"), let b = t.range(of: "</\(tag)>", range: a.upperBound..<t.endIndex) else { return "" }
                return t[a.upperBound..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return [part("command-name"), part("command-args")].filter { !$0.isEmpty }.joined(separator: " ")
        }
        if t.hasPrefix("<collaboration>") {
            // Meldryn's briefing: keep what was said in the chat, not who's there and how to work.
            let body = t.range(of: "\n</collaboration>", options: .backwards).map { String(t[..<$0.lowerBound]) } ?? t
            let start = body.range(of: #"\n(The chat so far|New since your last turn):\n"#, options: .regularExpression)
            t = briefed + body[(start?.upperBound ?? body.index(body.startIndex, offsetBy: 15))...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t
    }

    // MARK: Asking

    /// All a session asked only to read has. A list of what's allowed, so a tool Claude Code adds later isn't let in.
    static let toRead = ["Read", "Grep", "Glob", "WebFetch", "WebSearch"]
    static let readOptions = ["--safe-mode", "--disable-slash-commands", "--tools", toRead.joined(separator: ","),
                              "--strict-mcp-config", "--disallowedTools", "mcp__*"]
    /// Nobody's there to answer a question, and the process is gone before a timer goes off.
    static let offAlways = ["AskUserQuestion", "CronCreate", "CronDelete", "CronList", "ScheduleWakeup"]

    static func arguments(_ id: String, files: [String], reach: LinkReach, copy: Bool) throws -> [String] {
        var args = ["-p", "--resume", id, "--output-format", "json",
                    "--permission-mode", reach == .read ? "dontAsk" : "acceptEdits"]
        // Reading starts no connections: some can change things, and the user may have allowed those for good.
        args += reach == .read ? readOptions : ["--disallowedTools", offAlways.joined(separator: ",")]
        // A copy isn't saved: it would only be one more session in the user's list.
        if copy { args += ["--fork-session", "--no-session-persistence"] }
        // Files outside the session's folder would be refused, so reading these, and only these, is allowed.
        let rules = Set(files.flatMap { [$0, URL(fileURLWithPath: $0).resolvingSymlinksInPath().path] }).sorted().map { "Read(/\($0))" }
        var settings: [String: Any] = reach == .read ? ["disableAllHooks": true, "autoMemoryEnabled": false] : [:]
        if !rules.isEmpty { settings["permissions"] = ["allow": rules] }
        if !settings.isEmpty {
            let data = try JSONSerialization.data(withJSONObject: settings, options: .withoutEscapingSlashes)
            args += ["--settings", String(decoding: data, as: UTF8.self)]
        }
        return args
    }

    // Managed hooks and managed plugins can override both --safe-mode and disableAllHooks.
    func checkReadPolicy() throws {
        let blocked = LinkProblem("Claude Code's managed settings may run hooks, so a read-only question can't be asked safely.")
        let fm = FileManager.default
        var policies = [root.appendingPathComponent("remote-settings.json")]
        if let managedRoot {
            for key in ["hooks", "enabledPlugins", "disableAllHooks"] {
                if CFPreferencesAppValueIsForced(key as CFString, "com.anthropic.claudecode" as CFString) { throw blocked }
            }
            policies.append(managedRoot.appendingPathComponent("managed-settings.json"))
            let dir = managedRoot.appendingPathComponent("managed-settings.d")
            if fm.fileExists(atPath: dir.path) {
                let parts = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                policies += parts.filter { $0.pathExtension == "json" }
            }
        }
        for file in policies where fm.fileExists(atPath: file.path) {
            guard let policy = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
                  policy["hooks"] == nil, policy["disableAllHooks"] as? Bool != false,
                  policy["enabledPlugins"] == nil else { throw blocked }
        }
    }

    /// Sessions being asked from here. A second question would otherwise write into the same file at the same time.
    private static var asking: [String: Int] = [:]
    private static let lock = NSLock()

    func ask(_ s: LinkedSession, _ text: String, files: [String], reach: LinkReach) throws -> LinkAsk {
        guard let exe = executable else { throw LinkProblem("Claude Code isn't installed on this Mac.") }
        if reach == .read { try checkReadPolicy() }
        guard file(s.id) != nil else { throw LinkProblem("There's no Claude Code session with that id on this Mac.") }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: s.folder, isDirectory: &isFolder), isFolder.boolValue else {
            throw LinkProblem("The folder that session works in isn't there any more, so Claude Code can't open it.")
        }
        let files = files.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).path }
        // Plain files instead of pipes: nothing can fill up, and a process left running can't hold the answer back.
        guard let input = Self.scratch(), let output = Self.scratch(), let errors = Self.scratch() else {
            throw LinkProblem("The question couldn't be written to this Mac's temporary folder.")
        }
        let prompt = files.isEmpty ? text : text + "\n\nFiles:\n" + files.joined(separator: "\n")
        try input.write(contentsOf: Data(prompt.utf8))
        try input.seek(toOffset: 0)

        let open = live()[s.id] != nil
        Self.lock.lock()
        let copy = open || Self.asking[s.id, default: 0] > 0
        Self.asking[s.id, default: 0] += 1
        Self.lock.unlock()
        let over = {
            Self.lock.lock(); defer { Self.lock.unlock() }
            let n = Self.asking[s.id, default: 1] - 1
            Self.asking[s.id] = n > 0 ? n : nil
        }

        let ask = LinkAsk(s)
        ask.copied = copy
        let p = Process()
        p.executableURL = exe
        p.currentDirectoryURL = URL(fileURLWithPath: s.folder)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(exe.deletingLastPathComponent().path):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        p.standardInput = input; p.standardOutput = output; p.standardError = errors
        p.terminationHandler = { p in
            over()
            func all(_ h: FileHandle) -> Data { try? h.seek(toOffset: 0); return (try? h.readToEnd()) ?? Data() }
            ask.finish(Self.answer(all(output), errors: all(errors), ok: p.terminationReason == .exit && p.terminationStatus == 0))
        }
        do {
            p.arguments = try Self.arguments(s.id, files: files, reach: reach, copy: copy)
            try p.run()
        } catch {
            over()
            throw LinkProblem("Claude Code couldn't be started: \(error.localizedDescription)")
        }
        ask.cancel = { [weak ask] in
            ask?.finish(.failure(LinkProblem("Stopped before Claude Code answered.")))
            guard p.isRunning else { return }
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }
        return ask
    }

    /// A file only this app can read, already off the disk's list: it's gone when the last one using it is.
    private static func scratch() -> FileHandle? {
        var path = Array((NSTemporaryDirectory() + "meldryn-ask-XXXXXX").utf8CString)
        let fd = mkstemp(&path)
        guard fd >= 0 else { return nil }
        unlink(path)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// The reply, or the tool's own reason there isn't one.
    static func answer(_ data: Data, errors: Data, ok: Bool) -> Result<String, Error> {
        // One result; with Claude Code's "verbose" setting on, a list that ends in it. A notice may come before either.
        func result(_ d: Data) -> [String: Any]? {
            let any = try? JSONSerialization.jsonObject(with: d)
            return any as? [String: Any] ?? (any as? [[String: Any]])?.last { $0["type"] as? String == "result" }
        }
        let d = result(data) ?? data.split(separator: 0x0A).reversed().lazy.compactMap { result(Data($0)) }.first
        if ok, let d, d["is_error"] as? Bool != true, let result = d["result"] as? String {
            let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? .failure(LinkProblem("Claude Code finished without saying anything.")) : .success(text)
        }
        func line(_ s: String?) -> String? {
            s?.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }.map { String($0.prefix(400)) }
        }
        let why = line((d?["errors"] as? [String])?.joined(separator: "\n")) ?? line(d?["is_error"] as? Bool == true ? d?["result"] as? String : nil)
            ?? line(String(decoding: errors, as: UTF8.self)) ?? (d == nil ? line(String(decoding: data, as: UTF8.self)) : nil)
        return .failure(LinkProblem(why.map { "Claude Code couldn't answer: \($0)" } ?? "Claude Code stopped without an answer or a reason."))
    }
}

// MARK: - Lines of a large file

/// Reads a file's lines from either end, a piece at a time. A line can be megabytes long (pictures), so most are
/// judged by their bytes and never decoded.
private final class Lines {
    private let fd: Int32
    private let size: Int
    private static let piece = 1 << 20

    init?(_ f: URL) {
        fd = open(f.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        size = Int(lseek(fd, 0, SEEK_END))
    }
    deinit { close(fd) }

    private func bytes(_ from: Int, _ count: Int) -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: count) { b, n in
            n = 0
            while n < count {
                let got = pread(fd, b.baseAddress! + n, count - n, off_t(from + n))
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { break }
                n += got
            }
        }
    }

    /// From the start, until `each` says stop or `atMost` bytes have gone by.
    func forward(atMost: Int, _ each: (Line) -> Bool) {
        var at = 0, rest: [UInt8] = []
        let end = min(size, atMost)
        while at < end {
            let b = bytes(at, min(at == 0 ? 128 << 10 : Self.piece, end - at))
            guard !b.isEmpty else { return }
            at += b.count
            var from = 0
            while let nl = b[from...].firstIndex(of: 0x0A) {
                let line = rest.isEmpty ? b[from..<nl] : (rest + b[from..<nl])[...]
                rest = []
                from = nl + 1
                if !autoreleasepool(invoking: { each(Line(bytes: line)) }) { return }
            }
            rest += b[from...]
        }
        if at >= size, !rest.isEmpty { _ = each(Line(bytes: rest[...])) }
    }

    /// The lines in the last `count` bytes, in order. The first is usually cut, and then isn't valid, so it's skipped.
    func tail(_ count: Int, _ each: (Line) -> Void) {
        let n = min(size, count), b = bytes(size - n, n)
        for l in b.split(separator: 0x0A) { autoreleasepool { each(Line(bytes: l)) } }
    }

    /// From the end, until `each` says stop.
    func backward(_ each: (Line) -> Bool) {
        var at = size
        var later: [ArraySlice<UInt8>] = []      // the end of a line whose start isn't read yet, last piece first
        func whole(_ start: ArraySlice<UInt8>) -> Line {
            defer { later = [] }
            return Line(bytes: later.isEmpty ? start : ([start] + later.reversed()).reduce(into: [UInt8]()) { $0 += $1 }[...])
        }
        while at > 0 {
            let n = min(Self.piece, at), b = bytes(at - n, n)
            guard b.count == n else { return }
            at -= n
            if !b.withUnsafeBytes({ memchr($0.baseAddress!, 0x0A, $0.count) != nil }) {
                later.append(b[...])
                continue
            }
            var to = b.count
            while let nl = b[..<to].lastIndex(of: 0x0A) {
                let line = whole(b[(nl + 1)..<to])
                to = nl
                if !line.bytes.isEmpty, !autoreleasepool(invoking: { each(line) }) { return }
            }
            later.append(b[..<to])
        }
        let first = whole([])
        if !first.bytes.isEmpty { _ = each(first) }
    }

    struct Line {
        let bytes: ArraySlice<UInt8>

        func has(_ s: StaticString) -> Bool {
            bytes.withUnsafeBytes { $0.baseAddress != nil && memmem($0.baseAddress!, $0.count, s.utf8Start, s.utf8CodeUnitCount) != nil }
        }
        /// Quotes inside a message are escaped, so these are the line's own fields, not something it talks about.
        var isTalk: Bool {
            if has(#""type":"assistant""#) { return has(#""type":"text""#) }
            if has(#""type":"user""#) { return !has(#""type":"tool_result""#) }
            return has(#""type":"queued_command""#)
        }
        var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [String: Any] }
    }
}
