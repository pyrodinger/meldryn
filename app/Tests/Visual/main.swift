import AppKit
import CoreText
import SwiftUI

let workURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let fm = FileManager.default
for location in [
    NSHomeDirectory(), fm.homeDirectoryForCurrentUser.path,
    fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path,
] {
    let expected = workURL.appendingPathComponent("home").path
    precondition(location.hasPrefix(expected) || location.hasPrefix(String(expected.dropFirst("/private".count))))
}
precondition(ProcessInfo.processInfo.environment["HARNESS_NO_LIMITS"] == "1")
precondition(ClaudeEngine.executable == nil && CodexEngine.executable == nil && GrokEngine.executable == nil)
UserDefaults.standard.set(0, forKey: "AppleFontSmoothing")
UserDefaults.standard.set("Designer", forKey: "profileDisplayName")
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
for file in try! fm.contentsOfDirectory(at: workURL.appendingPathComponent("Fonts"), includingPropertiesForKeys: nil)
where file.pathExtension == "ttf" {
    CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
}
var fixture = ""
#if SIDEBAR_ACCOUNT_MENU
let accountMenus = ["user-menu", "menu-one", "menu-out", "menu-narrow", "menu-wide", "menu-logout", "menu-stale", "menu-grok"]
#endif
UserDefaults.standard.set(["opus": "Opus 5.5"], forKey: "claudeVersions")
let accounts = Accounts.shared
let connected: [Provider: Accounts.Account] = [
    .openai: .init(signedIn: true, email: "studio@example.com", plan: "Pro", tool: "Fixture"),
    .claude: .init(signedIn: true, email: "design@example.com", plan: "Max", tool: "Fixture"),
    .grok: .init(signedIn: true, email: "review@example.com", tool: "Fixture"),
]
UserDefaults.standard.set("accounts", forKey: "settingsTab")
let model = AppModel.shared
let sampleTime = Date()
func sampleUsage(_ hours: Double, _ week: Double) -> Usage {
    Usage(
        fiveHour: hours, weekly: week, fiveHourResets: sampleTime.addingTimeInterval(7200),
        weeklyResets: sampleTime.addingTimeInterval(172800), at: sampleTime)
}
model.claudeUsage = sampleUsage(0.23, 0.38)
model.gptUsage = sampleUsage(0.19, 0.08)
model.limitReads = [.openai: .known(model.gptUsage!), .claude: .known(model.claudeUsage!), .grok: .signedOut]
let astra = "gpt-6.3-astra"
let opus = "opus"
func steps(_ edits: Int, _ checks: Int) -> [Step] {
    (1...edits).map {
        Step(id: UUID().uuidString, kind: .edit, tool: "Edit", title: "Edited checkout\($0).swift", done: true, added: 3 * $0, removed: $0 - 1)
    }
        + (1...checks).map {
            Step(id: UUID().uuidString, kind: .command, tool: "Command", title: "Ran check \($0)", done: true)
        }
}
let transcript = [
    ChatMessage(author: .you, text: "Can you simplify the checkout and check both themes?"),
    ChatMessage(
        author: .claude,
        text:
            "I moved the total next to Pay and removed the second banner. There’s now one clear action at the bottom of the page.",
        modelName: "Astra", steps: steps(4, 3), speaker: astra, role: "Lead"),
    ChatMessage(
        author: .claude,
        text: "The layout works on mobile. In dark mode, the secondary button still needs a little more contrast.",
        modelName: "Opus", speaker: opus, role: "Reviewer"),
    ChatMessage(author: .you, text: "Fix that and check the keyboard order too."),
    ChatMessage(
        author: .claude,
        text: "Done. The button now passes in both themes. Pressing Tab takes you from the total to Pay, then Help.",
        modelName: "Astra", steps: steps(2, 1), speaker: astra, role: "Lead"),
]
func chat(_ title: String, team: Bool = false, pinned: Bool = false, first: Bool = false) -> Session {
    let members = [
        Member(model: astra, effort: "high", role: .lead, access: .auto),
        Member(model: opus, effort: "high", role: .reviewer, access: .plan),
    ]
    return Session(
        record: SessionRecord(
            id: UUID(), title: title, updated: Date(), messages: first ? [] : team ? transcript : [transcript[0]],
            model: astra, effort: "high", folder: model.scratch.path, unread: false, access: .auto, pinned: pinned,
            members: team ? members : nil, speaker: team ? members[0].id : nil))
}
// The real ChoiceButton supplies its anchor and its menu. An offscreen NSWindow cannot open a popover.
struct VisualChoiceAnchor: PreferenceKey {
    typealias Value = (Anchor<CGRect>, CGFloat, AnyView)?
    static var defaultValue: Value { nil }
    static func reduce(value: inout Value, nextValue: () -> Value) { value = value ?? nextValue() }
}

