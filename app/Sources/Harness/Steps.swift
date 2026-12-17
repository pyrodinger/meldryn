import AppKit
import SwiftUI

/// The work behind a reply, folded the way Claude Code folds it: how long it thought,
/// then one line counting what it did. Open either to see the detail.
struct WorkSummary: View {
    let steps: [Step]
    let thoughtSeconds: Int?
    let thinking: String?
    var live = false
    @StateObject private var openThought = Box(false)
    @StateObject private var openSteps = Box(false)

    private var work: [Step] { steps.filter { $0.kind != .browser && $0.kind != .computer } }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let secs = thoughtSeconds, secs > 0 {
                FoldRow(icon: "brain", label: Text("Thought for \(Self.duration(secs))"), open: openThought.value, canOpen: thinking != nil) {
                    openThought.value.toggle()
                }
                if openThought.value, let thinking {
                    Text(thinking).font(Fonts.small).foregroundStyle(Palette.text3).lineHeight(12, 16)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 12).padding(.trailing, 8).padding(.bottom, 4)
                }
            }
            if !work.isEmpty {
                FoldRow(icon: Self.icon(Self.dominant(work)), label: Text(Self.count(work)) + EditCards.delta(EditCards.total(work.filter(\.done))), open: openSteps.value,
                        canOpen: true) {
                    openSteps.value.toggle()
                }
                if openSteps.value {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(work) { StepRow(step: $0, live: live) }
                    }
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Palette.border).frame(width: 1).padding(.leading, 2) }
                }
            }
        }
    }

    static func duration(_ s: Int) -> String { s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s" }

    /// "Read 3 files · ran 2 commands · edited 1 file"
    static func count(_ steps: [Step]) -> String {
        // One step says what it was: "Used the bro skill · Restate…", "Read pricing.html".
        if steps.count == 1, let s = steps.first {
            return s.kind == .skill ? s.title + (s.detail.map { " · \($0)" } ?? "") : s.title
        }
        func n(_ k: Step.Kind) -> Int { steps.filter { $0.kind == k }.count }
        let edited = Set(steps.filter { $0.kind == .edit }.map { $0.detail ?? $0.id }).count
        let searches = steps.filter { $0.tool == "WebSearch" }.count
        let pages = steps.filter { $0.tool == "WebFetch" }.count
        var parts: [String] = []
        func add(_ c: Int, _ one: String, _ many: String) { if c > 0 { parts.append("\(c) " + (c == 1 ? one : many)) } }
        if n(.read) > 0 { parts.append("read \(n(.read)) " + (n(.read) == 1 ? "file" : "files")) }
        if n(.search) > 0 { parts.append("searched \(n(.search)) " + (n(.search) == 1 ? "time" : "times")) }
        if n(.command) > 0 { parts.append("ran \(n(.command)) " + (n(.command) == 1 ? "command" : "commands")) }
        if edited > 0 { parts.append("edited \(edited) " + (edited == 1 ? "file" : "files")) }
        if searches > 0 { parts.append("searched the web" + (searches > 1 ? " \(searches) times" : "")) }
        if pages > 0 { parts.append("read \(pages) " + (pages == 1 ? "page" : "pages")) }
        if n(.helper) > 0 { parts.append("used \(n(.helper)) " + (n(.helper) == 1 ? "helper" : "helpers")) }
        if n(.skill) > 0 { parts.append("used \(n(.skill)) " + (n(.skill) == 1 ? "skill" : "skills")) }
        if n(.ask) > 0 { parts.append("asked \(n(.ask)) " + (n(.ask) == 1 ? "question" : "questions")) }
        if steps.contains(where: { $0.tool == "ExitPlanMode" }) { parts.append("made a plan") }
        // "used Figma 5 times": a connection goes by its name.
        var apps: [(name: String, times: Int)] = [], plain = 0
        for s in steps where s.kind == .other {
            guard let app = app(s.tool) else { plain += 1; continue }
            if let i = apps.firstIndex(where: { $0.name == app }) { apps[i].times += 1 } else { apps.append((app, 1)) }
        }
        for a in apps { parts.append("used \(a.name)" + (a.times > 1 ? " \(a.times) times" : "")) }
        if plain > 0 { parts.append("\(plain) other " + (plain == 1 ? "step" : "steps")) }
        let s = parts.joined(separator: " · ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    /// The connection behind a tool, as people say it: "mcp__codex_apps__figma.use_figma" and
    /// "mcp__claude_ai_Figma__get_screenshot" are both Figma. Nil for the models' own tools.
    static func app(_ tool: String) -> String? {
        let p = tool.components(separatedBy: "__")
        guard p.count >= 3, p[0] == "mcp" else { return nil }
        var name = p[1]
        if name == "codex_apps", let dot = p[2].firstIndex(of: ".") { name = String(p[2][..<dot]) }
        for lead in ["claude_ai_", "plugin_"] where name.hasPrefix(lead) { name = String(name.dropFirst(lead.count)) }
        name = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        return name == name.lowercased() ? name.capitalized : name
    }

    static func dominant(_ steps: [Step]) -> Step.Kind {
        for k in [Step.Kind.edit, .command, .web, .plan, .read, .search, .ask, .helper, .skill] where steps.contains(where: { $0.kind == k }) { return k }
        return .other
    }

    static func icon(_ k: Step.Kind) -> String {
        switch k {
        case .read: "doc.text"
        case .search: "magnifyingglass"
        case .command: "terminal"
        case .edit: "pencil.line"
        case .web: "globe"
        case .browser: "safari"
        case .computer: "desktopcomputer"
        case .helper: "person.2"
        case .ask: "questionmark.bubble"
        case .plan: "list.bullet.clipboard"
        case .page: "macwindow"
        case .skill: "sparkles"
        case .other: "wrench.and.screwdriver"
        }
    }
}

/// A line you can open: icon, words, chevron.
private struct FoldRow: View {
    let icon: String
    let label: Text
    let open: Bool
    var canOpen = true
    let action: () -> Void
    @StateObject private var hover = Box(false)

    var body: some View {
        Button(action: action) {
            // A quiet line, the way Claude and Codex show work between paragraphs.
            HStack(spacing: 6) {
                if canOpen {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(open ? 90 : 0))
                        .foregroundStyle(Palette.text3).frame(width: 12)
                }
                label.font(Fonts.small).monospacedDigit().foregroundStyle(hover.value ? Palette.text2 : Palette.text3).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canOpen)
        .onHover { hover.value = $0 }
    }
}

/// One step: what it did, how it went, and its output when you open it.
struct StepRow: View {
    let step: Step
    var live = false
    @StateObject private var open = Box(false)
    @StateObject private var all = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { if step.output != nil || step.detail != nil { open.value.toggle() } } label: {
                HStack(spacing: 8) {
                    if live && !step.done { Spinner(size: 12).frame(width: 12, height: 12) }
                    else { Image(systemName: WorkSummary.icon(step.kind)).font(.system(size: 11)).foregroundStyle(Palette.text2).frame(width: 12) }
                    title.lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    trailing
                }
                .padding(.horizontal, 8).frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open.value { detail.padding(.leading, 28).padding(.bottom, 8) }
        }
    }

    private var title: some View {
        if step.kind == .command, let cmd = step.detail, cmd.count <= 60, !cmd.contains("\n") {
            return Text("Ran ").font(Fonts.small).foregroundColor(Palette.text2)
                + Text(cmd).font(Fonts.mono).foregroundColor(Palette.text)
        }
        return Text(step.title).font(Fonts.small).foregroundColor(Palette.text2)
    }

    @ViewBuilder private var trailing: some View {
        if step.failed {
            Text(step.kind == .command ? "failed" : "didn’t work").font(Fonts.small).foregroundStyle(Palette.red)
        } else if step.kind == .edit, let a = step.added {
            HStack(spacing: 8) {
                Text("+\(a)").font(Fonts.small).foregroundStyle(Palette.green).monospacedDigit()
                Text("−\(step.removed ?? 0)").font(Fonts.small).foregroundStyle(Palette.red).monospacedDigit()
            }
        } else if step.kind == .command && step.done {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.green)
        } else if step.kind == .web, let n = step.urls?.count, n > 0, step.tool == "WebSearch" {
            Text("\(n) " + (n == 1 ? "result" : "results")).font(Fonts.small).foregroundStyle(Palette.text3)
        }
    }

    @ViewBuilder private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if step.kind == .edit, let diff = step.diff, !diff.isEmpty {
                DiffView(diff: diff).clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
            } else if let d = step.detail, step.kind != .read || step.output == nil {
                Text(d).font(step.kind == .command ? Fonts.mono : Fonts.small).foregroundStyle(Palette.text2)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let out = step.output?.trimmingCharacters(in: .whitespacesAndNewlines), !out.isEmpty, step.kind != .read, step.kind != .edit, step.kind != .page {
                let lines = out.components(separatedBy: "\n")
                VStack(alignment: .leading, spacing: 4) {
                    Text(all.value ? out : lines.prefix(6).joined(separator: "\n"))
                        .font(Fonts.mono).foregroundStyle(Palette.text2).lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if lines.count > 6 {
                        Button(all.value ? "Show less" : "Show all \(lines.count) lines") { all.value.toggle() }
                            .buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
            }
            if let urls = step.urls, step.tool == "WebSearch" { Sources(urls: urls) }
        }
    }
}

/// Files the reply changed, one card each, with lines added and removed. Open shows the file.
struct EditCards: View {
    let steps: [Step]

    struct Totals {
        let files: Int
        let added: Int
        let removed: Int
        let reported: Bool
    }

    static func total(_ steps: [Step]) -> Totals {
        var paths = Set<String>()
        var added = 0, removed = 0
        var complete = true
        for step in steps where step.kind == .edit && !step.failed {
            paths.insert(step.detail ?? step.title)
            if let a = step.added, let r = step.removed {
                added += a
                removed += r
            } else { complete = false }
        }
        return Totals(files: paths.count, added: added, removed: removed, reported: complete && !paths.isEmpty)
    }

    static func delta(_ total: Totals) -> Text {
        guard total.reported else { return Text("") }
        return Text(" · ") + Text("+\(total.added)").foregroundColor(Palette.green)
            + Text(" ") + Text("−\(total.removed)").foregroundColor(Palette.red)
    }

    static func activity(_ steps: [Step]) -> Text {
        let total = total(steps)
        let others = steps.filter { $0.kind != .edit || $0.failed }
        let failed = others.filter(\.failed).count
        var line = Text("")
        if total.files > 0 {
            line = Text(total.files == 1 ? "1 file changed" : "\(total.files) files changed")
            line = line + delta(total)
        }
        guard !others.isEmpty else { return total.files == 0 ? Text("Details") : line }
        if total.files > 0 { line = line + Text(" · ") }
        if failed > 0 { return line + Text("\(failed) failed") }
        let noun = others.allSatisfy { $0.kind == .command } ? "command" : "step"
        return line + Text("\(others.count) \(noun)" + (others.count == 1 ? "" : "s"))
    }

    private var files: [(path: String, added: Int, removed: Int, diff: String)] {
        var order: [String] = []
        var totals: [String: (Int, Int, [String])] = [:]
        for s in steps where s.kind == .edit && !s.failed {
            let p = s.detail ?? s.title
            if totals[p] == nil { order.append(p) }
            let t = totals[p] ?? (0, 0, [])
            totals[p] = (t.0 + (s.added ?? 0), t.1 + (s.removed ?? 0), t.2 + [s.diff].compactMap { $0 })
        }
        return order.map { ($0, totals[$0]!.0, totals[$0]!.1, totals[$0]!.2.joined(separator: "\n…\n")) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(files, id: \.path) { f in EditCard(path: f.path, added: f.added, removed: f.removed, diff: f.diff) }
        }
    }
}

/// One edited file: name, +/− counts, Open. Click it to see the change.
private struct EditCard: View {
    let path: String, added: Int, removed: Int, diff: String
    @StateObject private var open = Box(false)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "doc").font(.system(size: 13)).foregroundStyle(Palette.text2)
                VStack(alignment: .leading, spacing: 0) {
                    Text((path as NSString).lastPathComponent).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    Text((path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(Fonts.small).foregroundStyle(Palette.text3).lineLimit(1).truncationMode(.head)
                }
                Spacer()
                Text("+\(added)").font(Fonts.smallStrong).foregroundStyle(Palette.green).monospacedDigit()
                Text("−\(removed)").font(Fonts.smallStrong).foregroundStyle(Palette.red).monospacedDigit()
                QuietButton(icon: nil, label: "Open", color: Palette.text) {
                    PictureViewer.show(URL(fileURLWithPath: path))
                }
                .disabled(!FileManager.default.fileExists(atPath: path))
                if !diff.isEmpty {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text3)
                        .rotationEffect(.degrees(open.value ? 180 : 0))
                }
            }
            .padding(.leading, 12).padding(.trailing, 8).frame(minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture { if !diff.isEmpty { open.value.toggle() } }
            if open.value {
                Rectangle().fill(Palette.border).frame(height: 1)
                DiffView(diff: diff)
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
    }
}

/// The pages a reply drew on, as chips. Click to open in your browser.
struct Sources: View {
    let urls: [String]
    @StateObject private var all = Box(false)

    var body: some View {
        let shown = all.value ? urls : Array(urls.prefix(5))
        Flow(spacing: 8) {
            ForEach(Array(shown.enumerated()), id: \.offset) { i, u in
                if let url = URL(string: u) {
                    Button { NSWorkspace.shared.open(url) } label: {
                        HStack(spacing: 8) {
                            Text("\(i + 1)").font(Fonts.smallStrong).foregroundStyle(Palette.text3)
                            Text((url.host() ?? u).replacingOccurrences(of: "www.", with: "")).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(1)
                        }
                        .padding(.horizontal, 12).frame(height: 28)
                        .background(Palette.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(Palette.border))
                    }
                    .buttonStyle(.plain).hand()
                    .help(u)
                }
            }
            if urls.count > 5 && !all.value {
                Button("+\(urls.count - 5) more") { all.value = true }
                    .buttonStyle(.plain).font(Fonts.small).foregroundStyle(Palette.accent)
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(Palette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.border))
            }
        }
    }
}

