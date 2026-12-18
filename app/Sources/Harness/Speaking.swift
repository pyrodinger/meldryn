import AppKit
import SwiftUI

extension Provider {
    var nameTint: Color {
        tint
    }
}

extension ModelChoice {
    /// A model's own name, without its company: "GPT 6.3 Astra" → "Astra 6.3", "Opus 5.5", "Grok 4.7".
    static func short(named full: String) -> String {
        let words = full.split(separator: " ")
        guard words.first?.uppercased() == "GPT" else { return full }
        let own = words.dropFirst().filter { !($0.first?.isNumber ?? false) }
        let version = words.dropFirst().filter { $0.first?.isNumber ?? false }
        return own.isEmpty ? full : (own + version).joined(separator: " ")
    }

    static func short(_ id: String) -> String {
        if Provider.of(id) == .claude, let known = versions[id] { return known }
        if id.hasPrefix("claude-") { return displayName(id, fallback: id) }
        return short(named: displayName(nil, fallback: id))
    }

    /// The word you'd tag it with: "Opus" for "Opus 5.5".
    static func family(_ id: String) -> String { String(short(id).split(separator: " ").first ?? "") }

    /// "opus" → "Opus 5.5": Claude Code says which version an alias is each time it starts.
    private static var versions = UserDefaults.standard.dictionary(forKey: "claudeVersions") as? [String: String] ?? [:]
    static func learn(_ alias: String, is full: String?) {
        guard Provider.of(alias) == .claude, !alias.hasPrefix("claude-"), let full, full.hasPrefix("claude-") else { return }
        let name = displayName(full, fallback: alias)
        guard name.lowercased().hasPrefix(alias.lowercased()), versions[alias] != name else { return }
        versions[alias] = name
        UserDefaults.standard.set(versions, forKey: "claudeVersions")
    }
}

extension Member {
    /// Everything this member answers to after an "@".
    var tags: [String] {
        var out: [String] = []
        for n in [name, ModelChoice.family(model), provider.agent, provider.name, ModelChoice.displayName(nil, fallback: model), role.name]
        where !n.isEmpty && !out.contains(n) { out.append(n) }
        return out
    }
    /// Whether a text tags this member: "@Opus", "@Opus 5.5", "@Opus5.5", "@Claude".
    static func tagged(_ names: [String], in text: String) -> Bool {
        guard text.contains("@") else { return false }
        return names.contains { n in
            Set([n, n.replacingOccurrences(of: " ", with: "")]).contains {
                text.range(of: "@" + NSRegularExpression.escapedPattern(for: $0) + #"(?![A-Za-z0-9])"#, options: [.regularExpression, .caseInsensitive]) != nil
            }
        }
    }
}

extension Session {
    /// The last thing in the chat is a reply that failed.
    var didntAnswer: Bool { !isWorking && messages.last { $0.author != .notice }?.error != nil }
    /// Stuck until you answer: a permission, a question, a plan to check.
    var needsYou: Bool { if case .needsYou = TeamStatus.now(self) { return true }; return false }
    /// The model you're talking to, by its own name.
    var who: String { ModelChoice.short(model) }
}

struct Spoken<Content: View>: View {
    let provider: Provider
    let name: String
    let role: String
    var date: Date? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(provider: provider, size: 24)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    ModelName(name: name, provider: provider, size: 14)
                    if !role.isEmpty {
                        Text(role).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                    }
                }
                .frame(height: 24)
                .help([name, role, date?.formatted(date: .omitted, time: .shortened) ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                .accessibilityElement(children: .combine)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The top row of the message bar: who is working on what, who's next, what needs you, or that nobody is working.
struct TeamStatus: View {
    @Environment(AppModel.self) private var model
    let session: Session

    enum Now: Equatable { case needsYou(String), plan, paused, working, nothing }

    static func now(_ s: Session) -> Now {
        let side = s.sideRuns.first { !$0.approvals.isEmpty || !$0.questions.isEmpty }
        if !s.approvals.isEmpty { return .needsYou("\(s.who) needs your OK") }
        if !s.questions.isEmpty { return .needsYou("\(s.who) has a question for you") }
        if !s.plans.isEmpty { return .needsYou("\(s.who) has a plan for you to check") }
        if let side { return .needsYou("\(ModelChoice.short(side.model)) \(side.approvals.isEmpty ? "has a question for you" : "needs your OK")") }
        if s.isWorking || !s.sideRuns.isEmpty { return .working }
        if s.plan?.phase == .proposed { return .plan }
        if s.plan?.phase == .paused { return .paused }
        return .nothing
    }

    /// The row holds Stop while a team works; otherwise it sits by Send.
    static func hasStop(_ s: Session) -> Bool { s.isCollab && s.isWorking && now(s) == .working }

    var body: some View {
        let now = Self.now(session)
        if session.isCollab && now != .nothing || needsYou(now) {
            HStack(spacing: 8) {
                switch now {
                case let .needsYou(what):
                    dot(Palette.amber)
                    Text(what).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    button("Show") { let id = session.approvals.first?.id ?? session.questions.first?.id ?? session.plans.first?.id
                        NotificationCenter.default.post(name: id == nil ? .scrollChatToEnd : .jumpToRequest, object: id) }
                case .plan:
                    dot(Palette.amber)
                    Text("The plan is ready to start").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    button("Start") { model.startPlan(session) }
                case .paused:
                    dot(Palette.text3)
                    Text("Nobody is working · the plan is paused").font(Fonts.small).foregroundStyle(Palette.text2)
                    button("Resume") { model.startPlan(session) }
                case .working: working
                case .nothing: EmptyView()
                }
                if now != .working { Spacer(minLength: 0) }
                if Self.hasStop(session) {
                    Button { NotificationCenter.default.post(name: .stopCurrentReply, object: session.id) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "stop.fill").font(.system(size: 8, weight: .bold))
                            Text("Stop").font(Fonts.smallStrong)
                        }
                        .foregroundStyle(Palette.text).padding(.horizontal, 8).frame(height: 24)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.borderStrong))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Stop (esc)")
                    .disabled(PictureViewer.shared.isOpen)
                }
            }
            .lineLimit(1)
            .padding(.leading, 14).padding(.trailing, 6).frame(height: 36)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.border).frame(height: 1) }
        }
    }

    private func needsYou(_ n: Now) -> Bool { if case .needsYou = n { return true }; return false }

    private func verb(_ id: String) -> String {
        switch session.members.first(where: { $0.model == id }) {
        case let m? where m.once: "is answering"
        case let m? where m.role == .builder: "is building"
        case let m? where m.role == .reviewer: "is checking"
        default: "is working"
        }
    }

    @ViewBuilder private var working: some View {
        if case let .working(since, activity) = session.state { doing(session.model, activity, since: since) }
        ForEach(session.sideRuns) { r in doing(r.model, r.activity, since: r.started) }
        Spacer(minLength: 8)
        if let id = session.turns.first, let m = session.members.first(where: { $0.id == id }) {
            HStack(spacing: 6) {
                Text("Next").foregroundStyle(Palette.text3)
                Avatar(provider: m.provider, size: 16)
                Text(m.name + (m.role == .reviewer && !m.once ? " checks it" : "")).foregroundStyle(Palette.text2)
            }
            .font(Fonts.small).fixedSize()
        }
    }

    private func doing(_ id: String, _ activity: String, since: Date) -> some View {
        HStack(spacing: 8) {
            Spinner(tint: Provider.of(id).nameTint)
            ModelName(name: ModelChoice.short(id), provider: Provider.of(id), size: 12)
            // On its own there's room to say what it's doing; with others working too, just its part.
            Text(session.sideRuns.isEmpty && !activity.isEmpty ? activity : verb(id)).help(activity).font(Fonts.small).foregroundStyle(Palette.text2).truncationMode(.tail)
            Text(since, style: .timer).font(Fonts.small).foregroundStyle(Palette.text3).monospacedDigit().fixedSize()
        }
        .layoutPriority(session.model == id ? 1 : 0)
    }

    private func dot(_ c: Color) -> some View { Circle().fill(c).frame(width: 8, height: 8) }

    private func button(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                .padding(.horizontal, 8).frame(height: 24)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.borderStrong))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: Pictures, large, in the app