@MainActor func renderFixture(_ state: String, _ theme: String, _ width: Int, _ height: Int) {
    let appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)!
    app.appearance = appearance
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    let view = RootView().overlay { presented(state, model.selected!) }
        .overlayPreferenceValue(VisualChoiceAnchor.self) { choice in
            if let (anchor, width, list) = choice {
                GeometryReader { proxy in
                    let rect = proxy[anchor]
                    list.clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.borderStrong))
                        .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
                        .fixedSize()
                        .frame(height: state == "approval-options" ? max(0, rect.minY - 5) : nil, alignment: .bottom)
                        .offset(x: max(8, rect.maxX - width), y: state == "approval-options" ? 0 : rect.maxY + 5)
                }
            }
        }
    let content = view.environment(model).environment(accounts).environment(
        \.colorScheme, theme == "dark" ? .dark : .light
    ).frame(width: frame.width, height: frame.height)
    let host = NSHostingView(rootView: content)
    host.frame = frame
    host.appearance = appearance
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.appearance = appearance
    window.contentView = host
    appearance.performAsCurrentDrawingAppearance {
        host.layoutSubtreeIfNeeded()
        if state == "find" { NotificationCenter.default.post(name: .findInConversation, object: nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(state == "restored" ? 0.32 : 0.14))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        #if SIDEBAR_ACCOUNT_MENU
        if accountMenus.contains(state) { precondition(FloatingMenu.shared.content != nil) }
        #endif
        let pixels = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: pixels)
        let bytes = pixels.representation(using: .png, properties: [:])!
        let file = "\(state)-\(theme)-\(width).png"
        try! bytes.write(to: workURL.appendingPathComponent("screens").appendingPathComponent(file))
        print(file, bytes.count)
        fflush(stdout)
    }
    FloatingMenu.shared.close()
    window.contentView = nil
}

