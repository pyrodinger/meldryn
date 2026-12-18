import SwiftUI
import SwiftTerm

/// One shell in a chat's terminal drawer. Its view lives on when the drawer is closed or you switch chats.
@MainActor @Observable
final class TermTab: Identifiable {
    let id = UUID()
    var title: String
    var by: String?                    // the model that opened it or last ran something in it
    var exited = false
    @ObservationIgnored let view: LocalProcessTerminalView
    @ObservationIgnored var lastOutput = Date()
    let opened = Date()
    @ObservationIgnored private let delegate = Delegate()

    init(title: String, folder: URL) {
        self.title = title
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 320))
        view.font = NSFont(name: "GeistMono-Regular", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.nativeBackgroundColor = NSColor(red: 0x0B / 255, green: 0x0C / 255, blue: 0x0E / 255, alpha: 1)
        view.nativeForegroundColor = NSColor(red: 0xC9 / 255, green: 0xCB / 255, blue: 0xD0 / 255, alpha: 1)
        delegate.tab = self
        view.processDelegate = delegate
        view.setProcessOutputHandler { [weak self] in DispatchQueue.main.async { self?.lastOutput = Date() } }
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"; env["COLORTERM"] = "truecolor"; env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["TERM_PROGRAM"] = "Harness"
        view.startProcess(executable: shell, args: ["-l"], environment: env.map { "\($0.key)=\($0.value)" },
                          execName: "-" + (shell as NSString).lastPathComponent, currentDirectory: folder.path)
    }

    /// Closes the shell and what it's running, the way closing a Terminal window does. A shell at its prompt ignores a plain terminate.
    func hangUp() {
        if !exited, let p = view.process, p.shellPid > 0 {
            if p.childfd >= 0 { let front = tcgetpgrp(p.childfd); if front > 0, front != p.shellPid { killpg(front, SIGHUP) } }
            killpg(p.shellPid, SIGHUP)
        }
        view.terminate()
    }

    /// Whether the shell is back at its prompt: no command of its own holds the terminal.
    var atPrompt: Bool {
        guard !exited, let p = view.process, p.childfd >= 0, p.shellPid > 0 else { return exited }
        return tcgetpgrp(p.childfd) == p.shellPid
    }

    /// Everything in the shell's history, as plain lines, without the empty rows below the cursor.
    var lines: [String] {
        let text = String(decoding: view.getBufferAsData(kind: .normal, encoding: .utf8), as: UTF8.self)
        var l = text.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\u{0}", with: "") }
        while let last = l.last, last.trimmingCharacters(in: .whitespaces).isEmpty { l.removeLast() }
        return l
    }

    /// Where `lines` and the screen start, counted from the first line the shell ever printed. The tab drops
    /// its oldest lines once its history is full, so a place in `lines` doesn't stay put; a place counted this way does.
    var origin: (lines: Int, screen: Int) {
        view.terminalContentSnapshot(region: .rows(0..<0), buffer: .normal).map { ($0.capturedRange.lowerBound, $0.liveTopRow) } ?? (0, 0)
    }

    private final class Delegate: LocalProcessTerminalViewDelegate {
        weak var tab: TermTab?
        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func processTerminated(source: TerminalView, exitCode: Int32?) { DispatchQueue.main.async { self.tab?.exited = true } }
    }
}

@MainActor @Observable
final class TerminalSet {
    var tabs: [TermTab] = []
    var current: UUID?
    var open = false
    var tab: TermTab? { tabs.first { $0.id == current } ?? tabs.last }
}

@MainActor enum Terminals {
    static var sets: [UUID: TerminalSet] = [:]
    static func set(for s: Session) -> TerminalSet {
        if let t = sets[s.id] { return t }
        let t = TerminalSet(); sets[s.id] = t; return t
    }

    @discardableResult
    static func newTab(in s: Session, title: String? = nil, by: String? = nil) -> TermTab {
        let set = set(for: s)
        let n = set.tabs.count + 1
        let t = TermTab(title: title ?? (n == 1 ? (ProcessInfo.processInfo.environment["SHELL"].map { ($0 as NSString).lastPathComponent } ?? "zsh") : "Tab \(n)"), folder: s.folder)
        t.by = by
        set.tabs.append(t)
        set.current = t.id
        return t
    }

    static func closeAll() { for set in sets.values { set.tabs.forEach { $0.hangUp() } } }

    static func close(_ t: TermTab, in s: Session) {
        let set = set(for: s)
        t.hangUp()
        set.tabs.removeAll { $0.id == t.id }
        if set.current == t.id { set.current = set.tabs.last?.id }
        if set.tabs.isEmpty { set.open = false }
    }

    nonisolated static let instructions = "Persistent shells in chat folder. User can see and edit. Use for live output or servers."