private struct PictureGroupKey: EnvironmentKey {
    static let defaultValue: [URL] = []
}

extension EnvironmentValues {
    /// A gallery in display order, including images behind "and more".
    var pictureGroup: [URL] {
        get { self[PictureGroupKey.self] }
        set { self[PictureGroupKey.self] = newValue }
    }
}

/// A picture opened from the chat, and the others in that chat to step through.
@Observable final class PictureViewer {
    static let shared = PictureViewer()
    struct Item: Equatable { var url: URL; var who: String?; var provider: Provider? }
    private(set) var items: [Item] = []
    var index = 0
    var zoomed = false
    var isOpen: Bool { !items.isEmpty }
    var current: Item? { items.indices.contains(index) ? items[index] : nil }

    static let kinds: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "svg"]
    static func shows(_ url: URL) -> Bool { url.isFileURL && kinds.contains(url.pathExtension.lowercased()) }

    static func file(_ path: String) -> URL? {
        if path.hasPrefix("file://") { return URL(string: path) }
        if path.hasPrefix("/") || path.hasPrefix("~") { return URL(fileURLWithPath: PathLink.real(path)) }
        return nil
    }

    /// Every picture in a chat, in order: ones you attached and ones shown in replies.
    static func pictures(in s: Session) -> [Item] {
        var out: [Item] = [], seen = Set<URL>()
        func add(_ path: String, _ m: ChatMessage) {
            guard let u = file(path)?.standardizedFileURL, shows(u), seen.insert(u).inserted,
                  FileManager.default.fileExists(atPath: u.path) else { return }
            out.append(Item(url: u, who: m.author == .you ? "You" : m.agent, provider: m.author == .you ? nil : m.provider))
        }
        for m in s.messages {
            m.files?.forEach { add($0, m) }
            guard m.author == .claude else { continue }
            if m.text.contains("![") {
                for case let .image(path, _) in Markdown.parse(m.text) { add(path, m) }
            }
            for picture in MadePicture.known(m.id) { add(picture.path, m) }
        }
        return out
    }

    static func show(_ url: URL, alongside group: [URL] = []) {
        if shows(url) { shared.open(url, alongside: group) }
        else if VideoPreview.supports(url) { VideoPreview.show(url) }
        else { NSWorkspace.shared.open(url) }
    }

    func open(_ url: URL, alongside group: [URL] = []) {
        let u = url.standardizedFileURL
        let all: [Item]
        if !group.isEmpty {
            var seen = Set<URL>()
            all = group.compactMap { file in
                let file = file.standardizedFileURL
                guard Self.shows(file), seen.insert(file).inserted, FileManager.default.fileExists(atPath: file.path) else { return nil }
                return Item(url: file)
            }
        } else {
            all = AppModel.shared.selected.map(Self.pictures(in:)) ?? []
        }
        if let i = all.firstIndex(where: { $0.url == u }) { items = all; index = i }
        else { items = [Item(url: url)]; index = 0 }
        zoomed = false
    }
    func navigate(_ event: NSEvent) -> Bool {
        guard items.count > 1, event.type == .keyDown,
              event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 123: step(-1)
        case 124: step(1)
        default: return false
        }
        return true
    }
    func close() { items = []; index = 0; zoomed = false }
    func step(_ n: Int) { guard items.count > 1 else { return }; index = (index + n + items.count) % items.count; zoomed = false }
}