/// Browser or computer use: one card with the latest screenshot and every step in plain words.
/// Outlined while it works, with Stop always there.
struct ControlCard: View {
    @Environment(AppModel.self) private var model
    let steps: [Step]
    var live = false
    var stop: (() -> Void)?
    @StateObject private var open = Box(false)
    @StateObject private var big = Box(false)
    @StateObject private var hover = Box(false)

    private var browser: Bool { steps.contains { $0.kind == .browser } }
    private var shot: String? { steps.last(where: { $0.image != nil })?.image }
    private var where_: String? {
        steps.compactMap { $0.urls?.first ?? (($0.detail).flatMap { URL(string: $0)?.host() }) }.last
            .flatMap { URL(string: $0)?.host() ?? $0 }
    }
    private var title: String { where_.map { $0.replacingOccurrences(of: "www.", with: "") } ?? (browser ? "Browser" : "Your Mac") }
    private var status: String {
        if live { return steps.last(where: { !$0.done })?.title ?? steps.last?.title ?? "Working" }
        return "\(steps.count) " + (steps.count == 1 ? "step" : "steps")
    }

    /// A small card, like Claude's: what it's looking at, a live thumbnail, and buttons to open the
    /// page in the panel or full size. The panel never opens on its own.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                Group {
                    if let shot, let img = NSImage(contentsOfFile: shot) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Palette.surface2.overlay(Image(systemName: browser ? "globe" : "desktopcomputer").font(.system(size: 20)).foregroundStyle(Palette.text3))
                    }
                }
                .frame(width: 160, height: 100, alignment: .top)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
                .onTapGesture { if browser { model.openPanel(.browser) } else { big.value = true } }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        if live { Spinner(size: 12).frame(width: 12, height: 12) }
                        else { Image(systemName: browser ? "globe" : "desktopcomputer").font(.system(size: 13)).foregroundStyle(Palette.text2) }
                        Text(title).font(Fonts.bodyStrong).foregroundStyle(Palette.text).lineLimit(1)
                    }
                    Button { open.value.toggle() } label: {
                        HStack(spacing: 6) {
                            Text(status).font(Fonts.small).foregroundStyle(hover.value ? Palette.text : Palette.text2).lineLimit(1)
                            Image(systemName: open.value ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(Palette.text3)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hover.value = $0 }
                    if live, let stop {
                        Button(action: stop) {
                            Text("Stop").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                                .padding(.horizontal, 8).frame(height: 24)
                                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain).padding(.top, 4)
                    }
                }
                .frame(maxHeight: 100)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    if browser, let u = steps.compactMap({ $0.urls?.first }).last, let url = URL(string: u) {
                        icon("arrow.up.right", help: "Open in your web browser") { NSWorkspace.shared.open(url) }
                    }
                    icon("arrow.up.left.and.arrow.down.right", help: browser ? "Open the browser" : "Show it bigger") {
                        if browser { model.openPanel(.browser) } else { big.value = true }
                    }
                }
            }
            .padding(12)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.border))
            if open.value {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(steps) { StepRow(step: $0, live: live) }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Palette.border).frame(width: 1).padding(.leading, 2) }
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .sheet(isPresented: $big.value) { BigView(browser: browser, shot: shot, title: title) { big.value = false } }
    }

    private func icon(_ name: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 13)).foregroundStyle(Palette.text2)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }

    /// The page live (or the last picture of the screen), big.
    private struct BigView: View {
        @Environment(AppModel.self) private var model
        let browser: Bool
        let shot: String?
        let title: String
        let close: () -> Void
        var body: some View {
            VStack(spacing: 0) {
                HStack {
                    Text(title).font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                    Spacer()
                    Button("Done", action: close).keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 16).frame(height: 44)
                Rectangle().fill(Palette.border).frame(height: 1)
                if browser, let s = model.selected { WebHost(web: Browser.tab(for: s).web) }
                else if let shot, let img = NSImage(contentsOfFile: shot) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fit) }
            }
            .frame(width: 1100, height: 760)
            .background(Palette.bg)
        }
    }
}

