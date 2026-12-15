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

    /// Everything in the shell's history, as plain lines, without the empty rows below the cursor.
    var lines: [String] {
        let text = String(decoding: view.getBufferAsData(kind: .normal, encoding: .utf8), as: UTF8.self)
        var l = text.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\u{0}", with: "") }
        while let last = l.last, last.trimmingCharacters(in: .whitespaces).isEmpty { l.removeLast() }
        return l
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

    static func close(_ t: TermTab, in s: Session) {
        let set = set(for: s)
        t.view.terminate()
        set.tabs.removeAll { $0.id == t.id }
        if set.current == t.id { set.current = set.tabs.last?.id }
        if set.tabs.isEmpty { set.open = false }
    }

    nonisolated static let instructions = "Meldryn’s terminal: shell tabs in this chat's folder, shown under the chat, which the user sees and can type in. Use it for things the user should watch or that keep running, like dev servers. Each tab keeps its shell between calls."

    nonisolated static let tools: [[String: Any]] = [
        Browser.tool("run_in_terminal", "Type a command into a terminal tab and press Enter. Waits until the output goes quiet (or wait_seconds) and returns what it printed. Long-running commands, like dev servers, keep running in the tab.",
                     ["command": ["type": "string"], "tab": ["type": "string", "description": "A tab's name; leave out for the current one, or 'new' for a new tab"],
                      "wait_seconds": ["type": "number", "description": "How long to wait at most, 1 to 120. Default 20."]], ["command"]),
        Browser.tool("read_terminal", "The last lines of a terminal tab, as the user sees them.",
                     ["tab": ["type": "string"], "lines": ["type": "number", "description": "How many lines, default 80"]], []),
        Browser.tool("list_terminal_tabs", "The terminal tabs in this chat, and which is current.", [:], []),
        Browser.tool("send_keys", "Send keys to a tab: text as typed, or ctrl-c to stop what's running, or enter.",
                     ["keys": ["type": "string", "description": "Text, or one of ctrl-c, ctrl-d, enter, tab, escape"], "tab": ["type": "string"]], ["keys"]),
    ]

    private static func pick(_ name: String?, in s: Session, agent: String) -> TermTab {
        let set = set(for: s)
        if let name, name == "new" { return newTab(in: s, title: agent, by: agent) }
        if let name, !name.isEmpty, let t = set.tabs.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) { set.current = t.id; return t }
        if let t = set.tab, !t.exited { return t }
        return newTab(in: s, title: agent, by: agent)
    }

    static func call(_ name: String, _ input: [String: Any], in s: Session, done: @escaping (ToolResult) -> Void) {
        let agent = s.provider.agent
        let set = set(for: s)
        switch name {
        case "run_in_terminal":
            let cmd = (input["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { return done(.fail("No command.")) }
            let t = pick(input["tab"] as? String, in: s, agent: agent)
            t.by = agent
            let wait = min(120, max(1, (input["wait_seconds"] as? Double) ?? (input["wait_seconds"] as? Int).map(Double.init) ?? 20))
            // A new shell prints its prompt first; give it a moment.
            let start = Date().timeIntervalSince(t.lastOutput) > 0.6 && t.lines.count > 0 ? 0.0 : 0.8
            later(start) {
                let before = max(0, t.lines.count - 1)
                t.view.send(txt: cmd + "\r")
                let began = Date()
                @MainActor func check() {
                    let quiet = Date().timeIntervalSince(t.lastOutput)
                    let elapsed = Date().timeIntervalSince(began)
                    if (elapsed > 0.5 && quiet > 1.2) || elapsed > wait || t.exited {
                        let out = t.lines.dropFirst(before).joined(separator: "\n")
                        let still = quiet <= 1.2 && !t.exited
                        done(ToolResult(text: "In tab “\(t.title)”:\n" + String(out.suffix(8000)) + (still ? "\n\n(Still running after \(Int(wait))s. It keeps running in the tab; read_terminal shows more later.)" : "")))
                    } else {
                        later(0.2, check)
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
            later(0.8) { done(ToolResult(text: "Sent. Last lines:\n" + t.lines.suffix(20).joined(separator: "\n"))) }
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
                        if let by = t.by { Avatar(provider: by == "GPT" ? .openai : by == "Grok" ? .grok : .claude, size: 12) }
                        Text(t.title).font(on ? Fonts.smallStrong : Fonts.small).foregroundStyle(on ? Palette.text : Palette.text2)
                        if t.exited { Text("ended").font(Fonts.small).foregroundStyle(Palette.text3) }
                        if on {
                            Button { Terminals.close(t, in: session) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.text3) }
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