struct PictureLayer: View {
    private var viewer: PictureViewer { .shared }
    @FocusState private var focused: Bool
    @StateObject private var keys = Box<Any?>(nil)

    var body: some View {
        if let item = viewer.current {
            VStack(spacing: 16) {
                bar(item)
                HStack(spacing: 16) {
                    arrow("chevron.left", "Previous (←)", -1)
                    picture(item).frame(maxWidth: .infinity, maxHeight: .infinity)
                    arrow("chevron.right", "Next (→)", 1)
                }
            }
            .padding(24).padding(.top, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.sidebar.opacity(0.98).onTapGesture { viewer.close() })
            .focusable().focusEffectDisabled().focused($focused)
            .onAppear {
                focused = true
                // The composer or zoomed scroll view can still own first responder.
                guard keys.value == nil else { return }
                keys.value = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window = NSApp.keyWindow] event in
                    let model = AppModel.shared
                    guard let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                          !model.showSetup, !model.showSettings, !model.showReport, Workspace.shared.sheet == nil,
                          PictureViewer.shared.navigate(event) else { return event }
                    return nil
                }
            }
            .onDisappear {
                if let monitor = keys.value { NSEvent.removeMonitor(monitor); keys.value = nil }
            }
            .onKeyPress(.escape) { viewer.close(); return .handled }
            .onKeyPress(.space) { viewer.zoomed.toggle(); return .handled }
            .transition(.opacity)
            .accessibilityAddTraits(.isModal)
        }
    }

    @ViewBuilder private func picture(_ item: PictureViewer.Item) -> some View {
        if let img = NSImage(contentsOf: item.url) {
            if viewer.zoomed {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: img).interpolation(.high).onTapGesture { viewer.zoomed = false }
                }
                .defaultScrollAnchor(.center)
            } else {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(maxWidth: img.size.width, maxHeight: img.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .onTapGesture { viewer.zoomed = true }
                    .help("Click for full size")
            }
        } else {
            Text("This picture isn’t there any more").font(Fonts.body).foregroundStyle(Palette.text2)
        }
    }

    private func bar(_ item: PictureViewer.Item) -> some View {
        HStack(spacing: 8) {
            if let p = item.provider { Avatar(provider: p, size: 20) }
            if let w = item.who { Text(w).font(Fonts.smallStrong).foregroundStyle(item.provider?.nameTint ?? Palette.text) }
            Text(item.url.lastPathComponent + (viewer.items.count > 1 ? " · \(viewer.index + 1) of \(viewer.items.count)" : ""))
                .font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 16)
            button("Copy") {
                guard let img = NSImage(contentsOf: item.url) else { return }
                NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([img])
            }
            button("Save") {
                let p = NSSavePanel(); p.nameFieldStringValue = item.url.lastPathComponent
                p.begin { r in
                    guard r == .OK, let to = p.url, let data = try? Data(contentsOf: item.url) else { return }
                    try? data.write(to: to, options: .atomic)
                }
            }
            button("Open in Preview") { NSWorkspace.shared.open(item.url) }
            Button { viewer.close() } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text).frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Close (Esc)").accessibilityLabel("Close")
        }
        .frame(height: 32)
    }

    @ViewBuilder private func arrow(_ icon: String, _ help: String, _ by: Int) -> some View {
        if viewer.items.count > 1 {
            Button { viewer.step(by) } label: {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    .frame(width: 40, height: 40).background(Palette.surface2, in: Circle())
            }
            .buttonStyle(.plain).help(help).accessibilityLabel(help)
        }
    }

    private func button(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                .padding(.horizontal, 12).frame(height: 32)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