// MARK: - A reply in the order it happened

/// A reply's words and the tool work between them, in order: a paragraph, a quiet line for
/// what it did next, the next paragraph. Older replies without positions show their work first.
struct ReplyBody: View {
    let text: String
    let steps: [Step]
    var thoughtSeconds: Int? = nil
    var thinking: String? = nil
    var live = false
    var stop: (() -> Void)? = nil

    enum Piece { case text(String), work([Step]) }

    var body: some View {
        let pieces = Self.pieces(text, steps)
        VStack(alignment: .leading, spacing: 8) {
            if let secs = thoughtSeconds, secs > 0 {
                WorkSummary(steps: [], thoughtSeconds: secs, thinking: thinking, live: live)
            }
            ForEach(Array(pieces.enumerated()), id: \.offset) { i, piece in
                switch piece {
                case let .text(t):
                    if live && i == pieces.count - 1 { StreamingMarkdown(text: t) } else { MarkdownView(text: t).equatable() }
                case let .work(group):
                    WorkGroup(steps: group, live: live && i == pieces.count - 1, stop: stop)
                }
            }
        }
    }

    /// Splits the text where steps happened. A split never lands inside a code block.
    static func pieces(_ text: String, _ steps: [Step]) -> [Piece] {
        guard !steps.isEmpty else { return text.isEmpty ? [] : [.text(text)] }
        let chars = Array(text)
        func safe(_ p: Int) -> Int {
            var p = max(0, min(p, chars.count))
            let before = String(chars[..<p])
            if before.components(separatedBy: "```").count % 2 == 0 {   // inside a fence: move past its end
                let rest = String(chars[p...])
                if let close = rest.range(of: "```") {
                    let after = rest[close.upperBound...]
                    let eol = after.firstIndex(of: "\n").map { rest.distance(from: rest.startIndex, to: $0) } ?? rest.count
                    p += eol
                } else { p = chars.count }
            }
            return p
        }
        let placed = steps.enumerated().map { (i, s) in (pos: safe(s.at ?? 0), order: i, step: s) }
            .sorted { $0.pos != $1.pos ? $0.pos < $1.pos : $0.order < $1.order }
        var out: [Piece] = []
        var cursor = 0
        var group: [Step] = []
        func flushText(to p: Int) {
            let t = String(chars[cursor..<p]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty {
                if !group.isEmpty { out.append(.work(group)); group = [] }
                out.append(.text(t))
            }
            cursor = p
        }
        for item in placed {
            flushText(to: item.pos)
            group.append(item.step)
        }
        flushText(to: chars.count)
        if !group.isEmpty { out.append(.work(group)) }
        return out
    }
}

/// One run of tool work: a quiet line you can open, and the page or screen card when there is one.
private struct WorkGroup: View {
    let steps: [Step]
    var live = false
    var stop: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if steps.contains(where: { $0.kind != .browser && $0.kind != .computer }) {
                WorkSummary(steps: steps, thoughtSeconds: nil, thinking: nil, live: live)
            }
            let control = steps.filter { $0.kind == .browser || $0.kind == .computer }
            if !control.isEmpty { ControlCard(steps: control, live: live, stop: stop) }
            ForEach(steps.filter { $0.kind == .page && $0.detail != nil }) { PageCard(step: $0) }
        }
    }
}