@MainActor private func modal<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    ZStack {
        Color.black.opacity(0.42)
        content().foregroundStyle(Palette.text).background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

@MainActor @ViewBuilder private func presented(_ state: String, _ session: Session) -> some View {
    switch state {
    case "invite": modal { InviteMenu(session: session, close: {}) }
    case "roster": modal { MemberMenu(session: session, member: session.members[1], close: {}) }
    case "team-roster": modal { TeamRoster(session: session, invite: {}) }
    case "target": modal { TargetMenu(session: session, close: {}) }
    case "access": modal { CollabAccessMenu(session: session, close: {}) }
    case "model-picker": modal { ModelPicker(session: session) }
    case "session-menu": modal { SessionMenu(session: session, rename: {}) }
    #if NEW_CONTROLS
        case "chat-actions": modal { MenuList(width: 256) { ChatActions(session: session, close: {}) } }
        case "invitation-choices":
            modal {
                InvitationChoices(
                    provider: .openai, options: ModelPreferences.options(.openai), selected: nil, choose: { _ in })
            }
        case "thinking-options":
            modal {
                ChoiceList(
                    label: "Thinking", options: [("Medium", "medium"), ("High", "high")], selected: "medium", width: 190,
                    pick: { _ in })
            }
    #endif
    #if !SIDEBAR_ACCOUNT_MENU
    case "user-menu", "menu-one", "menu-out": modal { AccountMenu() }
    #endif
    case "context": modal { ContextPreview(session: session) }
    case "report": modal { ReportPreview() }
    #if !INLINE_BOOKMARKS
        case "bookmarks": modal { ChatIndex(session: session, jump: { _ in }) }
    #endif
    case "edit": modal { EditChatPrompt(session: session, message: session.messages[0]) }
    case "expanded": modal { Composer(session: session, fixturePresentation: true) }
    case "edit-queued":
        modal { QueueEditor(session: session, entry: QueueEntry(index: 0, message: session.queued[0])) }
    default:
        #if INLINE_WORKSPACE
            EmptyView()
        #else
            if let sheet = fixtureSheet(state, session) { modal { WorkspaceSheetView(sheet: sheet) } }
        #endif
    }
}

private func fixtureSheet(_ state: String, _ session: Session) -> WorkspaceSheet? {
    switch state {
    case "search": return .search
    case "actions": return .actions
    case "recent": return .recent
    case "project": return .project(nil)
    case "move": return .move(session.id)
    case "chat-alerts": return .notifications(session.id)
    case "export": return .export(session.id)
    case "remind": return .remind(session.id, session.messages[0].id)
    case "snooze": return .snooze(model.schedules[0].id)
    default: return nil
    }
}

let tabs = [
    "accounts", "models", "instructions", "memory", "native", "permissions", "connections", "appearance", "accessibility",
    "notifications", "shortcuts", "data", "updates", "help", "profile",
]
var states =
    ["team", "first", "invite", "activity", "details", "scheduled", "search", "user-menu"] + tabs + [
        "restored", "linked", "queued", "plan", "team-report", "team-roster",
    ] + [
        "files", "changes", "review", "expanded", "edit-queued", "memory-import", "memory-edit",
        "memory-paste", "find", "mention", "slash", "question",
    ] + [
        "signed-out", "one-account", "menu-one", "menu-out", "rules", "solo", "collapsed", "focus", "long", "approval", "project",
        "move", "recent", "actions", "chat-alerts", "export", "remind", "snooze", "model-picker", "session-menu",
        "context", "report", "bookmarks", "edit", "edit-task", "roster", "target", "access", "setup-connect",
        "setup-signin", "setup-choose", "setup-profile",
    ]
#if NEW_CONTROLS
    states += ["chat-actions", "invitation-choices", "thinking-options", "model-options", "message-actions", "approval-options"]
#endif
#if AUTOMATIC_HANDOFF
    states += ["continued"]
#endif
#if CHAT_SHARING
    states += ["share-preview", "share-ready", "share-copy", "share-stop", "share-error"]
#endif
#if SIDEBAR_ACCOUNT_MENU
    states += ["menu-narrow", "menu-wide", "menu-logout", "menu-stale", "menu-grok"]
#endif
let requested = Array(CommandLine.arguments.dropFirst())
let names = requested.isEmpty ? states : requested
precondition(names.allSatisfy { states.contains($0) })
precondition(GrokEngine.home == NSHomeDirectory())
SharedMemory.shared.add("Use British spelling in customer emails.", by: "You")
SharedMemory.shared.add("Keep the checkout keyboard accessible.", by: "Design review")
let sampleProject = model.scratch.appendingPathComponent("Shop web")
try! fm.createDirectory(at: sampleProject, withIntermediateDirectories: true)
let grant = PermissionRule(model: astra, project: sampleProject.path, operation: "Bash", object: "npm run test:checkout")
PermissionRule.saved = [
    grant, PermissionRule(model: "opus", project: sampleProject.path, operation: "Edit", object: "src/checkout.swift"),
]
let task = ScheduledTask(
    title: "Morning brief", prompt: "Review the changes to the checkout and share a short summary.",
    next: sampleTime.addingTimeInterval(3600), repeats: .weekdays, model: astra)
let approval = Approval(
    id: "sample", tool: "Bash", summary: "npm run test:checkout", input: Data(),
    action: RuleAction.make(
        "Bash", ["command": "npm run test:checkout", "cwd": sampleProject.path], folder: sampleProject))
for state in names {
    fixture = state
    let narrowMenu = ["menu-narrow", "menu-stale", "menu-logout"].contains(state)
    UserDefaults.standard.set(narrowMenu ? 200.0 : state == "menu-wide" ? 380.0 : 232.0, forKey: "sidebarWidth")
    let savedUsage = model.gptUsage
    if state == "menu-stale" { model.gptUsage = Usage(weekly: 0, at: nil) }
    defer { model.gptUsage = savedUsage }
    var providers = connected
    if ["accounts", "user-menu", "setup-choose", "setup-profile"].contains(state) {
        providers[.grok]?.signedIn = false
    }
    if state == "one-account" || state == "menu-one" {
        providers[.grok]?.signedIn = false
        providers[.claude]?.signedIn = false
    }
    if ["signed-out", "menu-out", "setup-connect", "setup-signin"].contains(state) {
        for p in Array(providers.keys) { providers[p]?.signedIn = false }
    }
    accounts.byProvider = providers
    if state == "menu-grok" {
        model.took(.known(Usage(weekly: 0.37, weeklyResets: sampleTime.addingTimeInterval(172800), at: sampleTime)), for: .grok)
    }
    defer { if state == "menu-grok" { model.resetUsage(for: .grok) } }
    let tab =
        state.hasPrefix("memory-")
        ? "memory" : (["one-account": "accounts", "signed-out": "accounts", "rules": "permissions", "model-options": "models"][state] ?? state)
    UserDefaults.standard.set(tab, forKey: "settingsTab")
    UserDefaults.standard.set(state == "rules" ? "saved" : "defaults", forKey: "permissionsTab")
    model.showSettings = tabs.contains(tab)
    model.showSetup = state.hasPrefix("setup-")
    model.sidebarEnabled = state != "collapsed"
    model.focusMode = state == "focus"
    let first = state == "first"
    let solo = ["first", "solo", "model-picker", "invite"].contains(state)
    let selected = chat(first ? "New chat" : "Calmer checkout page", team: !solo, first: first)
    #if CHAT_SHARING
    MainActor.assumeIsolated {
        model.chatSharing = nil
        if state.hasPrefix("share-") {
            let dialog = ChatSharing(session: selected)
            dialog.sharedTitle = dialog.snapshot.title
            dialog.sharedCount = dialog.snapshot.messages.count
            dialog.url = URL(string: "https://meldryn.example/s/abcdefghijklmnopqrstuvwxyz0123456789AbCdEfG")
            switch state {
            case "share-ready", "share-copy":
                dialog.phase = .ready
                dialog.copied = state == "share-copy"
            case "share-stop": dialog.phase = .confirming
            case "share-error":
                dialog.phase = .failed
                dialog.failureTitle = "Couldn’t check this link"
                dialog.failureMessage = "The link may still be active. Check your connection and try again."
                dialog.canRetry = true
            default: break
            }
            model.chatSharing = dialog
        }
    }
    #endif
    if state == "details" {
        selected.members.append(Member(model: "grok-4.7", effort: "medium", role: .reviewer, access: .plan))
        selected.contextWindow = 100_000
        selected.contextUsed = 34_000
        selected.members[1].contextWindow = 100_000
        selected.members[1].contextUsed = 18_000
        selected.members[2].contextWindow = 100_000
        selected.members[2].contextUsed = 12_000
        selected.summary = Summary(text: "One action, one accent colour. Contrast passes in both themes. The footer is next.",
                                   done: [], at: sampleTime, messages: selected.messages.count)
        let files = ["Checkout.swift", "Receipt.swift", "Pay.swift", "page-audit.md"]
        for (index, name) in files.enumerated() {
            selected.messages[1].steps?[index].detail = sampleProject.appendingPathComponent(name).path
            selected.messages[1].steps?[index].title = (name.hasSuffix(".md") ? "Created " : "Edited ") + name
        }
        selected.messages[2].steps = [Step(id: UUID().uuidString, kind: .edit, tool: "Edit", title: "Created contrast-check.md",
            detail: sampleProject.appendingPathComponent("contrast-check.md").path, done: true, added: 2)]
    }
    if state == "mention" { selected.draftText = "@" }
    if state == "slash" {
        model.gptCommands = [
            .init(name: "review", detail: "Review the current changes"),
            .init(name: "accessibility", detail: "Check keyboard navigation and contrast"),
        ]
        selected.draftText = "/"
    }
    if state == "question" {
        let item = Question.Item(
            question: "How should the total appear?", header: "Checkout", multi: false,
            options: [("Next to Pay", "Keep the amount visible."), ("On the button", "Show the amount in the label.")])
        selected.questions = [Question(id: "checkout", items: [item], input: Data())]
    }
    if solo && !first { selected.messages = Array(transcript.prefix(2)) }
    if state == "invite" { selected.model = "grok-4.7" }
    if state == "bookmarks" { selected.bookmarks = Set(selected.messages.prefix(3).map(\.id)) }
    if state == "message-actions" {
        selected.messages[0].text = "Check the keyboard order and make sure the payment button stays visible on narrow screens, then review both themes."
        selected.bookmarks = [selected.messages[0].id]
    }
    #if INLINE_BOOKMARKS
        selected.showBookmarks = state == "bookmarks"
    #endif
    if ["long", "restored", "continued"].contains(state) {
        selected.messages = (0..<5).flatMap { _ in
            transcript.map { item in
                var m = item
                m.id = UUID()
                return m
            }
        }
        #if AUTOMATIC_HANDOFF
            selected.messages[selected.messages.count - 1].text = ContinuationEngine.priorProgress
        #endif
        selected.messages[selected.messages.count - 1].tokens = TokenUse(read: state == "long" ? 257_000 : 92_340, cached: 81_480)
        selected.contextUsed = 90_000
        selected.contextWindow = 100_000
    }
    if ["queued", "edit-queued"].contains(state) {
        selected.queued = [QueuedMessage(text: "Check the receipt page too.", held: true)]
    }
    if state == "expanded" {
        selected.draftText =
            "Review checkout on a narrow screen.\n\nCheck the order total, keyboard navigation and dark mode. List any issues before making changes."
    }
    let changes = ["changes", "review"].contains(state)
    model.panelTab = changes ? .changes : .overview
    if state == "files" || changes {
        selected.folder = sampleProject
        let files = ["Checkout.swift", "Receipt.swift"].map { sampleProject.appendingPathComponent($0) }
        let diff = "-Text(\"Submit\")\n+Text(\"Pay\")"
        for url in files {
            try! "Text(\"Pay\")".write(to: url, atomically: true, encoding: .utf8)
        }
        selected.messages[1].steps = files.map { url in
            Step(
                id: UUID().uuidString, kind: .edit, tool: "Edit", title: "Edited " + url.lastPathComponent,
                detail: url.path, done: true, added: 1, removed: 1, diff: diff)
        }
        if state == "review" {
            let finding = Finding(
                severity: "medium", file: "Checkout.swift", line: 1, title: "Missing amount",
                detail: "Show the total beside the payment action.")
            selected.reviews = [
                Review(
                    reviewer: astra, request: transcript[0].text, files: files.map(\.path),
                    diff: diff, checks: [], state: .done, summary: "One issue with the button label.",
                    findings: [finding])
            ]
        }
    }
    if state == "plan" {
        selected.messages = [
            transcript[0], ChatMessage(author: .claude, text: "Here’s the plan.", speaker: astra, planned: true),
        ]
        selected.plan = TeamPlan(
            goal: "Simplify checkout",
            steps: [
                .init(text: "Move the total next to Pay", owner: selected.members[0].id),
                .init(text: "Check the contrast in both themes", owner: selected.members[1].id),
            ], proposedIn: selected.messages.last?.id)
    }
    if state == "team-report" || state == "chat-actions" {
        let report = TeamReport(
            final: true,
            done: [
                .init(model: astra, text: "Moved the order total next to Pay."),
                .init(model: opus, text: "Checked contrast in both themes."),
            ], decided: [], minutes: 3, stepsDone: 2, stepsTotal: 2)
        selected.messages.append(ChatMessage(author: .claude, text: "", report: report))
    }
    if state == "approval" || state == "approval-options" {
        selected.folder = sampleProject
        selected.approvals = [approval]
    }
    let project = ChatProject(title: "Shop web")
    let related = [selected, chat("Receipt layout"), chat("Date picker")]
    let workspace = Workspace.shared
    workspace.index =
        first
        ? WorkspaceIndex()
        : WorkspaceIndex(
            projects: [
                project, ChatProject(title: "Marketing", collapsed: true),
                ChatProject(title: "Mobile app", collapsed: true),
            ], membership: Dictionary(uniqueKeysWithValues: related.map { ($0.id, project.id) }))
    model.sessions =
        first
        ? [selected]
        : [chat("Launch email", team: true, pinned: true), chat("Pricing page copy", pinned: true)] + related + [
            chat("App icon ideas"), chat("Homepage layout", team: true),
        ]
    if state == "linked" {
        related[1].title = selected.title
        selected.title = "Part 2 · " + selected.title
        selected.chatState.continuedFrom = related[1].id
        #if AUTOMATIC_HANDOFF
        selected.chatState.part = 2
        #endif
    }
    if tab == "permissions" {
        for session in model.sessions.prefix(4) { session.allowedThisSession.insert(grant.id) }
    }
    if state == "activity" {
        selected.approvals = [approval]
        model.sessions[1].state = .working(since: sampleTime, activity: "Reviewing files")
        model.sessions[4].messages.append(ChatMessage(author: .claude, text: "", error: "The connection closed."))
    }
    model.schedules = ["scheduled", "edit-task", "snooze"].contains(state) ? [task] : []
    model.selectedId = selected.id
    model.showSchedules = state == "scheduled" || state == "edit-task"
    model.editing = state == "edit-task" ? task : nil
    model.showDetails = changes || ["details", "context", "restored", "files"].contains(state)
    workspace.page = state == "activity" ? .activity : nil
    if state == "chat-alerts" {
        workspace.index.alerts[selected.id] = ChatAlerts(until: ScheduleTimeSheet.tomorrow)
    }
    #if INLINE_WORKSPACE
        workspace.sheet = fixtureSheet(state, selected)
    #endif
    #if AUTOMATIC_HANDOFF
        if state == "continued" {
            let before = selected.record
            let count = model.sessions.count
            selected.draftText = "Private unsent message"
            precondition(model.startFresh(from: selected) == nil)
            selected.draftText = ""
            guard let child = model.startFresh(from: selected) else { fatalError("Missing continuation") }
            let recap = ContinuationBrief.read(child)?.recap
            precondition(recap?.last?.text == ContinuationEngine.priorProgress)
            precondition(model.startFresh(from: selected) == nil && child.messages.isEmpty)
            let deadline = Date().addingTimeInterval(5)
            while child.isWorking, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            guard let engine = child.engine as? ContinuationEngine else { fatalError("Missing preview engine") }
            precondition(engine.sends == 1 && engine.receivedContext && !child.isWorking)
            precondition(model.sessions.count == count + 1 && model.selected === child)
            precondition(child.messages.count == 1 && child.messages.first?.author == .claude && child.current?.role == .lead)
            precondition(ContinuationBrief.read(child)?.recap == recap)
            precondition(selected.messages == before.messages && selected.updated == before.updated)
            precondition(workspace.projectID(for: child.id) == project.id)
            model.select(selected)
            precondition(model.startFresh(from: selected) == nil)
            model.select(child)
        }
    #endif
    for (w, h) in [(1440, 900), (960, 600)] {
        for theme in ["dark", "light"] {
            if state == "restored" { selected.chatState.anchor = selected.messages[6].id }
            autoreleasepool { MainActor.assumeIsolated { renderFixture(state, theme, w, h) } }
        }
    }
}