    nonisolated static let tools: [[String: Any]] = [
        Browser.tool("run_in_terminal", "Tab name, 'new' or omit for current. Wait 1–120s (default 20). Reports if still running. Preview condenses repeated lines.",
                     ["command": ["type": "string"], "tab": ["type": "string"], "wait_seconds": ["type": "number"]], ["command"]),
        Browser.tool("read_terminal", "Exact last lines (default 80).",
                     ["tab": ["type": "string"], "lines": ["type": "number"]], []),
        Browser.tool("list_terminal_tabs", "Tabs with current marked.", [:], []),
        Browser.tool("send_keys", "Text or ctrl-c (stop), ctrl-d, enter, tab, escape.",
                     ["keys": ["type": "string"], "tab": ["type": "string"]], ["keys"]),
    ]

    private static func pick(_ name: String?, in s: Session, agent: String, forCommand: Bool = false) -> TermTab {
        let set = set(for: s)
        if let name, name == "new" { return newTab(in: s, title: agent, by: agent) }
        if let name, !name.isEmpty, let t = set.tabs.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) { set.current = t.id; return t }
        // The current tab if its shell is free, else another that is: a dev server keeps its own.
        if let t = set.tab, !t.exited, t.atPrompt || !forCommand { return t }
        if forCommand, let t = set.tabs.first(where: { !$0.exited && $0.by != nil && $0.atPrompt }) { set.current = t.id; return t }
        return newTab(in: s, title: agent, by: agent)
    }

    /// Compress consecutive duplicates only in previews. read_terminal returns exact lines.
    static func automaticOutput(_ text: String) -> String {
        condensed(text.components(separatedBy: "\n")).map(\.text).joined(separator: "\n")
    }
    /// Each line kept, with the place it starts at in `lines`.
    private static func condensed(_ lines: [String]) -> [(text: String, at: Int)] {
        var result: [(text: String, at: Int)] = [], i = 0
        while i < lines.count {
            var end = i + 1
            while end < lines.count, lines[i].utf8.elementsEqual(lines[end].utf8) { end += 1 }
            let count = end - i
            let marker = "[Meldryn: previous line repeated \(count - 1) more times]"
            if count > 1, (lines[i].utf8.count + 1) * (count - 1) > marker.utf8.count + 1 {
                result.append((lines[i], i))
                result.append((marker, i + 1))
            } else {
                for n in i..<end { result.append((lines[n], n)) }
            }
            i = end
        }
        return result
    }

    /// What a command printed: all of it when short, else its start and its end, with how to get the rest.
    /// `gone`: how many of its first lines the tab has already dropped.
    static func preview(_ lines: [String], gone: Int = 0) -> String {
        var kept = condensed(lines)
        if kept.reduce(0, { $0 + $1.text.utf8.count + 1 }) > 8_000 {
            func fit(_ rows: some Sequence<(text: String, at: Int)>, _ room: Int) -> Int {
                var room = room, n = 0
                for row in rows { room -= row.text.utf8.count + 1; if room < 0 { break }; n += 1 }
                return n
            }
            let head = fit(kept, 2_000), tail = fit(kept.reversed(), 5_800)
            let from = kept[head].at, to = tail > 0 ? kept[kept.count - tail].at : lines.count
            kept.replaceSubrange(head..<(kept.count - tail), with: [("[Meldryn: \(to - from) lines left out. read_terminal with lines: \(lines.count - from) shows them.]", from)])
        }
        if gone > 0 { kept.insert(("[Meldryn: the first \(gone) lines are no longer in the tab. Send long output to a file to keep it all.]", 0), at: 0) }
        return kept.map(\.text).joined(separator: "\n")
    }

    static func call(_ name: String, _ input: [String: Any], in s: Session, done: @escaping (ToolResult) -> Void) {
        let agent = s.who
        let set = set(for: s)
        switch name {
        case "run_in_terminal":
            let cmd = (input["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { return done(.fail("No command.")) }
            let t = pick(input["tab"] as? String, in: s, agent: agent, forCommand: true)
            t.by = agent
            let wait = min(120, max(1, (input["wait_seconds"] as? Double) ?? (input["wait_seconds"] as? Int).map(Double.init) ?? 20))
            // A new shell prints its prompt first; give it a moment.
            func whenReady(_ tries: Int, _ go: @escaping @MainActor () -> Void) {
                if tries == 0 || (t.lines.count > 0 && t.atPrompt && Date().timeIntervalSince(t.lastOutput) > 0.4) { return go() }
                later(0.1) { whenReady(tries - 1, go) }
            }
            // Something is already running here: typing into it would go to that, not the shell.
            if t.lines.count > 0, !t.atPrompt, Date().timeIntervalSince(t.opened) > 5, input["tab"] as? String != nil || set.tabs.count > 8 {
                return done(.fail("“\(t.title)” is still running something. Use another tab (tab: \"new\"), read_terminal to see it, or send_keys ctrl-c to stop it."))
            }
            whenReady(50) {
                let before = max(0, t.lines.count - 1) + t.origin.lines
                t.view.send(txt: cmd + "\r")
                let began = Date()
                var promptSince: Date?
                @MainActor func check() {
                    let quiet = Date().timeIntervalSince(t.lastOutput)
                    let elapsed = Date().timeIntervalSince(began)
                    // Done is when the shell has the terminal back, not when it goes quiet: a slow command is quiet too.
                    promptSince = t.atPrompt ? promptSince ?? Date() : nil
                    let done_ = promptSince.map { Date().timeIntervalSince($0) > 0.35 } ?? false
                    if (elapsed > 0.5 && done_ && quiet > 0.3) || elapsed > wait || t.exited {
                        let all = t.lines, now = t.origin
                        var from = before - now.lines
                        if from >= all.count { from = now.screen - now.lines }   // it cleared the screen
                        let out = Array(all.dropFirst(max(0, from)))
                        let still = !done_ && !t.exited
                        done(ToolResult(text: "In tab “\(t.title)”:\n" + preview(out, gone: max(0, -from)) + (still ? "\n\n(Still running after \(Int(wait))s. It keeps running in the tab; read_terminal shows more later.)" : "")))
                    } else {
                        later(0.1, check)
                    }
                }
                later(0.3, check)
            }
        case "read_terminal":
            guard !set.tabs.isEmpty else { return done(ToolResult(text: "No terminal tabs open in this chat.")) }
            let t = pick(input["tab"] as? String, in: s, agent: agent)
            let n = max(1, min(2000, (input["lines"] as? Int) ?? 80))
            done(ToolResult(text: "Tab “\(t.title)”\(t.exited ? " (its shell has exited)" : ""):\n" + t.lines.suffix(n).joined(separator: "\n")))
        case "list_terminal_tabs":
            done(ToolResult(text: set.tabs.isEmpty ? "No terminal tabs open in this chat." : set.tabs.map { t in
                "- \(t.title)\(t.id == set.tab?.id ? " (current)" : "")\(t.exited ? " (exited)" : "")"
            }.joined(separator: "\n")))
        case "send_keys":
            let t = pick(input["tab"] as? String, in: s, agent: agent)
            let k = input["keys"] as? String ?? ""
            let special = ["ctrl-c": "\u{03}", "ctrl-d": "\u{04}", "enter": "\r", "tab": "\t", "escape": "\u{1b}"]
            t.view.send(txt: special[k.lowercased()] ?? k)
            later(0.8) { done(ToolResult(text: "Sent. Last lines:\n" + automaticOutput(t.lines.suffix(20).joined(separator: "\n")))) }
        default:
            done(.fail("Unknown terminal tool \(name)."))
        }
    }
}

// MARK: The pane

/// The chat's terminal tabs, in the side panel.
struct TerminalPane: View {
    let session: Session

    var body: some View {
        let set = Terminals.set(for: session)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(set.tabs) { t in
                    let on = t.id == set.tab?.id
                    HStack(spacing: 6) {
                        if let by = t.by { Avatar(provider: Provider.named(by), size: 12) }
                        Text(t.title).font(on ? Fonts.smallStrong : Fonts.small).foregroundStyle(on ? Palette.text : Palette.text2)
                        if t.exited { Text("ended").font(Fonts.small).foregroundStyle(Palette.text3) }
                        if on {
                            Button {
                                if !t.exited && !t.atPrompt {
                                    let alert = NSAlert()
                                    alert.messageText = "Close the running terminal?"
                                    alert.informativeText = "This will stop the command in this tab."
                                    alert.addButton(withTitle: "Keep open")
                                    alert.addButton(withTitle: "Close terminal")
                                    guard alert.runModal() == .alertSecondButtonReturn else { return }
                                }
                                Terminals.close(t, in: session)
                            } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.text3) }
                                .buttonStyle(.plain).help("Close this tab and its shell")
                        }
                    }
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(on ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onTapGesture { set.current = t.id }
                }
                Button { Terminals.newTab(in: session) } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.text2).frame(width: 24, height: 24)
                }
                .buttonStyle(.plain).help("New tab")
                Spacer()
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(Palette.sidebar)
            if let t = set.tab {
                WebHost(web: t.view).id(t.id).frame(maxHeight: .infinity)
                    .padding(.leading, 12).padding(.top, 8)
                    .background(Color(nsColor: t.view.nativeBackgroundColor))
            }
        }
        .onAppear { if set.tabs.isEmpty { Terminals.newTab(in: session) } }
    }
}

/// Runs `f` on the main thread after `seconds`.
func later(_ seconds: Double, _ f: @escaping @MainActor () -> Void) {
    Task { @MainActor in
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        f()
    }
}
